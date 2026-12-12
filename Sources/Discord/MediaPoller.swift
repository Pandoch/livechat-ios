import Foundation

/// Média prêt à afficher, transmis à l'overlay (équivalent de MediaEvent côté PC).
struct MediaEvent: Identifiable {
    let id: String                 // id du message Discord
    let sender: String
    let avatarUrl: String
    let text: String
    let mimeType: String
    let fullscreen: Bool
    let noPseudo: Bool
    let duration: Double
    let cutShort: Bool
    let mainUrl: String
    let mainFileName: String
    let backgroundUrl: String?
    let backgroundFileName: String?

    var kind: MediaKind { LivechatMessage.detectKind(mimeType: mimeType, fileName: mainFileName) }
}

/// Un salon #livechat-dump trouvé sur un serveur.
struct DumpChannel: Equatable { let id: String; let guildId: String }

/// Lit en continu les salons #livechat-dump d'un compte (polling REST) et émet les médias
/// destinés à l'utilisateur. Reproduit les règles de MediaRouter.cs :
///   - préfixe [LIVECHAT] + au moins une pièce jointe ;
///   - jamais un message de plus de 5 minutes ;
///   - cible = everyone ou mon User ID ;
///   - jamais deux fois le même message.
final class MediaPoller {
    private let rest: DiscordRest
    private let account: Account
    private let onMedia: (MediaEvent) -> Void
    private let pollInterval: TimeInterval = 3.0
    private static let maxAge: TimeInterval = 5 * 60

    private var task: Task<Void, Never>?
    private var channels: [DumpChannel] = []
    private var channelsCachedAt: Date = .distantPast
    private var lastId: [String: UInt64] = [:]        // dernier message vu par salon
    private var routed = Set<UInt64>()                // dédup
    private var routedOrder: [UInt64] = []

    /// État de connexion rapporté à l'UI.
    enum Status: Equatable { case connecting, online(servers: Int), error(String) }
    var onStatus: ((Status) -> Void)?

    /// Compteurs de diagnostic affichés dans l'app (pour comprendre pourquoi rien n'arrive).
    struct Diag {
        var dumpChannels = 0
        var messagesRead = 0
        var livechatsSeen = 0
        var shown = 0
        var notForMe = 0
        var tooOld = 0
        var noAttachment = 0
        var emptyContent = 0
        var lastPoll: Date?
    }
    var onDiag: ((Diag) -> Void)?
    private var diag = Diag()

    init(account: Account, onMedia: @escaping (MediaEvent) -> Void) {
        self.account = account
        self.rest = DiscordRest(token: account.botToken)
        self.onMedia = onMedia
    }

    func start() {
        stop()
        task = Task { [weak self] in await self?.loop() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    // ───────────────────────── boucle ─────────────────────────

    private func loop() async {
        onStatus?(.connecting)
        // Vérifie le token une fois au démarrage.
        do { _ = try await rest.me() }
        catch { onStatus?(.error("Token refusé par Discord. Relie ton Livechat (/link).")); return }

        while !Task.isCancelled {
            do {
                let chans = try await discoverChannels()
                onStatus?(.online(servers: Set(chans.map { $0.guildId }).count))
                diag.dumpChannels = chans.count
                for ch in chans {
                    if Task.isCancelled { return }
                    await poll(ch)
                }
            } catch is CancellationError {
                return
            } catch {
                onStatus?(.error("Connexion Discord interrompue, nouvel essai…"))
            }
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
    }

    // ───────────────────────── découverte des salons ─────────────────────────

    private func discoverChannels() async throws -> [DumpChannel] {
        if Date().timeIntervalSince(channelsCachedAt) < 5 * 60, !channels.isEmpty { return channels }

        var gids = account.guildIds
        if gids.isEmpty {
            if let arr = try await rest.get("/users/@me/guilds") as? [[String: Any]] {
                gids = arr.compactMap { $0["id"] as? String }
            }
        }

        var found: [DumpChannel] = []
        for gid in gids {
            guard let chans = try? await rest.get("/guilds/\(gid)/channels") as? [[String: Any]] else { continue }
            for c in chans {
                let type = (c["type"] as? Int) ?? ((c["type"] as? NSNumber)?.intValue ?? -1)
                guard type == 0 else { continue }                           // salon texte
                let name = (c["name"] as? String) ?? ""
                if name.caseInsensitiveCompare("livechat-dump") == .orderedSame,
                   let id = c["id"] as? String {
                    found.append(DumpChannel(id: id, guildId: gid))
                }
            }
        }
        found.sort { (UInt64($0.id) ?? 0) < (UInt64($1.id) ?? 0) }
        channels = found
        channelsCachedAt = Date()
        return found
    }

    // ───────────────────────── polling d'un salon ─────────────────────────

    private func poll(_ ch: DumpChannel) async {
        // Première visite : on mémorise seulement le message le plus récent, sans rien afficher
        // (on ne rejoue pas l'historique — comme le viewer PC).
        guard let since = lastId[ch.id] else {
            if let newest = try? await latestId(ch.id) { lastId[ch.id] = newest }
            else { lastId[ch.id] = 0 }
            return
        }

        guard let arr = try? await rest.get("/channels/\(ch.id)/messages?limit=50&after=\(since)") as? [[String: Any]] else { return }
        // Discord renvoie du plus récent au plus ancien : on traite dans l'ordre chronologique.
        let messages = arr.compactMap { parseMessage($0, channelId: ch.id) }
            .sorted { $0.id < $1.id }

        diag.messagesRead += messages.count
        diag.emptyContent += messages.filter { $0.content.isEmpty && !$0.attachments.isEmpty }.count
        diag.lastPoll = Date()
        defer { onDiag?(diag) }
        for msg in messages {
            lastId[ch.id] = max(lastId[ch.id] ?? 0, msg.id)
            route(msg)
        }
    }

    private func latestId(_ channelId: String) async throws -> UInt64? {
        guard let arr = try await rest.get("/channels/\(channelId)/messages?limit=1") as? [[String: Any]],
              let first = arr.first, let idStr = first["id"] as? String else { return nil }
        return UInt64(idStr)
    }

    // ───────────────────────── règles de routage (= MediaRouter.cs) ─────────────────────────

    private func route(_ msg: DumpMessageModel) {
        guard let meta = LivechatMessage.parse(msg.content) else { return }
        diag.livechatsSeen += 1
        guard !msg.attachments.isEmpty else { diag.noAttachment += 1; return }
        if Date().timeIntervalSince(Snowflake.toDate(msg.id)) > Self.maxAge { diag.tooOld += 1; return }
        guard meta.isFor(account.userId) else { diag.notForMe += 1; return }
        guard markRouted(msg.id) else { return }
        diag.shown += 1

        let main = msg.attachments[0]
        let bg = (meta.hasBackgroundAudio && msg.attachments.count > 1) ? msg.attachments[1] : nil
        let evt = MediaEvent(
            id: String(msg.id),
            sender: meta.sender,
            avatarUrl: meta.avatarUrl,
            text: meta.text,
            mimeType: meta.mimeType,
            fullscreen: meta.fullscreen,
            noPseudo: meta.noPseudo,
            duration: meta.duration,
            cutShort: meta.cutShort,
            mainUrl: main.url,
            mainFileName: main.fileName,
            backgroundUrl: bg?.url,
            backgroundFileName: bg?.fileName)
        onMedia(evt)
    }

    private func markRouted(_ id: UInt64) -> Bool {
        if routed.contains(id) { return false }
        routed.insert(id)
        routedOrder.append(id)
        if routedOrder.count > 500 { routed.remove(routedOrder.removeFirst()) }
        return true
    }

    // ───────────────────────── modèle de message ─────────────────────────

    private struct DumpMessageModel {
        let id: UInt64
        let authorId: String
        let content: String
        let attachments: [(url: String, fileName: String)]
    }

    private func parseMessage(_ m: [String: Any], channelId: String) -> DumpMessageModel? {
        guard let idStr = m["id"] as? String, let id = UInt64(idStr) else { return nil }
        let content = (m["content"] as? String) ?? ""
        let authorId = ((m["author"] as? [String: Any])?["id"] as? String) ?? ""
        var atts: [(String, String)] = []
        if let arr = m["attachments"] as? [[String: Any]] {
            for a in arr {
                let url = (a["url"] as? String) ?? ""
                let name = (a["filename"] as? String) ?? "media.bin"
                if !url.isEmpty { atts.append((url, name)) }
            }
        }
        return DumpMessageModel(id: id, authorId: authorId, content: content, attachments: atts)
    }
}
