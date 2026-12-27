/// A gesture an avatar is performing (upstream `AvatarPerformGesture`): a named animation,
/// played from `startGlobalTime` so everyone sees the same part of it.
public struct AvatarGesture: Hashable, Sendable {
    /// Upstream `SingleGestureSettings::FLAG_ANIMATE_HEAD`: the animation moves the head too.
    public static let animateHead: UInt32 = 1
    /// Upstream `SingleGestureSettings::FLAG_LOOP`: plays until stopped.
    public static let loop: UInt32 = 2

    public var name: String
    /// The `.subanim` resource holding the animation.
    public var url: String
    public var flags: UInt32
    /// Server time (seconds) when the gesture started.
    public var startGlobalTime: Double

    public init(name: String, url: String = "", flags: UInt32 = 0, startGlobalTime: Double = 0) {
        self.name = name
        // Older clients send no URL; upstream then uses the name with ".subanim" appended.
        self.url = url.isEmpty ? name + ".subanim" : url
        self.flags = flags
        self.startGlobalTime = startGlobalTime
    }

    public var loops: Bool { flags & Self.loop != 0 }

    /// Upstream `GestureSettings::defaultGestureSettings`: the gestures every user has, with
    /// their animation lengths in seconds.
    public static let defaults: [(gesture: AvatarGesture, length: Double)] = [
        standard("Clapping", head: false, loops: true, length: 1.0),
        standard("Dancing", head: true, loops: true, length: 1.0),
        standard("Dancing 2", head: true, loops: true, length: 1.0),
        standard("Excited", head: true, loops: true, length: 6.5666666),
        standard("Looking", head: true, loops: false, length: 8.016666),
        standard("Quick Informal Bow", head: true, loops: false, length: 2.75),
        standard("Rejected", head: true, loops: false, length: 4.8166666),
        standard("Sit", head: false, loops: true, length: 1.0),
        standard("Sitting On Ground", head: false, loops: true, length: 1.0),
        standard("Sleeping Idle", head: true, loops: true, length: 1.0),
        standard("Standing React Death Forward", head: true, loops: false, length: 3.6833334),
        standard("Waving 1", head: false, loops: true, length: 1.0),
        standard("Waving 2", head: false, loops: false, length: 3.1833334),
        standard("Yawn", head: true, loops: false, length: 8.35),
    ]

    private static func standard(_ name: String, head: Bool, loops: Bool, length: Double) -> (gesture: AvatarGesture, length: Double) {
        (AvatarGesture(name: name, flags: (head ? animateHead : 0) | (loops ? loop : 0)), length)
    }

    /// Upstream ClientThread.cpp: the URL, flags and start time were added later, so each may be missing.
    static func read(from r: inout BinaryReader) throws -> AvatarGesture {
        let name = try r.readString(maxLength: 10_000)
        let url = try r.isAtEnd ? "" : r.readString(maxLength: 10_000)
        let flags: UInt32 = try r.isAtEnd ? 0 : r.readUInt32()
        let start: Double = try r.isAtEnd ? 0 : r.readDouble()
        return AvatarGesture(name: name, url: url, flags: flags, startGlobalTime: start)
    }

    func write(to w: inout BinaryWriter) {
        w.writeString(name)
        w.writeString(url)
        w.writeUInt32(flags)
        w.writeDouble(startGlobalTime)
    }
}
