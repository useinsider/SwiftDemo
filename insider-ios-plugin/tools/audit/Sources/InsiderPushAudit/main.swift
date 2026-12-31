import Foundation

enum Version {
    static let current = "1.0.0"
}

let usage = """
Usage:
  InsiderPushAudit [--xcode] [PROJECT_PATH]   Audit an iOS project (default: current folder)
  InsiderPushAudit payload FILE|-              Check an APNs payload (JSON file, or - for stdin)
  InsiderPushAudit --version
"""

var args = Array(CommandLine.arguments.dropFirst())

if args.contains("--version") {
    print(Version.current)
    exit(0)
}
if args.contains("--help") || args.contains("-h") {
    print(usage)
    exit(0)
}

if args.first == "payload" {
    guard args.count == 2 else { fputs(usage + "\n", stderr); exit(2) }
    let source = args[1]
    let data = source == "-"
        ? FileHandle.standardInput.readDataToEndOfFile()
        : FileManager.default.contents(atPath: source)
    guard let data else {
        fputs("error: [Insider Push Audit] cannot read \(source)\n", stderr)
        exit(2)
    }
    let report = PayloadCheck.run(data: data, label: source == "-" ? "stdin" : source)
    ConsoleReporter.print(report, title: "Insider Push Payload Check")
    exit(report.failCount > 0 ? 1 : 0)
}

let xcodeMode = args.contains("--xcode")
args.removeAll { $0 == "--xcode" }
let path = args.first ?? FileManager.default.currentDirectoryPath
var isDir: ObjCBool = false
guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
    fputs("error: [Insider Push Audit] folder does not exist — \(path)\n", stderr)
    exit(2)
}

let report = Auditor(root: URL(fileURLWithPath: path).standardizedFileURL).run()
if xcodeMode {
    XcodeReporter.print(report)
} else {
    ConsoleReporter.print(report, title: "Insider Push Integration Audit")
}
exit(report.failCount > 0 ? 1 : 0)
