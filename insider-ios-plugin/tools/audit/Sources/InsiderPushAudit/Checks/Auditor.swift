import Foundation

/// Builds the report: one section per app target that uses Insider, followed by a section
/// for each notification extension that belongs to it.
struct Auditor {
    let root: URL

    func run() -> AuditReport {
        var report = AuditReport(projectPath: root.path)
        let projects = FileWalker.xcodeProjects(under: root).compactMap { XcodeProject(url: $0) }

        guard !projects.isEmpty else {
            var section = AuditSection(title: "Project")
            section.add("Xcode project", .fail("No .xcodeproj found under this folder.",
                fix: "Point the audit at the folder that contains your .xcodeproj (for React Native/Flutter, the ios/ folder)."))
            report.sections = [section]
            return report
        }

        report.notes.append("Projects: " + projects.map { $0.url.lastPathComponent }.joined(separator: ", "))
        report.notes += SDKVersions.detect(root: root)

        let targets = projects.flatMap(\.targets)
        let apps = targets.filter { $0.kind == .app }
        let extensions = targets.filter { $0.kind == .serviceExtension || $0.kind == .contentExtension }

        var claimed = Set<ObjectIdentifier>()
        var skipped: [String] = []

        for app in apps {
            let embedded = extensions.filter { ext in
                ext.project === app.project && ext.productReferenceID.map(app.embeddedProductIDs.contains) == true
            }
            let usesInsider = app.sources.firstMatch(Patterns.initSDK) != nil
            guard usesInsider || !embedded.isEmpty else { skipped.append(app.name); continue }
            embedded.forEach { claimed.insert(ObjectIdentifier($0)) }
            report.sections += auditApp(app, embedded: embedded, orphans: extensions.filter { !isEmbeddedAnywhere($0, apps) })
        }

        if !skipped.isEmpty {
            report.notes.append("Skipped (no Insider SDK, no notification extensions): " + skipped.joined(separator: ", "))
        }
        if report.sections.isEmpty {
            var section = AuditSection(title: "Project")
            section.add("Insider SDK initialization", .fail(
                "No app target calls Insider.initWithLaunchOptions or embeds a notification extension.",
                fix: "Initialize the SDK in application(_:didFinishLaunchingWithOptions:): Insider.initWithLaunchOptions(launchOptions, partnerName: \"<partner>\", appGroup: \"<group>\")."))
            report.sections = [section]
        }
        return report
    }

    private func isEmbeddedAnywhere(_ ext: XcodeTarget, _ apps: [XcodeTarget]) -> Bool {
        apps.contains { app in ext.productReferenceID.map(app.embeddedProductIDs.contains) == true }
    }

    // MARK: - App target

    private func auditApp(_ app: XcodeTarget, embedded: [XcodeTarget], orphans: [XcodeTarget]) -> [AuditSection] {
        var s = AuditSection(title: "App: \(app.name)")
        let src = app.sources
        let fallbackFile = src.files.first?.url

        if src.isEmpty {
            s.add("Source files", .warn("Could not read this target's source files.",
                fix: "Make sure the project's source files exist on disk at the paths Xcode expects."))
        }

        s.add("UNUserNotificationCenter delegate", presence(src, Patterns.delegate,
            found: "UNUserNotificationCenter delegate is assigned",
            missing: "UNUserNotificationCenter delegate is not assigned.",
            fix: "In application(_:didFinishLaunchingWithOptions:) set UNUserNotificationCenter.current().delegate = self before Insider.initWithLaunchOptions. Without it, pushes are not shown while the app is in the foreground."),
            file: src.firstMatch(Patterns.delegate) ?? fallbackFile)

        s.add("Insider SDK initialized", presence(src, Patterns.initSDK,
            found: "Insider.initWithLaunchOptions is called",
            missing: "Insider.initWithLaunchOptions is not called.",
            fix: "Call Insider.initWithLaunchOptions(launchOptions, partnerName: \"<partner>\", appGroup: \"<group>\") in application(_:didFinishLaunchingWithOptions:)."),
            file: src.firstMatch(Patterns.initSDK) ?? fallbackFile)

        s.add("Foreground push view", presence(src, Patterns.foreground, severity: .warn,
            found: "Insider.setActiveForegroundPushView is called",
            missing: "Insider.setActiveForegroundPushView is not called.",
            fix: "Call Insider.setActiveForegroundPushView() after initWithLaunchOptions to show Insider pushes while the app is open."),
            file: src.firstMatch(Patterns.foreground) ?? fallbackFile)

        s.add("Insider callback", presence(src, Patterns.callback, severity: .warn,
            found: "Insider callback is registered",
            missing: "No Insider callback is registered.",
            fix: "Register a callback with Insider.registerCallback(with:sender:) before initWithLaunchOptions to handle push opens and deep links."),
            file: src.firstMatch(Patterns.callback) ?? fallbackFile)

        // Push capability
        if let ent = app.entitlements {
            if let env = ent["aps-environment"] as? String {
                s.add("Push Notifications capability", .pass("aps-environment = \"\(env)\""), file: app.entitlementsURL)
            } else {
                s.add("Push Notifications capability", .fail("aps-environment is missing from \(app.entitlementsURL!.lastPathComponent).",
                    fix: "Xcode → \(app.name) target → Signing & Capabilities → + Capability → Push Notifications."), file: app.entitlementsURL)
            }
        } else {
            s.add("Push Notifications capability", .fail("This target has no entitlements file (CODE_SIGN_ENTITLEMENTS is not set or the file is missing).",
                fix: "Xcode → \(app.name) target → Signing & Capabilities → + Capability → Push Notifications and App Groups."))
        }

        // Background modes
        let modes = app.infoPlist.flatMap { $0["UIBackgroundModes"] as? [String] } ?? []
        for mode in ["remote-notification", "location", "processing"] {
            s.add("Background mode \"\(mode)\"", modes.contains(mode)
                ? .pass("Enabled")
                : .fail("\"\(mode)\" is not in UIBackgroundModes.",
                    fix: "Xcode → \(app.name) target → Signing & Capabilities → Background Modes → enable Remote notifications, Location updates and Background processing."),
                file: app.infoPlistURL)
        }

        // App Group
        let appGroup = canonicalAppGroup(app)
        s.checks += appGroupChecks(target: app, expected: appGroup, role: "app")

        // Extensions present and embedded
        let services = embedded.filter { $0.kind == .serviceExtension }
        let contents = embedded.filter { $0.kind == .contentExtension }
        s.add("Notification Service Extension", extensionPresence(services, kind: .serviceExtension, orphans: orphans, appName: app.name))
        s.add("Notification Content Extension", extensionPresence(contents, kind: .contentExtension, orphans: orphans, appName: app.name))

        var sections = [s]
        for ext in services { sections.append(auditService(ext, app: app, appGroup: appGroup)) }
        for ext in contents { sections.append(auditContent(ext, app: app, appGroup: appGroup)) }
        return sections
    }

    private func extensionPresence(_ found: [XcodeTarget], kind: TargetKind, orphans: [XcodeTarget], appName: String) -> CheckStatus {
        let label = kind == .serviceExtension ? "Notification Service Extension" : "Notification Content Extension"
        let effect = kind == .serviceExtension ? "rich push images will not appear" : "the interactive carousel will not appear"
        if !found.isEmpty {
            return .pass("Embedded: " + found.map(\.name).joined(separator: ", "))
        }
        if let orphan = orphans.first(where: { $0.kind == kind }) {
            return .fail("\(orphan.name) exists but is not embedded in \(appName), so it never runs on the device and \(effect).",
                fix: "Xcode → \(appName) target → General → Frameworks, Libraries, and Embedded Content (or Build Phases → Embed Foundation Extensions) → add \(orphan.name).appex.")
        }
        return .fail("No \(label) is embedded in \(appName); \(effect).",
            fix: "Xcode → File → New → Target → \(label), then add InsiderMobileAdvancedNotification to it.")
    }

    // MARK: - Service extension

    private func auditService(_ ext: XcodeTarget, app: XcodeTarget, appGroup: String?) -> AuditSection {
        var s = AuditSection(title: "Service extension: \(ext.name)")
        let src = ext.sources
        let fallbackFile = src.files.first?.url

        s.add("Embedded in app", .pass("Embedded in \(app.name)"))
        s.add("Deployment target", deploymentTarget(ext, app: app))
        s.add("NSExtensionPrincipalClass", principalClass(ext), file: ext.infoPlistURL)

        let ats = ext.infoPlist.flatMap { PlistReader.value($0, ["NSAppTransportSecurity", "NSAllowsArbitraryLoads"]) as? Bool } ?? false
        s.add("App Transport Security", .info(ats
            ? "NSAllowsArbitraryLoads is on: HTTP image URLs can be downloaded."
            : "Default ATS: only HTTPS image URLs can be downloaded. If images are missing, check that the campaign image URL is HTTPS."),
            file: ext.infoPlistURL)

        let richPush = src.firstMatch(Patterns.richPush)
        s.add("showInsiderRichPush", presence(src, Patterns.richPush,
            found: "InsiderPushNotification.showInsiderRichPush is called",
            missing: "InsiderPushNotification.showInsiderRichPush is not called, so Insider images are never downloaded.",
            fix: "In didReceive(_:withContentHandler:), when userInfo[\"source\"] == \"Insider\", call InsiderPushNotification.showInsiderRichPush(...) and attach the result."),
            file: richPush ?? fallbackFile)

        if richPush != nil {
            if src.firstMatch(Patterns.sourceKey) != nil {
                s.add("Insider source check", .pass("userInfo[\"source\"] is checked"), file: src.firstMatch(Patterns.sourceKey))
            } else if src.firstMatch(Patterns.anyUserInfoKey) != nil {
                s.add("Insider source check", .fail("The rich push branch checks a userInfo key other than \"source\", so it never runs for Insider pushes.",
                    fix: "Check userInfo[\"source\"] as? String == \"Insider\" before calling showInsiderRichPush."), file: richPush)
            } else {
                s.add("Insider source check", .warn("Could not find the userInfo[\"source\"] check.",
                    fix: "Make sure the rich push branch runs when userInfo[\"source\"] == \"Insider\"."), file: richPush)
            }
        }

        s.add("serviceExtensionTimeWillExpire", presence(src, Patterns.expire, severity: .warn,
            found: "Fallback delivery on timeout is implemented",
            missing: "serviceExtensionTimeWillExpire is not implemented; slow image downloads can drop the notification.",
            fix: "Implement serviceExtensionTimeWillExpire() and call contentHandler(bestAttemptContent)."),
            file: src.firstMatch(Patterns.expire) ?? fallbackFile)

        s.checks += appGroupChecks(target: ext, expected: appGroup, role: "service extension")
        return s
    }

    // MARK: - Content extension

    private func auditContent(_ ext: XcodeTarget, app: XcodeTarget, appGroup: String?) -> AuditSection {
        var s = AuditSection(title: "Content extension: \(ext.name)")
        let src = ext.sources
        let fallbackFile = src.files.first?.url

        s.add("Embedded in app", .pass("Embedded in \(app.name)"))
        s.add("Deployment target", deploymentTarget(ext, app: app))

        let plist = ext.infoPlist ?? [:]
        let expected: [(String, [String], String)] = [
            ("UNNotificationExtensionCategory", ["NSExtension", "NSExtensionAttributes", "UNNotificationExtensionCategory"], "insider_int_push"),
            ("NSExtensionMainStoryboard", ["NSExtension", "NSExtensionMainStoryboard"], "InsiderInterface"),
        ]
        for (name, path, value) in expected {
            let actual = PlistReader.value(plist, path)
            let matches = (actual as? String) == value || (actual as? [String])?.contains(value) == true
            s.add(name, matches
                ? .pass("\"\(value)\"")
                : .fail("Expected \"\(value)\", found \(actual.map { "\"\($0)\"" } ?? "nothing").",
                    fix: "In \(ext.name)'s Info.plist set \(path.joined(separator: " → ")) to \"\(value)\"."),
                file: ext.infoPlistURL)
        }

        s.add("InsiderInterface.storyboard", StoryboardCheck.run(ext: ext, root: root))

        s.add("iCarousel outlet", presence(src, Patterns.carouselOutlet,
            found: "@IBOutlet iCarousel is declared",
            missing: "No @IBOutlet of type iCarousel is declared.",
            fix: "Declare @IBOutlet var carousel: iCarousel! and connect it in InsiderInterface.storyboard."),
            file: src.firstMatch(Patterns.carouselOutlet) ?? fallbackFile)
        s.add("interactivePushLoad", presence(src, Patterns.interactiveLoad,
            found: "InsiderPushNotification.interactivePushLoad is called",
            missing: "InsiderPushNotification.interactivePushLoad is not called; the carousel stays empty.",
            fix: "In didReceive(_:) call InsiderPushNotification.interactivePushLoad(appGroup, superView: view, notification: notification)."),
            file: src.firstMatch(Patterns.interactiveLoad) ?? fallbackFile)
        s.add("Next action", presence(src, Patterns.nextAction,
            found: "\"insider_int_push_next\" is handled",
            missing: "\"insider_int_push_next\" is not handled; the Next button does nothing.",
            fix: "In didReceive(_:completionHandler:) scroll the carousel when response.actionIdentifier == \"insider_int_push_next\"."),
            file: src.firstMatch(Patterns.nextAction) ?? fallbackFile)

        s.checks += appGroupChecks(target: ext, expected: appGroup, role: "content extension")
        return s
    }

    // MARK: - Shared checks

    /// The App Group the app passes to the SDK, or failing that, the app's only entitled group.
    private func canonicalAppGroup(_ app: XcodeTarget) -> String? {
        let literals = Set(app.sources.appGroupLiterals.map(\.group))
        if literals.count == 1 { return literals.first }
        if let match = literals.first(where: app.appGroups.contains) { return match }
        return app.appGroups.count == 1 ? app.appGroups.first : nil
    }

    private func appGroupChecks(target: XcodeTarget, expected: String?, role: String) -> [AuditCheck] {
        var checks: [AuditCheck] = []
        guard let expected else {
            checks.append(AuditCheck(name: "App Group", status: .warn("Could not determine the App Group passed to the SDK.",
                fix: "Pass the same appGroup string to Insider.initWithLaunchOptions, the service extension and the content extension, and enable that App Group on all three targets.")))
            return checks
        }
        if target.appGroups.contains(expected) {
            checks.append(AuditCheck(name: "App Group entitlement", status: .pass("\"\(expected)\" is enabled"), file: target.entitlementsURL))
        } else {
            checks.append(AuditCheck(name: "App Group entitlement", status: .fail(
                "\"\(expected)\" is not enabled on the \(role) (\(target.appGroups.isEmpty ? "no App Groups" : target.appGroups.joined(separator: ", "))).",
                fix: "Xcode → \(target.name) target → Signing & Capabilities → App Groups → enable \"\(expected)\"."), file: target.entitlementsURL))
        }
        let mismatched = target.sources.appGroupLiterals.filter { $0.group != expected }
        if let wrong = mismatched.first {
            checks.append(AuditCheck(name: "App Group in code", status: .fail(
                "\(wrong.file.lastPathComponent) uses \"\(wrong.group)\" but the app uses \"\(expected)\". Rich push and carousel data cannot be shared.",
                fix: "Use \"\(expected)\" in \(wrong.file.lastPathComponent)."), file: wrong.file))
        } else if !target.sources.appGroupLiterals.isEmpty {
            checks.append(AuditCheck(name: "App Group in code", status: .pass("Code uses \"\(expected)\"")))
        }
        return checks
    }

    private func deploymentTarget(_ ext: XcodeTarget, app: XcodeTarget) -> CheckStatus {
        guard let extVersion = ext.deploymentTarget, let appVersion = app.deploymentTarget else {
            return .info("Could not read IPHONEOS_DEPLOYMENT_TARGET for comparison.")
        }
        if extVersion.compare(appVersion, options: .numeric) == .orderedDescending {
            return .warn("\(ext.name) requires iOS \(extVersion) but \(app.name) supports iOS \(appVersion); on iOS \(appVersion)–\(extVersion) devices the extension does not run.",
                fix: "Set \(ext.name)'s Minimum Deployments to iOS \(appVersion) (the same as the app).")
        }
        return .pass("iOS \(extVersion) (app: iOS \(appVersion))")
    }

    private func principalClass(_ ext: XcodeTarget) -> CheckStatus {
        guard let raw = ext.infoPlist.flatMap({ PlistReader.string($0, ["NSExtension", "NSExtensionPrincipalClass"]) }) else {
            return .fail("NSExtensionPrincipalClass is missing from the extension's Info.plist, so iOS cannot start it.",
                fix: "Set NSExtension → NSExtensionPrincipalClass to $(PRODUCT_MODULE_NAME).NotificationService (Swift) or NotificationService (Objective-C).")
        }
        let className = String(raw.split(separator: ".").last ?? Substring(raw))
        let declared = ext.sources.firstMatch([#"class\s+\#(className)\b"#, #"@implementation\s+\#(className)\b"#]) != nil
        return declared
            ? .pass("\(raw) → class \(className) found")
            : .fail("NSExtensionPrincipalClass is \"\(raw)\" but no class \(className) exists in this target, so iOS cannot start the extension.",
                fix: "Set NSExtensionPrincipalClass to the extension's UNNotificationServiceExtension subclass (Swift: $(PRODUCT_MODULE_NAME).<ClassName>).")
    }

    private enum Severity { case fail, warn }

    /// PASS if a pattern is found; otherwise FAIL (or WARN). In Objective-C targets a miss is
    /// only a WARN, because call shapes vary more than this text match can verify.
    private func presence(_ src: SourceSet, _ patterns: [String], severity: Severity = .fail,
                          found: String, missing: String, fix: String) -> CheckStatus {
        if src.firstMatch(patterns) != nil { return .pass(found) }
        if severity == .warn { return .warn(missing, fix: fix) }
        if src.hasObjC { return .warn(missing + " (Objective-C code: could not verify automatically)", fix: fix) }
        return .fail(missing, fix: fix)
    }
}

enum Patterns {
    static let delegate = [#"UNUserNotificationCenter\.current\(\)\.delegate\s*="#,
                           #"currentNotificationCenter\]\.delegate\s*="#,
                           #"currentNotificationCenter\]\s+setDelegate:"#]
    static let initSDK = [#"Insider\.initWithLaunchOptions"#, #"\[Insider\s+initWithLaunchOptions:"#]
    static let foreground = [#"setActiveForegroundPushView"#]
    static let callback = [#"Insider\.register\w*Callback"#, #"\[Insider\s+register\w*Callback"#]
    static let richPush = [#"showInsiderRichPush"#]
    static let expire = [#"serviceExtensionTimeWillExpire"#]
    static let sourceKey = [#"userInfo\[\s*@?"source"\s*\]"#, #"(objectForKey|valueForKey):\s*@"source""#]
    static let anyUserInfoKey = [#"userInfo\[\s*@?"[^"]+"\s*\]"#]
    static let carouselOutlet = [#"IBOutlet[^\n]*iCarousel"#]
    static let interactiveLoad = [#"interactivePushLoad"#]
    static let nextAction = [#"insider_int_push_next"#]
}
