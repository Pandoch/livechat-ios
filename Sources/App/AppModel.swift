import SwiftUI
import UIKit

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

    private var poller: MediaPoller?
    @Published private(set) var engine: PipEngine?

    /// Canevas de rendu de la fenêtre flottante (3:4, bon compromis pour la PiP).
    let canvas = CGSize(width: 720, height: 960)

    init() {
        accounts = SecretStore.load()
        active = accounts.last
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
        engine.onMediaShown = { [weak self] ev in
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            self?.lastShown = "\(ev.sender) à \(f.string(from: Date()))"
        }
        engine.start()
        self.engine = engine

        let poller = MediaPoller(account: account) { [weak engine] event in
            engine?.enqueue(event)        // capture directe : pas d'accès à l'état MainActor en tâche de fond
        }
        poller.onStatus = { [weak self] status in
            Task { @MainActor in
                switch status {
                case .connecting:     self?.statusText = "Connexion à Discord…"
                case .online(let n):  self?.statusText = "En écoute · \(n) serveur(s)"; self?.isLive = true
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
