import Foundation
import Security

/// Un Livechat lié : le token du bot + l'identité de l'utilisateur et ses serveurs.
struct Account: Codable, Identifiable, Equatable {
    var userId: String
    var botToken: String
    var guildIds: [String]
    var label: String          // nom affiché (ex. premier serveur, ou "Mon Livechat")

    var id: String { userId + "|" + botToken.suffix(12) }
}

/// Validation/normalisation du token + stockage CHIFFRÉ dans le Keychain iOS.
///
/// Le Keychain remplace le DPAPI de Windows : le token n'est jamais écrit en clair sur le disque,
/// il est lié à l'appareil et protégé par le code / Face ID du téléphone.
enum SecretStore {

    // ───────── token (port 1:1 de SecretStore.cs) ─────────

    /// Nettoie un token collé (guillemets, préfixe "Bot ", espaces).
    static func normalizeToken(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("bot ") {
            t = String(t.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    /// Un token valide : >= 50 caractères et exactement 2 points.
    static func looksLikeToken(_ token: String) -> Bool {
        let t = normalizeToken(token)
        return t.count >= 50 && t.filter { $0 == "." }.count == 2
    }

    // ───────── comptes (Keychain) ─────────

    private static let service = "com.couscouscorp.livechat"
    private static let key = "accounts.v1"

    static func load() -> [Account] {
        guard let data = read() else { return [] }
        return (try? JSONDecoder().decode([Account].self, from: data)) ?? []
    }

    static func save(_ accounts: [Account]) {
        guard let data = try? JSONEncoder().encode(accounts) else { return }
        write(data)
    }

    /// Ajoute (ou remplace) un compte à partir d'un lien déchiffré.
    @discardableResult
    static func upsert(from link: LinkData, label: String) -> Account {
        var accounts = load()
        let account = Account(userId: link.userId, botToken: link.botToken,
                              guildIds: link.guildIds, label: label)
        accounts.removeAll { $0.userId == account.userId && $0.botToken == account.botToken }
        accounts.append(account)
        save(accounts)
        return account
    }

    static func remove(_ account: Account) {
        var accounts = load()
        accounts.removeAll { $0 == account }
        save(accounts)
    }

    // ───────── accès bas niveau Keychain ─────────

    private static func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    private static func read() -> Data? {
        var q = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    private static func write(_ data: Data) {
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(baseQuery() as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery()
            add.merge(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
