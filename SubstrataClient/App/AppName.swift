import Foundation

/// What the app calls itself. The app is Strata Go; Substrata is the world and the server it
/// connects to (substrata.info), so text about the world, the server or an account there keeps
/// saying Substrata. The home screen name is INFOPLIST_KEY_CFBundleDisplayName in project.yml.
enum AppName {
    static let display = "Strata Go"
    static let tagline = "The open-source client for the Substrata metaverse"
}
