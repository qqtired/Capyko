import CryptoKit
import Foundation
import Security

/// A release is a specific, publisher-approved universal app archive. Git branches,
/// tags, transport checksums and files in the download never supply a trust key.
struct BinaryRelease: Codable {
    static let feed = URL(string: "https://raw.githubusercontent.com/qqtired/Capyko/main/updates/mac-beta.json")!
    static let identifier = "solutions.tired.Capyko"
    private static let verifier = Data(base64Encoded: "92LUiCJBm3P4C4r3YnnIcthiu18YUWde0hIxP+Ks9Dc=")!

    let build: Int
    let sha256: String
    let signature: Data

    var archive: URL {
        URL(string: "https://github.com/qqtired/Capyko/releases/download/v1.0.0-beta.\(build)/Capyko.zip")!
    }

    var message: Data {
        Data("\(Self.identifier).mac-zip.v1\n\(build)\n\(sha256)\n".utf8)
    }

    func authenticate() throws {
        try authenticate(using: Self.verifier)
    }

    func authenticate(using verifier: Data) throws {
        guard build > 0, sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              try Curve25519.Signing.PublicKey(rawRepresentation: verifier).isValidSignature(signature, for: message)
        else { throw UpdateFailure.integrity }
    }

    func verifyArchive(_ data: Data) throws {
        guard Self.digest(data) == sha256 else { throw UpdateFailure.integrity }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum UpdateFailure: Error, Equatable {
    case network, integrity, installation
}

/// All work except the final local swap is performed off the main thread.
enum BinaryUpdate {
    static func download(_ url: URL, limit: Int) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https",
              let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              bytes > 0, bytes <= limit else { throw UpdateFailure.network }
        return try Data(contentsOf: file)
    }

    static func check(after current: Int) async throws -> BinaryRelease? {
        let data = try await download(BinaryRelease.feed, limit: 4096)
        guard let release = try? JSONDecoder().decode(BinaryRelease.self, from: data) else {
            throw UpdateFailure.integrity
        }
        try release.authenticate()
        guard release.build >= current else { throw UpdateFailure.integrity }
        return release.build == current ? nil : release
    }

    // Pin the exact code directory while an update waits for the user to quit.
    // Verifying an arbitrary new ad-hoc signature alone would not bind it to the verified archive.
    static func seal(_ app: URL) throws -> Data {
        var code: SecStaticCode?
        var attributes: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, [], &attributes) == errSecSuccess,
              let info = attributes as? [String: Any],
              let digest = info[kSecCodeInfoUnique as String] as? Data else { throw UpdateFailure.integrity }
        return digest
    }

    static func validate(_ app: URL, build: Int) throws {
        let manager = FileManager.default
        let executable = app.appendingPathComponent("Contents/MacOS/Capyko")
        guard !((try? app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? true),
              manager.isExecutableFile(atPath: executable.path),
              let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == BinaryRelease.identifier,
              info["CFBundleExecutable"] as? String == "Capyko",
              info["CFBundleVersion"] as? String == String(build) else { throw UpdateFailure.integrity }
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else {
            throw UpdateFailure.integrity
        }
    }

    static func prepare(_ release: BinaryRelease, for installed: URL) async throws -> PreparedUpdate {
        try release.authenticate()
        let data = try await download(release.archive, limit: 64 * 1024 * 1024)
        return try stage(data, release: release, for: installed)
    }

    static func stage(_ data: Data, release: BinaryRelease, for installed: URL) throws -> PreparedUpdate {
        try release.authenticate()
        try release.verifyArchive(data)
        try Task.checkCancellation()
        let manager = FileManager.default
        let work = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: work) }
        let archive = work.appendingPathComponent("Capyko.zip")
        try data.write(to: archive)
        // ditto is included with macOS. No developer tools or shell interpreter.
        let extractor = Process()
        extractor.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        extractor.arguments = ["-x", "-k", archive.path, work.path]
        extractor.standardInput = FileHandle.nullDevice
        extractor.standardError = FileHandle.nullDevice
        try extractor.run()
        extractor.waitUntilExit()
        guard extractor.terminationStatus == 0 else { throw UpdateFailure.integrity }
        try Task.checkCancellation()
        let app = work.appendingPathComponent("Capyko.app")
        try validate(app, build: release.build)
        do {
            return try PreparedUpdate(source: app, installed: installed, build: release.build)
        } catch let error as UpdateFailure {
            throw error
        } catch {
            throw UpdateFailure.installation
        }
    }
}

/// Keep the candidate on the destination volume until a normal quit. No
/// privileged helper, scheduled job, interpreter or launch agent is installed.
final class PreparedUpdate {
    let build: Int
    let installed: URL
    private let staging: URL
    private let candidate: URL
    private let previousSeal: Data
    private let newSeal: Data

    init(source: URL, installed: URL, build: Int) throws {
        previousSeal = try BinaryUpdate.seal(installed)
        newSeal = try BinaryUpdate.seal(source)
        self.installed = installed
        self.build = build
        let manager = FileManager.default
        staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: installed, create: true)
        candidate = staging.appendingPathComponent("Capyko.app")
        do {
            try manager.copyItem(at: source, to: candidate)
            try BinaryUpdate.validate(candidate, build: build)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: staging) }

    func install(replacing oldBuild: Int) throws {
        guard oldBuild < build, try BinaryUpdate.seal(installed) == previousSeal,
              try BinaryUpdate.seal(candidate) == newSeal else { throw UpdateFailure.integrity }
        try BinaryUpdate.validate(installed, build: oldBuild)
        try BinaryUpdate.validate(candidate, build: build)
        let backup = ".Capyko-build-\(oldBuild)-\(UUID().uuidString).backup"
        _ = try FileManager.default.replaceItemAt(installed, withItemAt: candidate,
                                                   backupItemName: backup,
                                                   options: [.usingNewMetadataOnly, .withoutDeletingBackupItem])
    }
}
