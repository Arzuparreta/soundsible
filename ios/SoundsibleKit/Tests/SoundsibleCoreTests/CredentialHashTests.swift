import Foundation
import XCTest
@testable import SoundsibleCore

final class CredentialHashTests: XCTestCase {
    func testSHA256MatchesNISTKnownVectorsAndAccountOwnersAreStable() {
        XCTAssertEqual(
            CredentialHash.sha256Hex(""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            CredentialHash.sha256Hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            CredentialHash.sha256Hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )

        let station = ServerConnection(baseURL: URL(string: "https://station.example:5005")!, token: "secret-tok")
        let ownerA = CredentialHash.owner(for: station)
        let ownerB = CredentialHash.owner(for: ServerConnection(baseURL: URL(string: "https://station.example:5005")!, token: "other-tok"))
        XCTAssertEqual(ownerA.count, 64)
        XCTAssertNotEqual(ownerA, ownerB)

        let acct1 = CredentialHash.accountOwner(baseURL: station.baseURL, accountID: "usr_1")
        let acct2 = CredentialHash.accountOwner(baseURL: station.baseURL, accountID: "usr_2")
        XCTAssertEqual(acct1.count, 64)
        XCTAssertNotEqual(acct1, acct2)
    }
}
