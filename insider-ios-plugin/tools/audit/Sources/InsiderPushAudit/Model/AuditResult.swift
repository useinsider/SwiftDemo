import Foundation

enum CheckStatus {
    case pass(String)
    /// Informational line; never counted as a problem.
    case info(String)
    case warn(String, fix: String)
    case fail(String, fix: String)

    var message: String {
        switch self {
        case .pass(let m), .info(let m), .warn(let m, _), .fail(let m, _): return m
        }
    }

    var fix: String? {
        switch self {
        case .pass, .info: return nil
        case .warn(_, let f), .fail(_, let f): return f
        }
    }
}

struct AuditCheck {
    let name: String
    let status: CheckStatus
    /// File the check is about, used to place Xcode diagnostics inline.
    var file: URL? = nil
}

struct AuditSection {
    let title: String
    var checks: [AuditCheck] = []

    mutating func add(_ name: String, _ status: CheckStatus, file: URL? = nil) {
        checks.append(AuditCheck(name: name, status: status, file: file))
    }
}

struct AuditReport {
    let projectPath: String
    var notes: [String] = []
    var sections: [AuditSection] = []

    var checks: [AuditCheck] { sections.flatMap(\.checks) }

    var passCount: Int { checks.filter { if case .pass = $0.status { return true }; return false }.count }
    var warnCount: Int { checks.filter { if case .warn = $0.status { return true }; return false }.count }
    var failCount: Int { checks.filter { if case .fail = $0.status { return true }; return false }.count }
    var countedTotal: Int { passCount + warnCount + failCount }
}
