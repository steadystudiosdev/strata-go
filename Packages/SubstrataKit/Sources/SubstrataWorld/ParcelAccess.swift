import SubstrataProtocol

/// What a user may do on a parcel.
public enum ParcelAccess: Sendable, Hashable {
    /// May visit only.
    case visitor
    /// May build: an admin or writer of the parcel, or anyone on an all-writeable parcel.
    case build
    case owner
}

extension Parcel {
    /// Same rules as upstream `Parcel::userHasWritePerms` (shared/Parcel.cpp), with owners
    /// told apart from everyone else who may build.
    public func access(for user: UserID) -> ParcelAccess {
        guard user.isValid else { return .visitor }
        if ownerID == user { return .owner }
        if adminIDs.contains(user) || writerIDs.contains(user) || allWriteable { return .build }
        return .visitor
    }
}
