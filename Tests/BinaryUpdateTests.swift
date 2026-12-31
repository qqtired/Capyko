import CryptoKit
import XCTest
@testable import Capyko

final class BinaryUpdateTests: XCTestCase {
    private let fixture = Data("a Mac app archive".utf8)

    func testAuthenticatesBothReleaseAndArchive() throws {
        let signer = Curve25519.Signing.PrivateKey()
        let digest = BinaryRelease.digest(fixture)
        let draft = BinaryRelease(build: 15, sha256: digest, signature: Data())
        let signature = try signer.signature(for: draft.message)
        let release = BinaryRelease(build: 15, sha256: digest, signature: signature)
        let decoded = try JSONDecoder().decode(BinaryRelease.self, from: JSONEncoder().encode(release))
        let verifier = signer.publicKey.rawRepresentation
        XCTAssertNoThrow(try decoded.authenticate(using: verifier))
        XCTAssertNoThrow(try decoded.verifyArchive(fixture))
        XCTAssertThrowsError(try decoded.verifyArchive(Data()))
        XCTAssertThrowsError(try decoded.authenticate())
        let changed = BinaryRelease(build: 16, sha256: digest, signature: signature)
        XCTAssertThrowsError(try changed.authenticate(using: verifier))
        let modified = BinaryRelease(build: 15, sha256: BinaryRelease.digest(Data()), signature: signature)
        XCTAssertThrowsError(try modified.authenticate(using: verifier))
        XCTAssertEqual(decoded.archive.absoluteString, "https://github.com/qqtired/Capyko/releases/download/v1.0.0-beta.15/Capyko.zip")
    }

    func testRejectsUntrustedArchiveBeforeExtraction() throws {
        let fake = BinaryRelease(build: 99, sha256: BinaryRelease.digest(fixture), signature: Data())
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try BinaryUpdate.stage(fixture, release: fake, for: path)) {
            XCTAssertEqual($0 as? UpdateFailure, .integrity)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }

    @MainActor
    func testChecksOffByDefaultAndInactiveInTestHost() {
        let settings = UserDefaults(suiteName: UUID().uuidString)!
        let updates = AppUpdates(defaults: settings)
        XCTAssertFalse(updates.automatic)
        updates.start()
        updates.setAutomatic(true)
        updates.check()
        XCTAssertFalse(updates.available)
        XCTAssertFalse(updates.automatic)
        XCTAssertEqual(updates.phase, .idle)
    }
}
