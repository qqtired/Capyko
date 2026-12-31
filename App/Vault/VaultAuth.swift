import CryptoKit
import Foundation
import LocalAuthentication
import Security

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
    static func authenticate() async throws {
        let context = LAContext()
        defer { context.invalidate() }
        let policy = LAPolicy.deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: nil) else { throw VaultError.authentication }
        let reason = tr("Откройте защищённые доски", "Unlock protected boards")
        do {
            let accepted = try await withTaskCancellationHandler {
                try await context.evaluatePolicy(policy, localizedReason: reason)
            } onCancel: {
                context.invalidate()
            }
            guard accepted else { throw VaultError.authentication }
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
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else { throw VaultError.key }
        let key = SymmetricKey(data: data)
        if let generated, generated != key { throw VaultError.key }
        return key
    }
}
