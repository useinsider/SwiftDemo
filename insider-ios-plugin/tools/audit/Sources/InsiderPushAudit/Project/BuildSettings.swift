import Foundation

/// Build settings for one target and configuration, layered the way Xcode resolves them
/// (project xcconfig < project < target xcconfig < target), with `$(VAR)` expansion.
struct BuildSettings {
    private let merged: [String: String]
    private let builtins: [String: String]

    init(layers: [[String: String]], builtins: [String: String]) {
        var merged: [String: String] = [:]
        for layer in layers {
            for (key, value) in layer {
                // `$(inherited)` pulls in the value from the layer below.
                let below = merged[key] ?? ""
                merged[key] = value.replacingOccurrences(of: "$(inherited)", with: below)
                    .replacingOccurrences(of: "${inherited}", with: below)
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        self.merged = merged
        var builtins = builtins
        let productName = merged["PRODUCT_NAME"].map { Self.expand($0, merged, builtins, depth: 0) } ?? builtins["TARGET_NAME"] ?? ""
        builtins["PRODUCT_NAME"] = productName
        builtins["PRODUCT_MODULE_NAME"] = String(productName.map { $0.isLetter || $0.isNumber ? $0 : "_" })
        self.builtins = builtins
    }

    subscript(key: String) -> String? {
        guard let raw = merged[key] ?? builtins[key] else { return nil }
        let value = Self.expand(raw, merged, builtins, depth: 0)
        return value.isEmpty ? nil : value
    }

    func path(_ key: String, relativeTo dir: URL) -> URL? {
        guard let value = self[key]?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) else { return nil }
        return value.hasPrefix("/") ? URL(fileURLWithPath: value) : dir.appendingPathComponent(value)
    }

    private static func expand(_ value: String, _ merged: [String: String], _ builtins: [String: String], depth: Int) -> String {
        guard depth < 6, value.contains("$") else { return value }
        let pattern = #"\$[\(\{]([A-Za-z0-9_]+)(?::[^\)\}]*)?[\)\}]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return value }
        var result = value
        let ns = value as NSString
        for match in regex.matches(in: value, range: NSRange(location: 0, length: ns.length)).reversed() {
            let key = ns.substring(with: match.range(at: 1))
            guard let replacement = merged[key] ?? builtins[key] else { continue } // leave unknown variables in place
            let expanded = expand(replacement, merged, builtins, depth: depth + 1)
            result = (result as NSString).replacingCharacters(in: match.range, with: expanded)
        }
        return result
    }

    static func flatten(_ raw: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in raw {
            if let s = value as? String { out[key] = s }
            else if let a = value as? [String] { out[key] = a.joined(separator: " ") }
            else { out[key] = "\(value)" }
        }
        return out
    }
}

enum XCConfig {
    /// Parses `KEY = VALUE` lines and `#include` directives. Conditional keys such as
    /// `KEY[sdk=iphoneos*]` are used only when no plain key is set.
    static func load(_ url: URL?, depth: Int = 0) -> [String: String] {
        guard let url, depth < 5, let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var plain: [String: String] = [:]
        var conditional: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine
            if let comment = line.range(of: "//") { line = String(line[..<comment.lowerBound]) }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#include") {
                let file = line.components(separatedBy: "\"").dropFirst().first ?? ""
                if !file.isEmpty {
                    let included = load(url.deletingLastPathComponent().appendingPathComponent(file), depth: depth + 1)
                    plain.merge(included) { _, new in new }
                }
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let bracket = key.firstIndex(of: "[") {
                conditional[String(key[..<bracket])] = value
            } else if !key.isEmpty {
                plain[key] = value
            }
        }
        return conditional.merging(plain) { _, p in p }
    }
}

enum PlistReader {
    static func load(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    static func value(_ dict: [String: Any], _ keyPath: [String]) -> Any? {
        var current: Any = dict
        for key in keyPath {
            guard let d = current as? [String: Any], let next = d[key] else { return nil }
            current = next
        }
        return current
    }

    static func string(_ dict: [String: Any], _ keyPath: [String]) -> String? {
        value(dict, keyPath) as? String
    }
}

/// The text of a target's Swift and Objective-C sources, for pattern checks.
struct SourceSet {
    let files: [(url: URL, text: String)]

    init(files urls: [URL]) {
        files = urls
            .filter { ["swift", "m", "mm", "h"].contains($0.pathExtension) }
            .compactMap { url in (try? String(contentsOf: url, encoding: .utf8)).map { (url, $0) } }
    }

    var text: String { files.map(\.text).joined(separator: "\n") }
    var hasObjC: Bool { files.contains { ["m", "mm"].contains($0.url.pathExtension) } }
    var isEmpty: Bool { files.isEmpty }

    /// First file whose text matches any of the regular expressions.
    func firstMatch(_ patterns: [String]) -> URL? {
        for file in files {
            for p in patterns where file.text.range(of: p, options: .regularExpression) != nil {
                return file.url
            }
        }
        return nil
    }

    /// App Group literals (Swift `"group.x"` or Objective-C `@"group.x"`).
    var appGroupLiterals: [(group: String, file: URL)] {
        var found: [(String, URL)] = []
        let regex = try! NSRegularExpression(pattern: #"@?"(group\.[A-Za-z0-9._-]+)""#)
        for file in files {
            let ns = file.text as NSString
            for m in regex.matches(in: file.text, range: NSRange(location: 0, length: ns.length)) {
                found.append((ns.substring(with: m.range(at: 1)), file.url))
            }
        }
        return found
    }
}
