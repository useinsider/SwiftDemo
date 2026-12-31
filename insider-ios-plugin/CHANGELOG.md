# Changelog

## 1.0.0

First release.

- `/insider-ios:start`, `/insider-ios:audit` and `/insider-ios:setup` skills for Claude Code.
- Audit reads the real targets from the Xcode project, reports per app target and extension, and supports Swift, Objective-C and mixed projects.
- Checks for missing rich push images: service extension embedded, extension deployment target, principal class, App Transport Security.
- Shows the installed Insider SDK version.
- Push payload check (`mutable-content`, `source`, `image_url`, carousel fields).
- Setup creates the notification extensions, capabilities, code and dependencies (SPM, CocoaPods or Carthage) and verifies the result.
- Standalone audit zip for use without Claude Code (attached to each release).
