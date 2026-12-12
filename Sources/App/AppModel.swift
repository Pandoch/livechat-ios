import SwiftUI
import UIKit
import UserNotifications

/// État global de l'app : comptes liés, connexion Discord, moteur d'affichage PiP.
@MainActor
final class AppModel: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var active: Account?
    @Published var statusText = "Non lié"
    @Published var isLive = false
    @Published var showingMedia = false
    @Published var linkError: String?
    @Published var pipActive = false            // état RÉEL (rapporté par iOS)
    @Published var infoText: String?            // dernier message d'info / erreur
    @Published var diag = MediaPoller.Diag()
    @Published var lastShown: String?           // « Pseudo · il y a … »

    /// Forme de la fenêtre flottante au repos.
    @Published var idleStyle: IdleStyle = IdleStyle(rawValue: UserDefaults.standard.string(forKey: "idleStyle") ?? "") ?? .square {
        didSet {
            UserDefaults.standard.set(idleStyle.rawValue, forKey: "idleStyle")
            engine?.idleStyle = idleStyle
        }
    }
    /// Fenêtre flottante (PiP) ou Dynamic Island / écran verrouillé seulement.
    @Published var displayMode: DisplayMode = DisplayMode(rawValue: UserDefaults.standard.string(forKey: "displayMode") ?? "") ?? .pip {
        didSet {
            UserDefaults.standard.set(displayMode.rawValue, forKey: "displayMode")
            applyDisplayMode()
        }
    }
    @Published var livechatPaused = false
    let nowPlaying = NowPlayingController()

    private func applyDisplayMode() {
        engine?.autoPiP = (displayMode == .pip)
        if displayMode == .island { engine?.stopPiP() }
    }

    /// Notification (avec l'image) à chaque livechat reçu quand on n'est pas dans l'app :
    /// permet de ranger complètement la fenêtre flottante sur le côté.
    @Published var notifyEnabled: Bool = UserDefaults.standard.object(forKey: "notifyEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notifyEnabled, forKey: "notifyEnabled")
            if notifyEnabled { requestNotificationPermission() }
        }
    }

    private var poller: MediaPoller?
    @Published private(set) var engine: PipEngine?

    /// Canevas de rendu de la fenêtre flottante (3:4, bon compromis pour la PiP).
    let canvas = CGSize(width: 720, height: 960)

    init() {
        accounts = SecretStore.load()
        active = accounts.last
    }

    // ───────── notifications ─────────

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    private func notify(_ ev: MediaEvent, thumbnail: UIImage?) {
        guard notifyEnabled, UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = ev.noPseudo ? "Livechat" : ev.sender
        let text = ev.text.trimmingCharacters(in: .whitespacesAndNewlines)
        content.body = text.isEmpty ? "Nouveau livechat — sors la fenêtre flottante du bord" : text
        content.sound = nil
        content.interruptionLevel = .active
        if let thumb = thumbnail, let data = Self.thumbnailData(thumb) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("lc-\(UUID().uuidString).jpg")
            if (try? data.write(to: url)) != nil,
               let att = try? UNNotificationAttachment(identifier: "media", url: url) {
                content.attachments = [att]
            }
        }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private static func thumbnailData(_ img: UIImage) -> Data? {
        let maxSide: CGFloat = 600
        let s = min(1, maxSide / max(img.size.width, img.size.height))
        let size = CGSize(width: max(1, img.size.width * s), height: max(1, img.size.height * s))
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        return small.jpegData(compressionQuality: 0.8)
    }

    /// Démarre l'écoute si un Livechat est déjà lié (au lancement).
    func startIfLinked() {
        guard engine == nil else { return }
        guard let account = active else { statusText = "Non lié"; return }
        startEngine(for: account)
    }

    private func startEngine(for account: Account) {
        poller?.stop()
        engine?.stop()
        diag = MediaPoller.Diag()

        let rest = DiscordRest(token: account.botToken)
        let engine = PipEngine(rest: rest, canvas: canvas)
        engine.onPlaying = { [weak self] playing in self?.showingMedia = playing }
        engine.onPiPState = { [weak self] active in self?.pipActive = active }
        engine.onMessage = { [weak self] text in self?.infoText = text }
        engine.idleStyle = idleStyle
        engine.onMediaShown = { [weak self] ev, thumb in
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            self?.lastShown = "\(ev.sender) à \(f.string(from: Date()))"
            self?.notify(ev, thumbnail: thumb)
            self?.nowPlaying.showMedia(sender: ev.noPseudo ? "Livechat" : ev.sender,
                                       caption: ev.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                       image: thumb)
        }
        engine.onArtwork = { [weak self] img in self?.nowPlaying.updateArtwork(img) }
        engine.onIdle = { [weak self] in
            guard let self else { return }
            self.nowPlaying.showIdle(status: self.statusText)
        }
        engine.paused = livechatPaused
        nowPlaying.onPauseChanged = { [weak self, weak engine] p in
            self?.livechatPaused = p
            engine?.paused = p
        }
        if notifyEnabled { requestNotificationPermission() }
        engine.start()
        self.engine = engine
        applyDisplayMode()
        nowPlaying.start()
        nowPlaying.showIdle(status: "En écoute")

        let poller = MediaPoller(account: account) { [weak engine] event in
            engine?.enqueue(event)        // capture directe : pas d'accès à l'état MainActor en tâche de fond
        }
        poller.onStatus = { [weak self] status in
            Task { @MainActor in
                switch status {
                case .connecting:     self?.statusText = "Connexion à Discord…"
                case .online(let n):
                    self?.statusText = "En écoute · \(n) serveur(s)"; self?.isLive = true
                    if self?.showingMedia == false { self?.nowPlaying.showIdle(status: "En écoute · \(n) serveur(s)") }
                case .error(let m):   self?.statusText = m; self?.isLive = false
                }
            }
        }
        poller.onDiag = { [weak self] d in
            Task { @MainActor in self?.diag = d }
        }
        poller.start()
        self.poller = poller
        statusText = "Connexion à Discord…"
    }

    // ───────── liage ─────────

    func handle(linkString raw: String) {
        guard let payload = LinkPayload.extract(from: raw) else {
            linkError = "Ce n'est pas un lien Livechat. Fais /link dans Discord, puis colle le lien ici."
            return
        }
        do {
            let data = try LinkPayload.parse(payload)
            let account = SecretStore.upsert(from: data, label: "Mon Livechat")
            accounts = SecretStore.load()
            active = account
            linkError = nil
            startEngine(for: account)
        } catch {
            linkError = error.localizedDescription
        }
    }

    func unlink(_ account: Account) {
        SecretStore.remove(account)
        accounts = SecretStore.load()
        if active == account {
            active = accounts.last
            poller?.stop(); engine?.stop()
            engine = nil
            isLive = false
            pipActive = false
            statusText = "Non lié"
        }
    }

    // ───────── PiP ─────────

    func startPiP() { engine?.startPiP() }       // l'état réel arrive par onPiPState
    func stopPiP() { engine?.stopPiP() }
    func togglePause() { nowPlaying.setPaused(!livechatPaused) }

    /// Affiche un faux livechat local (sans Discord) pour vérifier la fenêtre flottante.
    func sendTest() {
        let ev = MediaEvent(id: "test-\(UUID().uuidString)",
                            sender: "Test Livechat", avatarUrl: "", text: "ÇA MARCHE !",
                            mimeType: "image/png", fullscreen: false, noPseudo: false,
                            duration: 6, cutShort: false,
                            mainUrl: "test://logo", mainFileName: "test.png",
                            backgroundUrl: nil, backgroundFileName: nil)
        engine?.enqueue(ev)
        infoText = "Test envoyé : il doit apparaître dans l'aperçu (et dans la fenêtre flottante si elle est ouverte)."
    }
}
