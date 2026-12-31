import CryptoKit
import Foundation
import LocalAuthentication
import Security
import os

enum VaultError: LocalizedError {
    case authentication, key, read, write, locked, invalidName

    var errorDescription: String? {
        switch self {
        case .authentication:
            tr("macOS не удалось подтвердить вашу личность. Повторите попытку.",
               "macOS couldn’t verify your identity. Please try again.")
        case .key:
            tr("Ключ защищённых досок недоступен. Проверьте доступ к Связке ключей.",
               "The protected boards key is unavailable. Check your Keychain access.")
        case .read:
            tr("Не удалось расшифровать защищённые доски. Данные не изменены.",
               "Couldn’t open the encrypted boards. Your data hasn’t been changed.")
        case .write:
            tr("Не удалось сохранить защищённые доски. Проверьте место на диске и права доступа.",
               "Couldn’t save protected boards. Check disk space and permissions.")
        case .locked:
            tr("Сначала разблокируйте защищённые доски.", "Unlock protected boards first.")
        case .invalidName:
            tr("Введите название доски.", "Enter a board name.")
        }
    }
}

enum VaultAuth {
    static func authenticate(removingProtection: Bool) async throws -> LAContext {
        let context = LAContext()
        let policy = LAPolicy.deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: nil) else { throw VaultError.authentication }
        let reason = removingProtection
            ? tr("Снимите защиту с доски", "Remove protection from this board")
            : tr("Откройте защищённые доски", "Unlock protected boards")
        do {
            let accepted = try await withTaskCancellationHandler {
                try await context.evaluatePolicy(policy, localizedReason: reason)
            } onCancel: {
                context.invalidate()
            }
            guard accepted else { throw VaultError.authentication }
            // Only reuse this exact approval. An optional device operation
            // must never bring up a second authentication dialog.
            context.interactionNotAllowed = true
            return context
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            throw CancellationError()
        } catch {
            throw VaultError.authentication
        }
    }

    /// The ad hoc build has no provisioned access group. Use the local macOS
    /// keychain's default app ACL (Apple TN3137), with a separate LA check above.
    /// Run blocking Security calls off the main actor, including any ACL prompt.
    static func loadKey(account: UUID, create: Bool) async throws -> SymmetricKey {
        try Task.checkCancellation()
        var item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: (Bundle.main.bundleIdentifier ?? "solutions.tired.Capyko") + ".Vault",
            kSecAttrAccount: account.uuidString
        ]
        let generated = create ? SymmetricKey(size: .bits256) : nil
        if let generated {
            var newItem = item
            newItem[kSecValueData] = generated.withUnsafeBytes { Data($0) }
            newItem[kSecAttrLabel] = "Capyko"
            guard SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess else { throw VaultError.key }
        }

        // Verify even a newly added key can be read before accepting the first transfer.
        item[kSecReturnData] = true
        item[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else {
            Logger(subsystem: "solutions.tired.Capyko", category: "BoardAccess")
                .debug("keychain-read-failed \(status, privacy: .public)")
            throw VaultError.key
        }
        let key = SymmetricKey(data: data)
        if let generated, generated != key { throw VaultError.key }
        return key
    }
}

/// A hardware-bound alternative to re-reading a legacy login Keychain item
/// after every ad hoc build. The device blob is opaque and requires user
/// presence. The original login Keychain item remains the recovery path.
struct VaultDeviceEnvelope: Codable {
    private let device: Data
    private let encapsulated: Data
    private let sealed: Data
    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    private static func info(_ account: UUID) -> Data {
        Data("Capyko.Vault.Device.1.\(account.uuidString)".utf8)
    }

    init(account: UUID, key: SymmetricKey, context: LAContext) throws {
        guard SecureEnclave.isAvailable, context.interactionNotAllowed,
              let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .userPresence], nil) else {
            throw VaultError.key
        }
        let receiver = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: control,
                                                                     authenticationContext: context)
        var sender = try HPKE.Sender(recipientKey: receiver.publicKey, ciphersuite: Self.suite,
                                     info: Self.info(account))
        device = receiver.dataRepresentation
        encapsulated = sender.encapsulatedKey
        sealed = try key.withUnsafeBytes { try sender.seal(Data($0)) }
    }

    func open(account: UUID, context: LAContext) throws -> SymmetricKey {
        guard context.interactionNotAllowed else { throw VaultError.authentication }
        let receiver = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: device,
                                                                     authenticationContext: context)
        var recipient = try HPKE.Recipient(privateKey: receiver, ciphersuite: Self.suite,
                                           info: Self.info(account), encapsulatedKey: encapsulated)
        let bytes = try recipient.open(sealed)
        guard bytes.count == 32 else { throw VaultError.key }
        return SymmetricKey(data: bytes)
    }

    static func restore(at url: URL, account: UUID, context: LAContext) async -> SymmetricKey? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count < 8192,
              let box = try? PropertyListDecoder().decode(Self.self, from: data) else { return nil }
        return try? box.open(account: account, context: context)
    }

    static func save(at url: URL, account: UUID, key: SymmetricKey, context: LAContext) async {
        // Verify a round trip with the very same owner approval before saving.
        // A missing feature or a rejected context leaves the existing vault alone.
        guard let box = try? Self(account: account, key: key, context: context),
              (try? box.open(account: account, context: context)) == key,
              let data = try? PropertyListEncoder().encode(box), !Task.isCancelled else { return }
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            Logger(subsystem: "solutions.tired.Capyko", category: "BoardAccess").debug("device-envelope-ready")
        } catch { return }
    }
}

/// A non-persistent, device-local envelope for the current login session.
/// VaultStore gates its use on approval or the same tab's five-minute grant.
struct VaultSessionEnvelope {
    let account: UUID
    private let privateKey: SecKey
    private let wrapped: Data
    private static let algorithm = SecKeyAlgorithm.eciesEncryptionCofactorX963SHA256AESGCM

    init?(account: UUID, key: SymmetricKey) {
        guard SecureEnclave.isAvailable,
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                          [.privateKeyUsage], nil) else { return nil }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecAttrTokenID: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: false, kSecAttrAccessControl: access] as [CFString: Any]
        ]
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let wrapped = key.withUnsafeBytes({ bytes in
                  SecKeyCreateEncryptedData(publicKey, Self.algorithm, Data(bytes) as CFData, nil)
              }) else { return nil }
        self.privateKey = privateKey
        self.wrapped = wrapped as Data
        self.account = account
    }

    func unwrap(for account: UUID) -> SymmetricKey? {
        guard account == self.account,
              let raw = SecKeyCreateDecryptedData(privateKey, Self.algorithm, wrapped as CFData, nil),
              CFDataGetLength(raw) == 32 else { return nil }
        return SymmetricKey(data: raw as Data)
    }
}
