import Foundation
import CryptoKit

/// Contenu d'un lien /link une fois déchiffré (équivalent de LinkData en C#).
struct LinkData {
    let userId: String
    let guildIds: [String]
    let botToken: String
    let nonce: String
    let expiresAt: Int64
    let version: Int
}

enum LinkError: LocalizedError {
    case format, decode, truncated, badSignature, expired, missingUser, missingToken, noGuild, badJson, legacyUnsupported

    var errorDescription: String? {
        switch self {
        case .format:            return "Format de lien invalide."
        case .decode:            return "Décodage du lien impossible."
        case .truncated:         return "Lien tronqué."
        case .badSignature:      return "Signature invalide (lien modifié, falsifié ou d'une autre version)."
        case .expired:           return "Lien expiré (valable 10 minutes). Relance /link dans Discord."
        case .missingUser:       return "User ID manquant ou invalide dans le lien."
        case .missingToken:      return "Token bot manquant ou invalide dans le lien."
        case .noGuild:           return "Aucun serveur dans le lien."
        case .badJson:           return "Contenu du lien illisible."
        case .legacyUnsupported: return "Ce lien vient d'une trop vieille version. Relance /link après mise à jour de l'hôte."
        }
    }
}

/// Base64 « URL-safe » sans padding, exactement comme B64Url en C# / Python.
enum B64Url {
    static func decode(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        switch t.count % 4 {
        case 2: t += "=="
        case 3: t += "="
        default: break
        }
        return Data(base64Encoded: t)
    }

    static func encode(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }
}

/// Déchiffrement d'un lien /link (v2, AES-256-GCM). Port 1:1 de LinkPayload.cs.
///
/// La clé AES est dérivée (HKDF-SHA256) du même matériau réparti que dans les binaires PC,
/// pour que l'app iOS accepte exactement les mêmes liens que le Launcher Windows.
enum LinkPayload {
    private static let v2Prefix = "L2"
    private static let aad = Data("LCv2".utf8)

    private static func deriveKey() -> SymmetricKey {
        let p1: [UInt8] = [0x2B, 0xE1, 0x77, 0x0C, 0x9A, 0x45, 0xD3, 0x18, 0x6E, 0xB2, 0x01, 0xF7, 0x3C, 0x88, 0x54, 0xA9]
        let p2: [UInt8] = [0x71, 0x0D, 0xC6, 0x3F, 0xE8, 0x92, 0x24, 0x5B, 0xAF, 0x13, 0x7D, 0xC0, 0x46, 0xF9, 0x8E, 0x22]
        var ikm = [UInt8](repeating: 0, count: 32)
        for i in 0..<16 {
            ikm[i] = p1[i] ^ p2[15 - i]
            ikm[16 + i] = p2[i] &+ p1[i]          // (byte)(p2[i] + p1[i]) → addition qui déborde
        }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(ikm)),
            salt: Data("livechat-link-v2".utf8),
            info: Data("aes-256-gcm".utf8),
            outputByteCount: 32)
    }

    /// Extrait la partie utile d'une entrée : URL open.html#..., livechat://link/..., ou payload brut collé.
    static func extract(from raw: String) -> String? {
        var a = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        a = a.removingPercentEncoding ?? a
        if let hash = a.firstIndex(of: "#") {           // open.html#PAYLOAD
            a = String(a[a.index(after: hash)...])
        }
        for prefix in ["livechat://link/", "livechat:link/", "livechat://"] {
            if a.lowercased().hasPrefix(prefix) {
                a = String(a.dropFirst(prefix.count))
                break
            }
        }
        a = a.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return (a.contains(".") && a.count > 40) ? a : nil
    }

    /// Vérifie et décode un lien. Lève LinkError avec un message lisible (comme la version PC).
    static func parse(_ payloadRaw: String) throws -> LinkData {
        let payload = payloadRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dot = payload.firstIndex(of: "."),
              dot != payload.startIndex,
              dot != payload.index(before: payload.endIndex) else {
            throw LinkError.format
        }
        let left = String(payload[..<dot])
        let right = String(payload[payload.index(after: dot)...])
        guard left.hasPrefix(v2Prefix) else { throw LinkError.legacyUnsupported }  // v1 non supporté sur iOS

        let data = try parseV2(String(left.dropFirst(v2Prefix.count)), right)

        let now = Int64(Date().timeIntervalSince1970)
        if data.expiresAt > 0 && now > data.expiresAt { throw LinkError.expired }
        if data.userId.isEmpty || !data.userId.allSatisfy({ $0.isNumber }) { throw LinkError.missingUser }
        if !SecretStore.looksLikeToken(data.botToken) { throw LinkError.missingToken }
        if data.guildIds.isEmpty { throw LinkError.noGuild }
        return data
    }

    private static func parseV2(_ bodyB64: String, _ tagB64: String) throws -> LinkData {
        guard let body = B64Url.decode(bodyB64), let tag = B64Url.decode(tagB64) else { throw LinkError.decode }
        guard body.count >= 13, tag.count == 16 else { throw LinkError.truncated }

        let nonce = Data(body.prefix(12))
        let cipher = Data(body.dropFirst(12))

        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: try AES.GCM.Nonce(data: nonce), ciphertext: cipher, tag: tag)
            plain = try AES.GCM.open(box, using: deriveKey(), authenticating: aad)
        } catch {
            throw LinkError.badSignature
        }

        guard let obj = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any] else {
            throw LinkError.badJson
        }
        let u = (obj["u"] as? String) ?? ""
        let g = ((obj["g"] as? [Any])?.compactMap { $0 as? String }.filter(isSnowflake)) ?? []
        let t = SecretStore.normalizeToken((obj["t"] as? String) ?? "")
        let n = (obj["n"] as? String) ?? ""
        let exp = (obj["exp"] as? NSNumber)?.int64Value ?? 0
        return LinkData(userId: u, guildIds: g, botToken: t, nonce: n, expiresAt: exp, version: 2)
    }

    static func isSnowflake(_ s: String) -> Bool {
        s.count >= 15 && s.count <= 21 && s.allSatisfy { $0.isNumber }
    }
}
