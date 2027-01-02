@preconcurrency import XPC

extension PeerRequirementSpec {
    /// The XPC requirement for this spec (`isFromSameTeam` refuses ad-hoc code, a lightweight code
    /// requirement on the signing identifier accepts it and refuses another identifier).
    public var xpcRequirement: XPCPeerRequirement {
        switch self {
        case .sameTeam(let identifier): return .isFromSameTeam(andMatchesSigningIdentifier: identifier)
        case .signingIdentifier(let identifier):
            var requirements = XPCDictionary()
            requirements["signing-identifier"] = identifier
            return XPCPeerRequirement(lightweightCodeRequirements: requirements)
        case .caller(let team, let identifiers):
            var requirements = XPCDictionary()
            requirements["signing-identifier"] = Self.oneOf(identifiers.map { xpc_string_create($0) })
            if let team {
                requirements["team-identifier"] = team
                requirements["validation-category"] = Self.oneOf(Self.teamCategories.map { xpc_int64_create($0) })
            }
            return XPCPeerRequirement(lightweightCodeRequirements: requirements)
        }
    }

    /// TestFlight, development, App Store and Developer ID: the certificates `isFromSameTeam` takes, which has room for
    /// one identifier only. Without them a Team ID would be a claim that nobody vouched for.
    private static let teamCategories: [Int64] = [2, 3, 4, 6]

    private static func oneOf(_ values: [xpc_object_t]) -> XPCDictionary {
        let list = xpc_array_create_empty()
        for value in values { xpc_array_append_value(list, value) }
        var choice = XPCDictionary()
        choice["$in"] = XPCArray(list)
        return choice
    }
}
