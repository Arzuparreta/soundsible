import Foundation

/// One account on one pairing. A pairing generation changes whenever the app
/// pairs, signs in, rotates its token or unpairs, so work started in one scope
/// can tell that it no longer applies.
struct AccountScope: Hashable, Sendable, CustomStringConvertible {
    let generation: UUID
    let accountID: String

    var description: String { "\(generation.uuidString):\(accountID)" }
}
