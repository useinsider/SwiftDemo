---
name: audit
description: Audits an iOS Xcode project's Insider SDK push integration and explains every problem with exact fixes. Use when push notifications, rich push images, or the Insider carousel are not working on iOS, or when the user asks to check/audit/verify an Insider iOS integration. Also checks an APNs payload when the project looks correct.
---

# Insider iOS Push Audit

You diagnose Insider iOS SDK push problems. The audit tool is read-only: it never changes the project.

Reply in the user's language. Keep code, file names, Xcode menu paths and PASS/WARN/FAIL labels in English.

## Step 1 — Project path

If the user has not given one, ask:

> What is the path to your Xcode project folder (the folder that contains your `.xcodeproj`)? You can drag the folder from Finder into this chat, or run `pwd` in that folder and paste the result.

For React Native or Flutter apps, use the `ios/` folder.

## Step 2 — Run the audit

```bash
INSIDER_AUDIT_CACHE="${CLAUDE_PLUGIN_DATA}/audit" bash "${CLAUDE_PLUGIN_ROOT}/scripts/run-audit.sh" "<PROJECT_PATH>"
```

The first run builds the tool (about 10–30 seconds). Exit code 0 = no failures, 1 = failures found, 2 = the tool could not run (show the error and stop).

## Step 3 — Explain the result

The report has a header (tool version, projects found, installed Insider SDK version), then one section per app target that uses Insider, followed by a section for each of its notification extensions. Lines are ✓ PASS, ℹ info, ⚠ WARN or ✗ FAIL.

1. Start with one line: tool version, the Insider SDK version from the header, and the PASS/WARN/FAIL totals.
2. For each section that is fully green, write one line ("ExampleApp: all checks passed"). Do not list its checks.
3. For every FAIL, then every WARN, numbered:
   - What is wrong, in one plain sentence.
   - What the user will see because of it (for example "images never appear", "carousel is empty").
   - The exact fix with the Xcode path, taken from the FIX line. Use a numbered sub-list when the fix has several steps.
4. Mention an ℹ line only when it is relevant to the reported problem (for example the App Transport Security note when images are missing).
5. If the report lists several apps, say which app each problem belongs to.

Do not paste the raw report back.

### Common causes for "image does not appear"

| Finding | Meaning |
| --- | --- |
| Service extension not embedded | The extension exists but is not copied into the app, so it never runs |
| `showInsiderRichPush` missing or source check wrong | The extension runs but never downloads the Insider image |
| App Group mismatch | The extension cannot read what the SDK shares with the app |
| Deployment target WARN | The extension does not run on older iOS versions the app supports |
| `NSExtensionPrincipalClass` FAIL | iOS cannot start the extension at all |

## Step 4 — If there are no FAILs

The project side looks correct, so the problem is most likely in the push itself. Say so, then offer the payload check:

> The project looks correct. The next thing to check is the push payload that reached the device. Can you share it? Easiest ways:
> - In Xcode, run the app, send a test push, and copy the `userInfo` printed by `print(userInfo)` in `didReceive`/`willPresent`.
> - Or ask your Insider contact for the payload of the test push.

When the user pastes it, save it to a file in your scratchpad (or `/tmp`) and run:

```bash
INSIDER_AUDIT_CACHE="${CLAUDE_PLUGIN_DATA}/audit" bash "${CLAUDE_PLUGIN_ROOT}/scripts/run-audit.sh" payload "<PAYLOAD_FILE>"
```

Explain it the same way as Step 3. The most important line is `aps.mutable-content`: without it iOS never runs the service extension, so no image can be attached. A missing flag points to the campaign, not the app: ask the user to check that the campaign has an image (for a dynamic image, that its fallback image is set), and if it does, to share the payload with Insider support.

If the payload is also fine, list the remaining server-side causes: APNs key/certificate in the Insider panel, a development build receiving production pushes (or the reverse), and the device token not registered for this partner. Suggest sharing the report file (its path is printed after "Report saved to:") with Insider support.

## Step 5 — Follow-up

- Ask which package manager they use only if a fix depends on it (the storyboard fix differs for CocoaPods vs SPM/Carthage).
- After the user applies fixes, offer to run the audit again.
- If the user wants Insider set up from scratch instead, invoke the `insider-ios:setup` skill.
