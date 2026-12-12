import UIKit
import AVFoundation
import MediaPlayer

/// Mode d'affichage choisi dans l'app.
enum DisplayMode: String, CaseIterable, Identifiable {
    case pip, island
    var id: String { rawValue }
    var label: String {
        switch self {
        case .pip: return "Fenêtre flottante"
        case .island: return "Dynamic Island"
        }
    }
}

/// Lecteur « En cours de lecture » d'iOS : écran verrouillé, centre de contrôle
/// et, sur les iPhone qui en ont une, la Dynamic Island (pochette + onde).
/// Une boucle audio silencieuse garde l'app éveillée en arrière-plan, même sans fenêtre flottante.
final class NowPlayingController {

    /// Appelé quand on appuie sur pause / lecture (écran verrouillé, Dynamic Island…).
    var onPauseChanged: ((Bool) -> Void)?
    private(set) var paused = false

    private var silentPlayer: AVAudioPlayer?
    private var title = "Livechat"
    private var subtitle = "En écoute"
    private var artwork: UIImage?
    private var commandsReady = false
    private var interruptionObserver: NSObjectProtocol?

    // ───────── boucle silencieuse ─────────

    func start() {
        setupCommands()
        if silentPlayer == nil, let p = try? AVAudioPlayer(data: Self.silentWav()) {
            p.numberOfLoops = -1
            p.volume = 1
            p.prepareToPlay()
            silentPlayer = p
        }
        silentPlayer?.play()
        if interruptionObserver == nil {
            // Après un appel / une autre app audio : on se relance dès que possible.
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                DispatchQueue.main.async {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self?.silentPlayer?.play()
                    self?.push()
                }
            }
        }
        push()
    }

    func stop() {
        silentPlayer?.stop()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // ───────── contenu affiché ─────────

    func showIdle(status: String) {
        title = "Livechat"
        subtitle = paused ? "En pause — appuie sur lecture pour reprendre" : status
        artwork = UIImage(named: "Logo")
        push()
    }

    func showMedia(sender: String, caption: String, image: UIImage?) {
        title = sender
        subtitle = caption.isEmpty ? "a envoyé un livechat" : caption
        if let image { artwork = image }
        push()
    }

    /// Image courante d'un média animé (GIF / vidéo) : rafraîchie régulièrement.
    func updateArtwork(_ image: UIImage) {
        artwork = image
        push()
    }

    private func push() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: subtitle,
            MPMediaItemPropertyAlbumTitle: "Livechat",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0.0 : 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        if let img = artwork ?? UIImage(named: "Logo") {
            let art = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            info[MPMediaItemPropertyArtwork] = art
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = paused ? .paused : .playing
    }

    // ───────── boutons lecture / pause ─────────

    private func setupCommands() {
        guard !commandsReady else { return }
        commandsReady = true
        UIApplication.shared.beginReceivingRemoteControlEvents()
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.isEnabled = true
        c.pauseCommand.isEnabled = true
        c.togglePlayPauseCommand.isEnabled = true
        c.playCommand.addTarget { [weak self] _ in self?.setPaused(false); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.setPaused(true); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.setPaused(!self.paused); return .success
        }
        for cmd in [c.nextTrackCommand, c.previousTrackCommand, c.skipForwardCommand,
                    c.skipBackwardCommand, c.changePlaybackPositionCommand] as [MPRemoteCommand] {
            cmd.isEnabled = false
        }
    }

    func setPaused(_ p: Bool) {
        paused = p
        if !p { silentPlayer?.play() }
        if p { subtitle = "En pause — appuie sur lecture pour reprendre" }
        push()
        onPauseChanged?(p)
    }

    // ───────── 1 s de silence au format WAV ─────────

    private static func silentWav() -> Data {
        let sampleRate: UInt32 = 8000
        let samples = Int(sampleRate)                 // 1 seconde, mono, 16 bits
        let dataSize = UInt32(samples * 2)
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataSize)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataSize)
        d.append(Data(count: Int(dataSize)))
        return d
    }
}
