import Foundation

/// Petit client REST Discord (suffisant pour lire les salons dump sans gateway).
/// Équivalent de DiscordRest.cs côté PC : un bot peut lire par REST même sans être « hôte ».
struct DiscordRest {
    let token: String
    private let base = "https://discord.com/api/v10"
    private let session: URLSession

    init(token: String) {
        self.token = token
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    enum RestError: Error { case http(Int), noData, unauthorized }

    /// GET sur un chemin de l'API ; renvoie le JSON décodé (Any) ou lève.
    func get(_ path: String) async throws -> Any {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = "GET"
        req.setValue("Bot \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("DiscordBot (https://github.com/Pandoch/livechat-ios, 1.0)", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw RestError.noData }

        if http.statusCode == 429 {
            // Respecte le rate-limit puis réessaie une fois.
            let retry = (http.value(forHTTPHeaderField: "Retry-After")).flatMap { Double($0) } ?? 1.0
            try await Task.sleep(nanoseconds: UInt64((retry + 0.1) * 1_000_000_000))
            return try await get(path)
        }
        if http.statusCode == 401 || http.statusCode == 403 { throw RestError.unauthorized }
        guard (200...299).contains(http.statusCode) else { throw RestError.http(http.statusCode) }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// Vérifie que le token est valide et renvoie l'identité du bot (GET /users/@me).
    func me() async throws -> [String: Any] {
        guard let obj = try await get("/users/@me") as? [String: Any] else { throw RestError.noData }
        return obj
    }

    /// Télécharge le contenu brut d'une URL (pièce jointe du salon dump).
    func download(_ url: String) async throws -> Data {
        guard let u = URL(string: url) else { throw RestError.noData }
        let (data, resp) = try await session.data(from: u)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RestError.http(http.statusCode)
        }
        return data
    }
}
