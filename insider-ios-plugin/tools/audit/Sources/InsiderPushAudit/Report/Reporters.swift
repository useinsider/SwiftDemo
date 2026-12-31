import Foundation

enum ConsoleReporter {
    private static let reset = "\u{001B}[0m", bold = "\u{001B}[1m", green = "\u{001B}[32m"
    private static let yellow = "\u{001B}[33m", red = "\u{001B}[31m", cyan = "\u{001B}[36m", dim = "\u{001B}[2m"

    static func print(_ report: AuditReport, title: String) {
        Swift.print("")
        Swift.print("\(bold)\(cyan)━━━ \(title) ━━━\(reset)")
        Swift.print("\(dim)Tool version: \(Version.current)\(reset)")
        Swift.print("\(dim)Input: \(report.projectPath)\(reset)")
        for note in report.notes { Swift.print("\(dim)\(note)\(reset)") }
        Swift.print("")

        for section in report.sections {
            Swift.print("\(bold)[\(section.title)]\(reset)")
            for check in section.checks {
                let (color, icon) = style(check.status)
                Swift.print("  \(color)\(icon) \(check.name)\(reset)")
                Swift.print("    \(color)\(check.status.message)\(reset)")
                if let fix = check.status.fix { Swift.print("    \(dim)FIX: \(fix)\(reset)") }
            }
            Swift.print("")
        }

        Swift.print("\(bold)━━━ Summary ━━━\(reset)")
        Swift.print("  \(green)PASS \(report.passCount)/\(report.countedTotal)\(reset)  \(yellow)WARN \(report.warnCount)\(reset)  \(red)FAIL \(report.failCount)\(reset)")
        Swift.print("")
        if report.failCount > 0 {
            Swift.print("\(red)\(bold)\(report.failCount) failure(s) detected. Fix them before testing push notifications.\(reset)")
        } else if report.warnCount > 0 {
            Swift.print("\(yellow)\(bold)No critical failures. Review warnings above.\(reset)")
        } else {
            Swift.print("\(green)\(bold)All checks passed.\(reset)")
        }
        Swift.print("")
    }

    private static func style(_ status: CheckStatus) -> (String, String) {
        switch status {
        case .pass: return (green, "✓")
        case .info: return (cyan, "ℹ")
        case .warn: return (yellow, "⚠")
        case .fail: return (red, "✗")
        }
    }
}

/// Xcode build-phase output (`path: error: message`), so issues show in the Issue Navigator.
enum XcodeReporter {
    static func print(_ report: AuditReport) {
        for section in report.sections {
            for check in section.checks {
                let severity: String
                switch check.status {
                case .fail: severity = "error"
                case .warn: severity = "warning"
                case .pass, .info: continue
                }
                let text = "[Insider] \(section.title) — \(check.name): \(check.status.message) FIX: \(check.status.fix ?? "")"
                if let file = check.file { Swift.print("\(file.path): \(severity): \(text)") }
                else { Swift.print("\(severity): \(text)") }
            }
        }
        if report.failCount > 0 {
            Swift.print("error: [Insider Push Audit] \(report.failCount) failure(s), \(report.warnCount) warning(s).")
        } else if report.warnCount > 0 {
            Swift.print("warning: [Insider Push Audit] \(report.warnCount) warning(s).")
        }
    }
}
