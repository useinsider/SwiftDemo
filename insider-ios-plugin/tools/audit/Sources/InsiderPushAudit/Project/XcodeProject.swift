import Foundation

/// A parsed `.xcodeproj`. `project.pbxproj` is an old-style (OpenStep) plist,
/// which `PropertyListSerialization` reads natively, so no third-party parser is needed.
final class XcodeProject {
    let url: URL
    var dir: URL { url.deletingLastPathComponent() }
    var name: String { url.deletingPathExtension().lastPathComponent }

    private let objects: [String: [String: Any]]
    private let root: [String: Any]
    private var parents: [String: String] = [:]
    private var pathCache: [String: URL?] = [:]
    private(set) var targets: [XcodeTarget] = []

    init?(url: URL) {
        let pbx = url.appendingPathComponent("project.pbxproj")
        guard let data = try? Data(contentsOf: pbx),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let objects = plist["objects"] as? [String: [String: Any]],
              let rootID = plist["rootObject"] as? String,
              let root = objects[rootID] else { return nil }
        self.url = url
        self.objects = objects
        self.root = root

        for (id, obj) in objects {
            for child in obj["children"] as? [String] ?? [] { parents[child] = id }
        }
        let targetIDs = root["targets"] as? [String] ?? []
        targets = targetIDs.compactMap { XcodeTarget(id: $0, project: self) }
    }

    /// Every Xcode 16+ synchronized folder in the project.
    var synchronizedGroupIDs: [String] {
        objects.compactMap { $0.value["isa"] as? String == "PBXFileSystemSynchronizedRootGroup" ? $0.key : nil }
    }

    func object(_ id: String?) -> [String: Any]? {
        guard let id else { return nil }
        return objects[id]
    }

    /// Absolute location of a file reference, group or synchronized folder.
    func path(of id: String) -> URL? {
        if let cached = pathCache[id] { return cached }
        let result = resolvePath(id)
        pathCache[id] = result
        return result
    }

    private func resolvePath(_ id: String) -> URL? {
        guard let obj = objects[id] else { return nil }
        let path = obj["path"] as? String
        switch obj["sourceTree"] as? String ?? "<group>" {
        case "<absolute>":
            return path.map { URL(fileURLWithPath: $0) }
        case "SOURCE_ROOT":
            return path.map { dir.appendingPathComponent($0) } ?? dir
        case "<group>":
            let base = parents[id].flatMap { self.path(of: $0) } ?? projectRoot
            return path.map { base.appendingPathComponent($0) } ?? base
        default:
            return nil // BUILT_PRODUCTS_DIR, SDKROOT, DEVELOPER_DIR: not source files
        }
    }

    private var projectRoot: URL {
        let dirPath = root["projectDirPath"] as? String ?? ""
        return dirPath.isEmpty ? dir : dir.appendingPathComponent(dirPath)
    }

    /// Files a build file stands for (a variant group such as Base.lproj expands to its children).
    func files(forBuildFile buildFileID: String) -> [URL] {
        guard let refID = object(buildFileID)?["fileRef"] as? String, let ref = object(refID) else { return [] }
        if ref["isa"] as? String == "PBXVariantGroup" {
            return (ref["children"] as? [String] ?? []).compactMap { path(of: $0) }
        }
        return path(of: refID).map { [$0] } ?? []
    }

    func buildSettings(configurationListID: String?, preferred: String = "Debug") -> (settings: [String: Any], xcconfig: URL?) {
        guard let list = object(configurationListID),
              let configIDs = list["buildConfigurations"] as? [String] else { return ([:], nil) }
        let configs = configIDs.compactMap { object($0) }
        guard let config = configs.first(where: { $0["name"] as? String == preferred }) ?? configs.first else { return ([:], nil) }
        let xcconfig = (config["baseConfigurationReference"] as? String).flatMap { path(of: $0) }
        return (config["buildSettings"] as? [String: Any] ?? [:], xcconfig)
    }

    var projectBuildSettings: (settings: [String: Any], xcconfig: URL?) {
        buildSettings(configurationListID: root["buildConfigurationList"] as? String)
    }
}

enum TargetKind: Equatable {
    case app
    case serviceExtension
    case contentExtension
    case other
}

final class XcodeTarget {
    let id: String
    let name: String
    let productType: String
    /// Strong on purpose: the project–target cycle lives for the whole (short) process run.
    let project: XcodeProject
    let settings: BuildSettings
    let productReferenceID: String?
    private(set) var sourceFiles: [URL] = []
    private(set) var resourceFiles: [URL] = []
    /// Product reference ids of extensions copied into this target's PlugIns folder.
    private(set) var embeddedProductIDs: Set<String> = []
    private(set) var kind: TargetKind = .other

    init?(id: String, project: XcodeProject) {
        guard let obj = project.object(id), obj["isa"] as? String == "PBXNativeTarget" else { return nil }
        self.id = id
        self.project = project
        name = obj["name"] as? String ?? id
        productType = obj["productType"] as? String ?? ""
        productReferenceID = obj["productReference"] as? String

        let projectLevel = project.projectBuildSettings
        let targetLevel = project.buildSettings(configurationListID: obj["buildConfigurationList"] as? String)
        settings = BuildSettings(
            layers: [
                XCConfig.load(projectLevel.xcconfig),
                BuildSettings.flatten(projectLevel.settings),
                XCConfig.load(targetLevel.xcconfig),
                BuildSettings.flatten(targetLevel.settings),
            ],
            builtins: [
                "SRCROOT": project.dir.path,
                "PROJECT_DIR": project.dir.path,
                "SOURCE_ROOT": project.dir.path,
                "TARGET_NAME": name,
                "PROJECT_NAME": project.name,
            ]
        )

        collectFiles(obj)
        kind = classify()
    }

    private func collectFiles(_ obj: [String: Any]) {
        for phaseID in obj["buildPhases"] as? [String] ?? [] {
            guard let phase = project.object(phaseID) else { continue }
            let buildFiles = phase["files"] as? [String] ?? []
            switch phase["isa"] as? String {
            case "PBXSourcesBuildPhase":
                sourceFiles += buildFiles.flatMap { project.files(forBuildFile: $0) }
            case "PBXResourcesBuildPhase":
                resourceFiles += buildFiles.flatMap { project.files(forBuildFile: $0) }
            case "PBXCopyFilesBuildPhase" where "\(phase["dstSubfolderSpec"] ?? "")" == "13":
                for bf in buildFiles {
                    if let ref = project.object(bf)?["fileRef"] as? String { embeddedProductIDs.insert(ref) }
                }
            default:
                break
            }
        }

        // Xcode 16+ synchronized folders. An exception set for this target means opposite things:
        // in a folder the target owns, its files are EXCLUDED; in a folder the target does not
        // own, its files are ADDED to the target (how shared sources reach extensions).
        let owned = Set(obj["fileSystemSynchronizedGroups"] as? [String] ?? [])
        for groupID in project.synchronizedGroupIDs {
            guard let group = project.object(groupID), let folder = project.path(of: groupID) else { continue }
            var listed = Set<String>()
            for excID in group["exceptions"] as? [String] ?? [] {
                guard let exc = project.object(excID), exc["target"] as? String == id else { continue }
                listed.formUnion(exc["membershipExceptions"] as? [String] ?? [])
            }
            if owned.contains(groupID) {
                for file in FileWalker.files(under: folder) {
                    let relative = String(file.path.dropFirst(folder.path.count + 1))
                    if !listed.contains(relative) { addSynchronized(file) }
                }
            } else {
                for relative in listed { addSynchronized(folder.appendingPathComponent(relative)) }
            }
        }
    }

    private func addSynchronized(_ file: URL) {
        switch file.pathExtension {
        case "swift", "m", "mm", "c", "cpp": sourceFiles.append(file)
        case "storyboard", "xib", "xcassets", "json", "png", "jpg": resourceFiles.append(file)
        default: break
        }
    }

    private func classify() -> TargetKind {
        if productType == "com.apple.product-type.application" { return .app }
        guard productType == "com.apple.product-type.app-extension" else { return .other }
        switch infoPlist.flatMap({ PlistReader.string($0, ["NSExtension", "NSExtensionPointIdentifier"]) }) {
        case "com.apple.usernotifications.service": return .serviceExtension
        case "com.apple.usernotifications.content-extension": return .contentExtension
        case .some: return .other
        case nil:
            // No readable Info.plist: fall back to what the code subclasses.
            let code = sources.text
            if code.contains("UNNotificationServiceExtension") { return .serviceExtension }
            if code.contains("UNNotificationContentExtension") { return .contentExtension }
            return .other
        }
    }

    // MARK: - Derived

    var infoPlistURL: URL? { settings.path("INFOPLIST_FILE", relativeTo: project.dir) }
    var infoPlist: [String: Any]? { infoPlistURL.flatMap { PlistReader.load($0) } }
    var entitlementsURL: URL? { settings.path("CODE_SIGN_ENTITLEMENTS", relativeTo: project.dir) }
    var entitlements: [String: Any]? { entitlementsURL.flatMap { PlistReader.load($0) } }
    var appGroups: [String] { entitlements?["com.apple.security.application-groups"] as? [String] ?? [] }
    var deploymentTarget: String? { settings["IPHONEOS_DEPLOYMENT_TARGET"] }

    private var _sources: SourceSet?
    var sources: SourceSet {
        if let s = _sources { return s }
        let s = SourceSet(files: sourceFiles)
        _sources = s
        return s
    }
}

/// Recursive file listing that skips dependency and build folders.
enum FileWalker {
    static let skipped: Set<String> = ["Pods", "Carthage", ".build", "DerivedData", "node_modules", ".git", ".insider-backup", "build", ".swiftpm"]

    static func files(under dir: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var result: [URL] = []
        for case let url as URL in e {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                if skipped.contains(url.lastPathComponent) || url.pathExtension == "xcodeproj" || url.pathExtension == "xcworkspace" {
                    e.skipDescendants()
                }
                continue
            }
            result.append(url)
        }
        return result
    }

    static func xcodeProjects(under dir: URL) -> [URL] {
        if dir.pathExtension == "xcodeproj" { return [dir] }
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var result: [URL] = []
        for case let url as URL in e {
            if skipped.contains(url.lastPathComponent) { e.skipDescendants(); continue }
            if url.pathExtension == "xcodeproj" { result.append(url); e.skipDescendants() }
            else if url.pathExtension == "xcworkspace" { e.skipDescendants() }
        }
        return result.sorted { $0.path < $1.path }
    }
}
