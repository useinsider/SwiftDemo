#!/usr/bin/env bash
# Builds (once, into a cache) and runs the Insider push audit tool.
#
#   run-audit.sh [--report FILE] [--xcode] PROJECT_PATH
#   run-audit.sh [--report FILE] payload PAYLOAD.json
#
# The build goes to $INSIDER_AUDIT_CACHE (default ~/Library/Caches/insider-push-audit), keyed by
# a hash of the sources, so the tool rebuilds only when the sources change. A plain-text copy of
# the output is saved to FILE (default: <cache>/last-report.txt).
#
# Exit codes: 0 no failures, 1 failures found, 2 the tool could not run.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE="$SCRIPT_DIR/../tools/audit"
CACHE="${INSIDER_AUDIT_CACHE:-$HOME/Library/Caches/insider-push-audit}"

REPORT=""
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --report) REPORT="$2"; shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
[ ${#ARGS[@]} -gt 0 ] || ARGS=("$(pwd)")

if ! command -v swift >/dev/null 2>&1; then
  echo "ERROR: Swift was not found. Install Xcode (or run: xcode-select --install) and try again." >&2
  exit 2
fi

HASH="$(cd "$PACKAGE" && find Package.swift Sources -type f | LC_ALL=C sort | xargs cat | shasum | cut -c1-12)"
BUILD_DIR="$CACHE/build-$HASH"
BINARY="$BUILD_DIR/release/InsiderPushAudit"

if [ ! -x "$BINARY" ]; then
  echo "Building the audit tool (first run only, about 10-30 seconds)..." >&2
  mkdir -p "$CACHE"
  if ! BUILD_LOG="$(swift build --package-path "$PACKAGE" --scratch-path "$BUILD_DIR" -c release 2>&1)"; then
    echo "$BUILD_LOG" >&2
    echo "ERROR: The audit tool could not be built. Send the output above to Insider support." >&2
    exit 2
  fi
  # Drop builds of older versions.
  find "$CACHE" -maxdepth 1 -type d -name 'build-*' ! -name "build-$HASH" -exec rm -rf {} + 2>/dev/null
fi

OUTPUT="$("$BINARY" "${ARGS[@]}" 2>&1)"
STATUS=$?
printf '%s\n' "$OUTPUT"

REPORT="${REPORT:-$CACHE/last-report.txt}"
mkdir -p "$(dirname "$REPORT")"
printf '%s\n' "$OUTPUT" | sed $'s/\x1b\\[[0-9;]*m//g' > "$REPORT"
echo "Report saved to: $REPORT" >&2
exit "$STATUS"
