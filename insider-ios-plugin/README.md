# Insider iOS SDK Integration Skills

A [Claude Code](https://claude.com/claude-code) plugin that checks and sets up the Insider iOS SDK in your Xcode project.

- **Audit** finds why push notifications, rich push images or the interactive carousel don't work, and gives you the exact fix for each problem. It only reads your project; nothing is changed or uploaded.
- **Setup** integrates the Insider SDK with push notifications for you: notification extensions, capabilities, code and dependencies, then verifies the result.

## Requirements

- macOS with Xcode
- Claude Code
- Access to this repository, and a GitHub login that `git` can use (for example `gh auth login`)
- For setup only: the `xcodeproj` Ruby gem (the setup offers to install it)

## Install

```bash
claude plugin marketplace add senakurtak-insider/insider-sdk-integration-skills-ios
claude plugin install insider-ios@insider-sdk-integration-skills-ios
```

Update to the latest version:

```bash
claude plugin marketplace update insider-sdk-integration-skills-ios
```

## Use

Start Claude Code in any folder and run one of these commands:

| Command | What it does |
| --- | --- |
| `/insider-ios:start` | Asks whether you want to set up Insider or audit an existing integration |
| `/insider-ios:audit` | Audits your project. If the project looks correct, it can also check a push payload |
| `/insider-ios:setup` | Sets up the Insider SDK with push notifications |

You can also describe the problem in your own words, for example "rich push images don't show on iOS", in any language.

When asked, give the path to the folder that contains your `.xcodeproj`. You can drag the folder from Finder into the terminal.

## What the audit checks

The audit reads your Xcode project file to find the real app and extension targets, so it works whatever your targets are called. It reports each app target separately, with a section for each of its notification extensions. Swift, Objective-C and mixed projects are supported.

| Area | Checks |
| --- | --- |
| App | SDK initialization, notification center delegate, foreground push view, callback, Push Notifications capability, background modes, App Group |
| Notification Service Extension | Embedded in the app, deployment target, principal class, App Transport Security, rich push call, Insider source check, timeout fallback, App Group |
| Notification Content Extension | Embedded in the app, deployment target, category and storyboard settings, `InsiderInterface.storyboard`, carousel outlet, carousel loading, Next action, App Group |

The report also shows the installed Insider SDK version.

Results are ✓ PASS, ℹ info, ⚠ WARN (should be reviewed) and ✗ FAIL (needs a fix).

## Without Claude Code

Each [release](https://github.com/senakurtak-insider/insider-sdk-integration-skills-ios/releases) has an `InsiderPushAudit-<version>.zip` you can run on its own:

```bash
bash /path/to/InsiderPushAudit-<version>/audit.sh /path/to/YourApp
```

It saves `insider-push-audit-report.txt` next to `audit.sh`. Attach that file to your Insider support ticket.

## Support

Share the audit report (Claude Code prints where it saved it) with your Insider contact or Insider support.
