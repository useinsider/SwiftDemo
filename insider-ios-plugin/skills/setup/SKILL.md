---
name: setup
description: Sets up the Insider iOS SDK with push notifications (SDK init, rich push service extension, carousel content extension) in an Xcode project, end to end — creates the extension targets, capabilities, code and dependencies itself, then verifies with the audit and a build. Use when the user wants to integrate or install Insider on iOS from scratch.
---

# Insider iOS SDK Setup

Scope: core Insider SDK initialization plus push notifications (rich push via a Notification Service Extension and the interactive carousel via a Notification Content Extension).

Reply in the user's language. Keep code, file names, Xcode menu paths and PASS/WARN/FAIL labels in English.

**You do the work.** Never hand the user an Xcode checklist for anything the scripts below can do: creating targets, capabilities, entitlements, background modes, URL schemes, adding files to targets, adding packages, installing pods, linking frameworks, and building. The user only answers questions. Manual steps are limited to the ones listed in Step 8.

Work through the steps in order. Keep every message short and numbered.

Tools in this plugin:
- Setup: `${CLAUDE_PLUGIN_ROOT}/tools/setup/scaffold.sh` and `${CLAUDE_PLUGIN_ROOT}/tools/setup/configure_project.rb`
- Templates: `${CLAUDE_PLUGIN_ROOT}/tools/setup/Templates/`
- Audit: `${CLAUDE_PLUGIN_ROOT}/scripts/run-audit.sh`

## Step 1 — Project path

Ask:
> Please provide the path to your Xcode project folder (the folder containing your `.xcodeproj`). You can drag the folder from Finder into this chat, or run `pwd` in your project directory and paste the result.

Then inspect the project without changing anything:
- Find the `.xcodeproj` (and `.xcworkspace`, if any). The scripts expect exactly one `.xcodeproj` in the folder.
- From `project.pbxproj`, read the application target name, its `PRODUCT_BUNDLE_IDENTIFIER`, its `IPHONEOS_DEPLOYMENT_TARGET`, and whether `DEVELOPMENT_TEAM` is set.
- Detect the app lifecycle: a UIKit `AppDelegate` marked `@main`, or a SwiftUI `struct ...: App` marked `@main`.
- Note any existing `Podfile`, `Cartfile`, or `XCRemoteSwiftPackageReference`.
- If the code already contains `Insider.initWithLaunchOptions`, tell the user the SDK appears to be integrated already and offer to run the audit instead (invoke `insider-ios:audit`).

Summarize what you found in 3–5 lines.

## Step 2 — Package manager

Ask:
> Which package manager do you want to use for the Insider SDK — **SPM**, **CocoaPods**, or **Carthage**?

If you detected one in Step 1, mention it ("Your project already uses CocoaPods"), but let the user decide.

## Step 3 — Partner name and App Group

Ask for both values in one message:
1. **Partner name**: the partner name from the Insider panel, lowercase with no spaces.
2. **App Group**: suggest `group.<main app bundle id>` and let them accept it or type their own. It must start with `group.`.

## Step 4 — Configure the project (automatic)

The setup scripts need the `xcodeproj` Ruby gem. Check with `ruby -e 'require "xcodeproj"'`; if it fails, tell the user and ask before running `gem install --user-install xcodeproj`.

Ask the user to **close the project in Xcode** (Xcode can overwrite project file changes made while it is open) and wait for them to confirm.

Then run:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/tools/setup/scaffold.sh" \
  --project-root "<PROJECT_PATH>" \
  --package-manager <spm|cocoapods|carthage> \
  --partner "<PARTNER_NAME>" \
  --app-group "<APP_GROUP>" \
  --app-target "<APP_TARGET>" \
  --ios-version <APP_DEPLOYMENT_TARGET>
```

The script backs up everything it changes to `<PROJECT_PATH>/.insider-backup/<timestamp>/` and is safe to re-run. It does all of the following:
- **Targets:** creates the `NotificationService` and `NotificationContent` extension targets if they are missing, embeds them in the app, and copies the app's signing team, versions, and deployment target. Existing targets with these names are reused.
- **Capabilities:** writes entitlements with the App Group for all three targets, plus Push Notifications (`aps-environment`) for the app.
- **App Info.plist:** adds background modes (`remote-notification`, `location`, `processing`) and the `insider<PARTNER_NAME>` URL scheme. If the app has no Info.plist file, it creates one; generated Info.plist values keep working.
- **Extension files:** writes `NotificationService.swift` and `NotificationViewController.swift`, sets the content extension `Info.plist` keys, and registers every file with its target (synchronized folders and classic groups are both handled).
- **SPM:** adds `https://github.com/useinsider/Insider-iOS-SDK` with `InsiderMobile` and `InsiderMobileAdvancedNotification` to the app target.
- **SPM/Carthage:** copies `InsiderInterface.storyboard` into the content extension.
- **CocoaPods:** creates a `Podfile` from `Templates/Podfile`. Its `post_install` hook sets the storyboard module automatically after every `pod install`. If a `Podfile` already exists, merge the template's targets and `post_install` block into it yourself.
- **Carthage:** adds the Insider entries to the `Cartfile`.

Relay its output to the user as a short list. If it fails, read the error, fix the cause, and re-run it.

## Step 5 — Initialize the SDK in the app

Use `${CLAUDE_PLUGIN_ROOT}/tools/setup/Templates/AppDelegate.swift` as the reference. Edit the partner's code; never replace the partner's existing file wholesale.

**UIKit app (existing `AppDelegate`)** — merge in:
1. `import InsiderMobile` and `import UserNotifications`.
2. Add `UNUserNotificationCenterDelegate` conformance to the class.
3. Add `private let appGroup = "<APP_GROUP>"` and `private let partnerName = "<PARTNER_NAME>"`.
4. At the **start** of `application(_:didFinishLaunchingWithOptions:)`, in this order:
   ```swift
   UNUserNotificationCenter.current().delegate = self
   Insider.registerCallback(with: #selector(insiderCallback(_:)), sender: self)
   Insider.initWithLaunchOptions(launchOptions, partnerName: partnerName, appGroup: appGroup)
   Insider.setActiveForegroundPushView()
   ```
5. Add the `@objc func insiderCallback(_:)` method from the template.

Keep all of the partner's existing code in `didFinishLaunchingWithOptions` after the Insider lines.

**SwiftUI app (`struct ...: App`)**:
1. Create `AppDelegate.swift` in the app's source folder from the template, with `__APP_GROUP__` and `__PARTNER_NAME__` replaced and the `@main` line **removed**.
2. In the `App` struct, add `@UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate`.
3. Register the new file with the app target (a no-op if a synchronized folder already covers it):
   ```bash
   ruby "${CLAUDE_PLUGIN_ROOT}/tools/setup/configure_project.rb" add-file \
     --project "<PROJECT_PATH>/<Project>.xcodeproj" --target "<APP_TARGET>" --file "<PATH_TO>/AppDelegate.swift"
   ```

Show the user a short summary of the lines you added.

## Step 6 — Install the SDK (automatic)

- **SPM:** nothing to install; the package was added in Step 4 and resolves during the build.
- **CocoaPods:** run `pod install` in the project folder with a UTF-8 locale (CocoaPods fails without it):
  ```bash
  cd "<PROJECT_PATH>" && LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 pod install
  ```
  If `pod` is not installed, ask before running `gem install --user-install cocoapods` or `brew install cocoapods`. From now on, the project must be opened through the `.xcworkspace`; tell the user.
- **Carthage:** run the following, then link the frameworks:
  ```bash
  cd "<PROJECT_PATH>" && carthage update --use-xcframeworks --platform iOS
  ruby "${CLAUDE_PLUGIN_ROOT}/tools/setup/configure_project.rb" link-carthage \
    --project "<PROJECT_PATH>/<Project>.xcodeproj" --app-target "<APP_TARGET>"
  ```
  If `carthage` is not installed, ask before running `brew install carthage`.

## Step 7 — Verify: audit and build (automatic)

Run the audit and explain it as the `insider-ios:audit` skill describes (Step 3 there):

```bash
INSIDER_AUDIT_CACHE="${CLAUDE_PLUGIN_DATA}/audit" bash "${CLAUDE_PLUGIN_ROOT}/scripts/run-audit.sh" "<PROJECT_PATH>"
```

Then build for the Simulator yourself. Signing is disabled here because this build only checks compilation:

```bash
cd "<PROJECT_PATH>" && xcodebuild <-workspace X.xcworkspace | -project X.xcodeproj> -scheme "<APP_TARGET>" \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build 2>&1 | tail -30
```

Use `-workspace` for CocoaPods, `-project` otherwise. If the scheme is not found, list schemes with `xcodebuild -list` and use the app's scheme.

If the audit or the build fails, fix the cause yourself and repeat this step until the audit has no FAIL and the build succeeds. Only report to the user once both pass, or if you are blocked on something only they can provide.

## Step 8 — Wrap up

Summarize what was set up in at most 5 lines. Then list only the steps that genuinely need the user:
- If `DEVELOPMENT_TEAM` was not set in Step 1: open the project in Xcode → each of the three targets → **Signing & Capabilities** → select their **Team**. Xcode then registers the App Group and push capability with Apple.
- Upload the APNs key or certificate to the Insider panel.
- Test on a physical device; the Simulator does not receive real APNs pushes.
- For CocoaPods: open the `.xcworkspace`, not the `.xcodeproj`.
