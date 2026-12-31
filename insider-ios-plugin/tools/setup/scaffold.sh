#!/usr/bin/env bash
# Insider Push Integration Scaffold
#
# Configures the partner's Xcode project (via configure_project.rb: extension targets, embedding,
# entitlements, background modes, URL scheme, SPM package) and writes the Insider push files.
#
# Usage:
#   ./scaffold.sh --project-root DIR --package-manager spm|cocoapods|carthage \
#                 --partner NAME --app-group group.x.y --app-target NAME \
#                 [--service-target NotificationService] [--content-target NotificationContent] \
#                 [--ios-version 13.0]
#
# Every file it replaces is copied to <project-root>/.insider-backup/<timestamp>/<path>.orig first.
# AppDelegate changes are NOT made here; the assistant merges them and registers the file with
# `configure_project.rb add-file`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATES="$SCRIPT_DIR/Templates"
PLISTBUDDY=/usr/libexec/PlistBuddy

PROJECT_ROOT=""
PACKAGE_MANAGER=""
PARTNER=""
APP_GROUP=""
APP_TARGET=""
SERVICE_TARGET="NotificationService"
CONTENT_TARGET="NotificationContent"
IOS_VERSION="13.0"

die() { echo "ERROR: $*" >&2; exit 1; }
say() { echo "  • $*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --project-root)    PROJECT_ROOT="$2"; shift 2 ;;
    --package-manager) PACKAGE_MANAGER="$(echo "$2" | tr '[:upper:]' '[:lower:]')"; shift 2 ;;
    --partner)         PARTNER="$2"; shift 2 ;;
    --app-group)       APP_GROUP="$2"; shift 2 ;;
    --app-target)      APP_TARGET="$2"; shift 2 ;;
    --service-target)  SERVICE_TARGET="$2"; shift 2 ;;
    --content-target)  CONTENT_TARGET="$2"; shift 2 ;;
    --ios-version)     IOS_VERSION="$2"; shift 2 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

[ -d "$PROJECT_ROOT" ] || die "--project-root is not a directory: $PROJECT_ROOT"
[ -n "$PARTNER" ]      || die "--partner is required"
[ -n "$APP_TARGET" ]   || die "--app-target is required"
case "$PACKAGE_MANAGER" in spm|cocoapods|carthage) ;; *) die "--package-manager must be spm, cocoapods or carthage" ;; esac
case "$APP_GROUP" in group.*) ;; *) die "--app-group must start with 'group.'" ;; esac

PROJECT_ROOT="$(cd "$PROJECT_ROOT" && pwd)"
BACKUP_DIR="$PROJECT_ROOT/.insider-backup/$(date +%Y%m%d-%H%M%S)"

# Finds the source folder Xcode created for a target (outside Pods/, Carthage/, build dirs).
find_target_dir() {
  find "$PROJECT_ROOT" -type d -name "$1" \
    -not -path "*/Pods/*" -not -path "*/Carthage/*" -not -path "*/.build/*" \
    -not -path "*/DerivedData/*" -not -path "*.xcodeproj*" -not -path "*/.insider-backup/*" \
    | head -n 1
}

backup() {
  local file="$1"
  [ -f "$file" ] || return 0
  local rel="${file#"$PROJECT_ROOT"/}"
  mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
  # .orig suffix keeps backups out of Xcode builds and out of the audit's file scan.
  cp "$file" "$BACKUP_DIR/$rel.orig"
}

render() {
  local src="$1" dest="$2"
  backup "$dest"
  sed -e "s|__APP_GROUP__|$APP_GROUP|g" \
      -e "s|__PARTNER_NAME__|$PARTNER|g" \
      -e "s|__CONTENT_TARGET__|$CONTENT_TARGET|g" \
      -e "s|__SERVICE_TARGET__|$SERVICE_TARGET|g" \
      -e "s|__APP_TARGET__|$APP_TARGET|g" \
      -e "s|__IOS_VERSION__|$IOS_VERSION|g" \
      "$src" > "$dest"
}

shopt -s nullglob
PROJECTS=("$PROJECT_ROOT"/*.xcodeproj)
shopt -u nullglob
[ ${#PROJECTS[@]} -eq 1 ] || die "Expected exactly one .xcodeproj in $PROJECT_ROOT, found ${#PROJECTS[@]}"

# --- Xcode project: targets, capabilities, Info.plist, packages ----------------------
backup "${PROJECTS[0]}/project.pbxproj"
ruby "$SCRIPT_DIR/configure_project.rb" configure \
  --project "${PROJECTS[0]}" \
  --app-target "$APP_TARGET" \
  --service-target "$SERVICE_TARGET" \
  --content-target "$CONTENT_TARGET" \
  --app-group "$APP_GROUP" \
  --partner "$PARTNER" \
  --package-manager "$PACKAGE_MANAGER"

SERVICE_DIR="$(find_target_dir "$SERVICE_TARGET")"
CONTENT_DIR="$(find_target_dir "$CONTENT_TARGET")"
[ -n "$SERVICE_DIR" ] || die "Folder for target '$SERVICE_TARGET' not found."
[ -n "$CONTENT_DIR" ] || die "Folder for target '$CONTENT_TARGET' not found."

echo "Insider files ($PACKAGE_MANAGER) → $PROJECT_ROOT"

# --- Notification Service Extension -------------------------------------------------
render "$TEMPLATES/NotificationService.swift" "$SERVICE_DIR/NotificationService.swift"
say "Wrote ${SERVICE_DIR#"$PROJECT_ROOT"/}/NotificationService.swift"

# --- Notification Content Extension -------------------------------------------------
render "$TEMPLATES/NotificationViewController.swift" "$CONTENT_DIR/NotificationViewController.swift"
say "Wrote ${CONTENT_DIR#"$PROJECT_ROOT"/}/NotificationViewController.swift"

CONTENT_PLIST="$CONTENT_DIR/Info.plist"
if [ -f "$CONTENT_PLIST" ]; then
  backup "$CONTENT_PLIST"
  $PLISTBUDDY -c "Delete :NSExtension" "$CONTENT_PLIST" 2>/dev/null || true
  $PLISTBUDDY \
    -c "Add :NSExtension dict" \
    -c "Add :NSExtension:NSExtensionAttributes dict" \
    -c "Add :NSExtension:NSExtensionAttributes:UNNotificationExtensionCategory string insider_int_push" \
    -c "Add :NSExtension:NSExtensionAttributes:UNNotificationExtensionDefaultContentHidden bool false" \
    -c "Add :NSExtension:NSExtensionAttributes:UNNotificationExtensionInitialContentSizeRatio real 0.5" \
    -c "Add :NSExtension:NSExtensionMainStoryboard string InsiderInterface" \
    -c "Add :NSExtension:NSExtensionPointIdentifier string com.apple.usernotifications.content-extension" \
    "$CONTENT_PLIST" >/dev/null
  say "Updated ${CONTENT_PLIST#"$PROJECT_ROOT"/} (category insider_int_push, storyboard InsiderInterface)"
else
  echo "  ! No Info.plist in ${CONTENT_DIR#"$PROJECT_ROOT"/}; set NSExtension keys in Xcode → $CONTENT_TARGET → Info." >&2
fi

if [ "$PACKAGE_MANAGER" = "cocoapods" ]; then
  say "Skipped InsiderInterface.storyboard (CocoaPods ships it inside Pods/)"
else
  render "$TEMPLATES/InsiderInterface.storyboard" "$CONTENT_DIR/InsiderInterface.storyboard"
  say "Wrote ${CONTENT_DIR#"$PROJECT_ROOT"/}/InsiderInterface.storyboard (module: $CONTENT_TARGET, inherits from target)"
fi

# --- Dependency manifests -----------------------------------------------------------
case "$PACKAGE_MANAGER" in
  cocoapods)
    if [ -f "$PROJECT_ROOT/Podfile" ]; then
      say "Podfile exists; left untouched. Merge InsiderIntegration/Templates/Podfile into it."
    else
      render "$TEMPLATES/Podfile" "$PROJECT_ROOT/Podfile"
      say "Created Podfile"
    fi
    ;;
  carthage)
    cp "$SCRIPT_DIR/InsiderMobileAdvancedNotification.json" "$PROJECT_ROOT/InsiderMobileAdvancedNotification.json"
    say "Wrote InsiderMobileAdvancedNotification.json"
    MOBILE_LINE='binary "https://mobilesdk.useinsider.com/carthage/InsiderMobile/16.0.0/InsiderMobile.json"'
    NOTIF_LINE='binary "InsiderMobileAdvancedNotification.json"'
    touch "$PROJECT_ROOT/Cartfile"
    backup "$PROJECT_ROOT/Cartfile"
    grep -q 'InsiderMobile/' "$PROJECT_ROOT/Cartfile" || echo "$MOBILE_LINE" >> "$PROJECT_ROOT/Cartfile"
    grep -q 'InsiderMobileAdvancedNotification' "$PROJECT_ROOT/Cartfile" || echo "$NOTIF_LINE" >> "$PROJECT_ROOT/Cartfile"
    say "Cartfile contains InsiderMobile and InsiderMobileAdvancedNotification"
    ;;
  spm)
    say "SPM: Insider-iOS-SDK package added to $APP_TARGET (Xcode resolves it on next open/build)"
    ;;
esac

[ -d "$BACKUP_DIR" ] && echo "Backups of replaced files: ${BACKUP_DIR#"$PROJECT_ROOT"/}"
echo "Done."
