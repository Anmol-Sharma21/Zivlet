import Foundation

/// The passwords one job needs: the one that opens the input, the new user password (Lock, Change) and
/// the owner password (restrictions); a merge adds one for each other input that is locked. Each is optional; the batch that holds them wipes them all when it ends.
public struct JobSecrets: Sendable, Equatable {
    public let input: JobSecret?
    public let newUser: JobSecret?
    public let owner: JobSecret?
    /// A merge's other inputs, keyed by their index in `PDFToolSpec.merge(others:)`.
    public let others: [Int: JobSecret]

    public init(
        input: JobSecret? = nil, newUser: JobSecret? = nil, owner: JobSecret? = nil, others: [Int: JobSecret] = [:]
    ) {
        self.input = input
        self.newUser = newUser
        self.owner = owner
        self.others = others
    }

    /// Every secret held, without duplicates (the same object may fill two roles).
    public var all: [JobSecret] {
        let inOrder = others.sorted { $0.key < $1.key }.map(\.value)
        return ([input, newUser, owner].compactMap { $0 } + inOrder).reduce(into: []) { found, secret in
            if !found.contains(where: { $0 === secret }) { found.append(secret) }
        }
    }

    /// Zeroes every secret held.
    public func wipeAll() {
        all.forEach { $0.wipe() }
    }
}
