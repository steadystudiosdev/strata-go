import Foundation

/// Who runs this build of the app, from `REPORT_ADDRESS` in `Config/Local.xcconfig`.
enum AppContact {
    /// Where reports about people are emailed, or nil when this build has no one to send them
    /// to: the app then offers Block but not Report.
    static let reportAddress = address(in: Bundle.main.infoDictionary)

    static func address(in info: [String: Any]?) -> String? {
        let address = (info?["ReportAddress"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return address.isEmpty ? nil : address
    }
}
