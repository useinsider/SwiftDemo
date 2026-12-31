import Foundation

/// The content extension needs InsiderInterface.storyboard with NotificationViewController
/// resolvable at runtime. SPM/Carthage projects ship their own copy; CocoaPods ships it
/// inside Pods/ without a module, which must be set (by hand or by a Podfile post_install hook).
enum StoryboardCheck {
    static func run(ext: XcodeTarget, root: URL) -> CheckStatus {
        if let own = ext.resourceFiles.first(where: { $0.lastPathComponent == "InsiderInterface.storyboard" }) {
            guard let xml = try? String(contentsOf: own, encoding: .utf8) else {
                return .warn("Could not read \(own.lastPathComponent).", fix: "Check that the file exists on disk.")
            }
            if xml.contains(#"customModuleProvider="target""#) { return .pass("In \(ext.name), module inherited from target") }
            if xml.contains("customModule=") { return .pass("In \(ext.name), module set explicitly") }
            return .fail("InsiderInterface.storyboard has no module on Notification View Controller, so NotificationViewController is not found at runtime.",
                fix: "Open InsiderInterface.storyboard → Notification View Controller → Identity Inspector → check \"Inherit Module From Target\".")
        }

        if let pods = podsStoryboard(root: root) {
            let xml = (try? String(contentsOf: pods, encoding: .utf8)) ?? ""
            if xml.contains(#"customModule="\#(ext.name)""#) {
                return .pass("CocoaPods storyboard module set to \(ext.name)")
            }
            return .warn("The CocoaPods copy of InsiderInterface.storyboard has no module set to \(ext.name). pod install resets it.",
                fix: "Add a Podfile post_install hook that sets customModule=\"\(ext.name)\", or after every pod install open Pods/…/InsiderInterface.storyboard → Notification View Controller → Class NotificationViewController, Module \(ext.name), uncheck \"Inherit Module From Target\".")
        }

        let podfile = (try? String(contentsOf: root.appendingPathComponent("Podfile"), encoding: .utf8)) ?? ""
        if podfile.contains("InsiderMobileAdvancedNotification") {
            return .warn("The Podfile uses InsiderMobileAdvancedNotification but Pods/ is not installed, so the storyboard cannot be checked.",
                fix: "Run pod install, then run the audit again.")
        }
        return .fail("InsiderInterface.storyboard is not part of \(ext.name), so the carousel cannot load.",
            fix: "SPM/Carthage: copy InsiderInterface.storyboard (from the Insider SwiftDemo project) into \(ext.name), add it to the target, and check \"Inherit Module From Target\".")
    }

    private static func podsStoryboard(root: URL) -> URL? {
        let pod = root.appendingPathComponent("Pods/InsiderMobileAdvancedNotification")
        guard let e = FileManager.default.enumerator(at: pod, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in e where url.lastPathComponent == "InsiderInterface.storyboard" { return url }
        return nil
    }
}

/// Reads the installed Insider SDK versions from lock files. Report-only; no network.
enum SDKVersions {
    static func detect(root: URL) -> [String] {
        var found: [String: String] = [:]

        if let lock = try? String(contentsOf: root.appendingPathComponent("Podfile.lock"), encoding: .utf8) {
            let regex = try! NSRegularExpression(pattern: #"^\s*- (Insider[A-Za-z]*) \(([^)]+)\)"#, options: .anchorsMatchLines)
            let ns = lock as NSString
            for m in regex.matches(in: lock, range: NSRange(location: 0, length: ns.length)) {
                found[ns.substring(with: m.range(at: 1)) + " (CocoaPods)"] = ns.substring(with: m.range(at: 2))
            }
        }

        if let resolved = try? String(contentsOf: root.appendingPathComponent("Cartfile.resolved"), encoding: .utf8) {
            let regex = try! NSRegularExpression(pattern: #"/(Insider[A-Za-z]*)(?:\.json)?"\s+"([^"]+)""#)
            let ns = resolved as NSString
            for m in regex.matches(in: resolved, range: NSRange(location: 0, length: ns.length)) {
                found[ns.substring(with: m.range(at: 1)) + " (Carthage)"] = ns.substring(with: m.range(at: 2))
            }
        }

        for url in FileWalker.files(under: root).filter({ $0.lastPathComponent == "Package.resolved" }) + packageResolvedInBundles(root) {
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let pins = (json["pins"] as? [[String: Any]]) ?? ((json["object"] as? [String: Any])?["pins"] as? [[String: Any]]) ?? []
            for pin in pins {
                let identity = (pin["identity"] as? String) ?? (pin["package"] as? String) ?? ""
                let location = (pin["location"] as? String) ?? (pin["repositoryURL"] as? String) ?? ""
                guard identity.lowercased().contains("insider") || location.lowercased().contains("useinsider") else { continue }
                let state = pin["state"] as? [String: Any]
                found["\(identity) (SPM)"] = (state?["version"] as? String) ?? (state?["revision"] as? String).map { String($0.prefix(8)) } ?? "?"
            }
        }

        if found.isEmpty { return ["Insider SDK version: not found in Podfile.lock, Package.resolved or Cartfile.resolved"] }
        return ["Insider SDK version: " + found.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")]
    }

    /// Package.resolved files live inside .xcodeproj/.xcworkspace bundles, which FileWalker skips.
    private static func packageResolvedInBundles(_ root: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var result: [URL] = []
        for case let url as URL in e {
            if FileWalker.skipped.contains(url.lastPathComponent) { e.skipDescendants(); continue }
            if url.lastPathComponent == "Package.resolved", url.path.contains(".xcodeproj/") || url.path.contains(".xcworkspace/") {
                result.append(url)
            }
        }
        return result
    }
}
