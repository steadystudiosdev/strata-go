import SwiftUI

/// Report and Block, which the App Store asks of apps where people chat and build
/// (App Review Guideline 1.2), and the way to ask Substrata to delete an account (5.1.1(v)).
///
/// Reports go by email to whoever runs this app, who acts on them and passes them to the
/// server's operator where needed. Accounts belong to the server, so deleting one is a
/// request to its operator: for substrata.info that is Glare Technologies, who have no
/// self-serve deletion page.
enum Safety {
    /// Where reports go, or nil when this build has no one to send them to.
    static let reportAddress = AppContact.reportAddress
    /// Substrata's contact address, from the footer of substrata.info.
    static let substrataContact = "contact@glaretechnologies.com"

    enum Reason: String, CaseIterable, Identifiable {
        case harassment = "Harassment or bullying"
        case hate = "Hate speech"
        case sexual = "Sexual content"
        case spam = "Spam or scams"
        case impersonation = "Pretending to be someone"
        case other = "Something else"
        var id: String { rawValue }
    }

    /// A ready-to-send email reporting `name`, with what they said when the report started from
    /// a chat line.
    static func reportURL(name: String, reason: Reason, said: String?, reporter: String?, host: String) -> URL? {
        guard let reportAddress else { return nil }
        var body = """
        Person reported: \(name)
        Reason: \(reason.rawValue)
        Server: \(host.isEmpty ? "substrata.info" : host)
        Reported by: \(reporter ?? "a guest")
        Time: \(Date().formatted(.iso8601))
        """
        if let said { body += "\n\nWhat they said:\n\(said)" }
        body += "\n\nAnything else (optional):\n"
        return mailURL(to: reportAddress, subject: "Strata Go report: \(name)", body: body)
    }

    /// A ready-to-send email asking the server's operator to delete `username`.
    static func deletionURL(username: String, host: String) -> URL? {
        guard let address = deletionAddress(host: host) else { return nil }
        let host = host.isEmpty ? "substrata.info" : host
        let body = """
        Hello,

        Please delete my account "\(username)" on \(host), and the data that belongs to it.

        I'm sending this from the email address I signed up with.

        Thank you.
        """
        return mailURL(to: address, subject: "Please delete my account: \(username)", body: body)
    }

    /// Who deletes accounts on `host`: Glare Technologies for substrata.info. For other servers
    /// there is no known contact, so the request goes to whoever runs this app to pass on, or
    /// nowhere (nil) when there is no one.
    static func deletionAddress(host: String) -> String? {
        host.isEmpty || host == "substrata.info" ? substrataContact : reportAddress
    }

    private static func mailURL(to: String, subject: String, body: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = to
        parts.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body)]
        return parts.url
    }
}

/// What a person's name and chat lines offer on a long press: report them, and block or unblock.
struct PersonSafetyMenu: View {
    @EnvironmentObject private var session: WorldSession
    let name: String
    /// The chat line the menu was opened on, sent along with a report.
    var said: String?
    @Binding var report: ReportTarget?

    var body: some View {
        if name != session.loggedInUser?.username {
            if Safety.reportAddress != nil {
                Button("Report \(name)…", systemImage: "exclamationmark.bubble") {
                    report = ReportTarget(name: name, said: said)
                }
            }
            if session.isBlocked(name) {
                Button("Unblock \(name)", systemImage: "person.crop.circle.badge.checkmark") { session.unblock(name) }
            } else {
                Button("Block \(name)", systemImage: "person.crop.circle.badge.xmark", role: .destructive) {
                    session.block(name)
                }
            }
        }
    }
}

/// Who a report is about, and what they said.
struct ReportTarget: Identifiable {
    let name: String
    let said: String?
    var id: String { name + (said ?? "") }
}

/// Picks why a person is reported, then opens a filled-in email. Offers to block them too.
struct ReportSheet: View {
    @EnvironmentObject private var session: WorldSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let target: ReportTarget
    @State private var reason: Safety.Reason = .harassment
    @State private var alsoBlock = true
    @State private var noMail = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Reason", selection: $reason) {
                        ForEach(Safety.Reason.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Why are you reporting \(target.name)?")
                }
                if let said = target.said {
                    Section("What they said") { Text(said).foregroundStyle(.secondary) }
                }
                Section {
                    Toggle("Also block \(target.name)", isOn: $alsoBlock)
                } footer: {
                    Text("Your report goes by email to \(Safety.reportAddress ?? ""), and is looked at within 24 hours. Blocking hides their chat and avatar on this phone.")
                }
                if noMail {
                    Section {
                        Text("No email app is set up. Send the report to \(Safety.reportAddress ?? "").")
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Report")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Send", action: send) }
            }
        }
    }

    private func send() {
        if alsoBlock { session.block(target.name) }
        guard let url = Safety.reportURL(name: target.name, reason: reason, said: target.said,
                                         reporter: session.loggedInUser?.username, host: session.connectedHost) else { return }
        openURL(url) { opened in
            if opened { dismiss() } else { noMail = true }
        }
    }
}

/// The people blocked on this phone, each with a way to unblock.
struct BlockedPeopleSection: View {
    @EnvironmentObject private var session: WorldSession

    var body: some View {
        if !session.blockedNames.isEmpty {
            Section("Blocked") {
                ForEach(session.blockedNames.sorted(), id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Button("Unblock") { session.unblock(name) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }
}
