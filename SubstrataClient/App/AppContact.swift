/// Who runs this build of the app. Set these before you give it to other people.
enum AppContact {
    /// Where reports about people are emailed. While it is nil the app offers Block but not
    /// Report. The App Store asks apps with chat to have both, and to act on a report within
    /// 24 hours, so use an address someone reads every day.
    static let reportAddress: String? = nil
}
