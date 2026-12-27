import Foundation
import SubstrataProtocol

/// What using an object does (desktop's E key, or a tap), after upstream
/// `GUIClient::useActionTriggered`: a vehicle is got on, an object with a link opens it, and one whose script
/// listens for `onUserUsedObject` has the server run it.
public enum ObjectUse: Equatable, Sendable {
    /// A web page to open.
    case openLink(URL)
    /// A `sub://` link to another place in Substrata.
    case visit(String)
    /// A link of a kind that isn't safe to open, such as a file on disk.
    case unsafeLink(String)
    /// A vehicle to get on.
    case ride
    /// Tell the server, so the object's script runs.
    case runScript
    case nothing

    public init(_ ob: WorldObject) {
        // Upstream tries vehicles before links.
        if VehicleScript(script: ob.script) != nil {
            self = .ride
            return
        }
        let link = ob.targetURL.trimmingCharacters(in: .whitespaces)
        // Portals are walked through, not used.
        if !link.isEmpty, ob.type != .portal {
            if let range = link.range(of: "://") {
                let scheme = link[..<range.lowerBound].lowercased()
                if scheme == "http" || scheme == "https", let url = URL(string: link) {
                    self = .openLink(url)
                } else if scheme == "sub" {
                    self = .visit(link)
                } else {
                    self = .unsafeLink(link)
                }
            } else if let url = URL(string: "http://" + link) {
                self = .openLink(url)
            } else {
                self = .unsafeLink(link)
            }
            return
        }
        self = Self.listens(ob, for: "onUserUsedObject") ? .runScript : .nothing
    }

    /// Whether the object's script has a handler for `event` (upstream knows from running the
    /// Lua script; its handlers are functions of that name).
    public static func listens(_ ob: WorldObject, for event: String) -> Bool {
        ob.script.contains(event)
    }
}
