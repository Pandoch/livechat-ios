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
    @Published var pipActive = false

    private var poller: MediaPoller?
    @Published private(set) var engine: PipEngine?

    /// Canevas de rendu (aspect de l'écran, largeur fixe pour les perfs).
    let canvas: CGSize

    init() {
        let b = UIScreen.main.bounds
        let sw = max(b.width, 1), sh = max(b.height, 1)
        let w: CGFloat = 720
        canvas = CGSize(width: w, height: (w * sh / sw).rounded())
        accounts = SecretStore.load()
        active = accounts.last
    }

    /// Démarre l'écoute si un Livechat est déjà lié (au lancement).
    func startIfLinked() {
        guard let account = active else { statusText = "Non lié"; return }
        startEngine(for: account)
    }

    private func startEngine(for account: Account) {
        poller?.stop()
        engine?.stop()

        let rest = DiscordRest(token: account.botToken)
        let engine = PipEngine(rest: rest, canvas: canvas)
        engine.onState = { [weak self] playing in
            Task { @MainActor in self?.showingMedia = playing }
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
                case .error(let m):   self?.statusText = m
                }
            }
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
            isLive = false
            statusText = "Non lié"
        }
    }

    // ───────── PiP ─────────

    func startPiP() {
        engine?.startPiP()
        // L'état réel est mis à jour par le délégué ; on reflète l'intention tout de suite.
        pipActive = true
    }
    func stopPiP() {
        engine?.stopPiP()
        pipActive = false
    }
}
