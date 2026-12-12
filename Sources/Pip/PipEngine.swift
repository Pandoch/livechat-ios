import UIKit
import AVKit
import AVFoundation
import CoreMedia

/// Moteur d'affichage : compose l'overlay frame par frame et le diffuse dans un
/// AVSampleBufferDisplayLayer, lui-même piloté par AVPictureInPictureController.
/// Résultat : les livechats s'affichent dans une fenêtre flottante PAR-DESSUS les autres apps
/// (c'est la seule façon, validée par Apple, d'afficher du contenu au-dessus du reste sur iOS).
final class PipEngine: NSObject {

    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var pipController: AVPictureInPictureController?

    private let canvas: CGSize
    /// Une fabrique de pixel buffers par taille (chaque média a son propre format).
    private var factories: [String: PixelBufferFactory] = [:]
    /// Taille du canevas du média en cours (= format du média).
    private var mediaCanvas: CGSize = .zero
    /// Forme de la fenêtre au repos (réglable dans l'app).
    var idleStyle: IdleStyle = .bar {
        didSet { queueSerial.async { self.cachedIdle = self.makeIdleFrame() } }
    }
    private var idleCanvas: CGSize { idleStyle.canvas }
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let rest: DiscordRest
    var volume: Float = 1.0

    private let queueSerial = DispatchQueue(label: "com.couscouscorp.livechat.frames")
    private var timer: DispatchSourceTimer?

    // File d'attente et média courant
    private var pending: [MediaEvent] = []
    private var current: LoadedMedia?
    private var currentStart: CFTimeInterval = 0
    private var currentDuration: TimeInterval = 0
    private var loading = false
    private var lastVideoImage: UIImage?
    private var idleFrameCounter = 0
    private var framesSent = 0

    // PiP
    private var possibleObservation: NSKeyValueObservation?
    private var wantsPiP = false

    // ───────── rapports à l'UI (toujours appelés sur le thread principal) ─────────
    var onPlaying: ((Bool) -> Void)?                 // un média est en cours
    var onPiPState: ((Bool) -> Void)?                // la fenêtre flottante est réellement active
    var onMessage: ((String) -> Void)?               // info / erreur lisible
    var onMediaShown: ((MediaEvent, UIImage?) -> Void)?   // un livechat vient de s'afficher (+ vignette)
    var onArtwork: ((UIImage) -> Void)?             // image courante (lecteur « En cours de lecture »)
    var onIdle: (() -> Void)?                        // retour au repos
    private(set) var isPlaying = false
    private var artworkCounter = 0

    /// En pause (depuis l'écran verrouillé / la Dynamic Island) : les livechats reçus sont ignorés.
    var paused = false {
        didSet { let p = paused; queueSerial.async { self.isPausedQ = p; if p { self.pending.removeAll() } } }
    }
    private var isPausedQ = false

    /// Passage automatique en fenêtre flottante quand on quitte l'app (désactivé en mode Dynamic Island).
    var autoPiP = true {
        didSet { pipController?.canStartPictureInPictureAutomaticallyFromInline = autoPiP }
    }

    init(rest: DiscordRest, canvas: CGSize) {
        self.rest = rest
        self.canvas = canvas
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = CGRect(origin: .zero, size: canvas)
        setupTimebase()
    }

    /// Horloge vidéo du layer : sans elle, AVSampleBufferDisplayLayer peut rester noir.
    private func setupTimebase() {
        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                        sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &tb)
        if let tb {
            CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(tb, rate: 1.0)
            displayLayer.controlTimebase = tb
        }
    }

    private func ui(_ block: @escaping () -> Void) { DispatchQueue.main.async(execute: block) }

    // ───────────────────────── session audio + PiP ─────────────────────────

    func configureAudioSession() {
        let s = AVAudioSession.sharedInstance()
        do {
            // .playback SANS mixWithOthers : condition pour qu'iOS autorise la PiP.
            try s.setCategory(.playback, mode: .moviePlayback, options: [])
            try s.setActive(true)
        } catch {
            ui { self.onMessage?("Session audio indisponible : \(error.localizedDescription)") }
        }
    }

    /// À appeler une fois que displayLayer est dans une fenêtre visible.
    func setupPiPIfPossible() {
        guard pipController == nil else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            ui { self.onMessage?("Cet appareil ne supporte pas la fenêtre flottante (PiP).") }
            return
        }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        // Passe automatiquement en fenêtre flottante quand on quitte l'app.
        controller.canStartPictureInPictureAutomaticallyFromInline = autoPiP
        pipController = controller

        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            guard let self else { return }
            if c.isPictureInPicturePossible && self.wantsPiP && !c.isPictureInPictureActive {
                DispatchQueue.main.async { c.startPictureInPicture() }
            }
        }
    }

    func startPiP() {
        wantsPiP = true
        configureAudioSession()
        guard let pip = pipController else {
            onMessage?("Fenêtre flottante pas encore prête, réessaie dans une seconde.")
            return
        }
        if pip.isPictureInPictureActive { onPiPState?(true); return }
        if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        } else {
            onMessage?("Préparation de la fenêtre flottante…")
            // Si rien après 4 s, on l'explique au lieu de mentir.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, let pip = self.pipController, self.wantsPiP, !pip.isPictureInPictureActive else { return }
                self.onMessage?("iOS refuse d'ouvrir la fenêtre flottante pour l'instant (frames envoyées : \(self.framesSent)). Reste sur cet écran quelques secondes puis réessaie.")
            }
        }
    }

    func stopPiP() {
        wantsPiP = false
        pipController?.stopPictureInPicture()
    }

    var isPiPActive: Bool { pipController?.isPictureInPictureActive ?? false }

    // ───────────────────────── boucle de frames ─────────────────────────

    func start() {
        configureAudioSession()
        let t = DispatchSource.makeTimerSource(queue: queueSerial)
        t.schedule(deadline: .now(), repeating: 1.0 / 24.0)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel(); timer = nil
        possibleObservation = nil
        pipController?.stopPictureInPicture()
        queueSerial.async { self.current?.teardown(); self.current = nil }
    }

    func enqueue(_ event: MediaEvent) {
        queueSerial.async { if !self.isPausedQ { self.pending.append(event) } }
    }

    private func tick() {
        // Démarre un nouveau média si libre
        if current == nil, !loading, !pending.isEmpty {
            let event = pending.removeFirst()
            loading = true
            Task { await self.beginMedia(event) }
        }

        let image: UIImage
        if let media = current {
            let now = CACurrentMediaTime()
            let elapsed = now - currentStart
            let total = currentDuration + FrameComposer.exitDuration
            if elapsed >= total {
                endCurrent()
                image = idleFrame()
            } else {
                let state = FrameState(media: media, currentImage: frameImage(for: media, elapsed: elapsed),
                                       elapsed: elapsed, duration: currentDuration,
                                       equalizerPhase: now)
                image = FrameComposer.render(state, canvas: mediaCanvas)
                artworkCounter += 1
                if artworkCounter % 12 == 0, media.kind == .gif || media.kind == .video {
                    let img = image
                    ui { self.onArtwork?(img) }
                }
            }
        } else {
            // Au repos : on alimente quand même la PiP, mais moins souvent (économie).
            idleFrameCounter += 1
            if idleFrameCounter % 6 != 0 && framesSent > 0 { return }
            image = idleFrame()
        }

        enqueueImage(image)
    }

    private func enqueueImage(_ image: UIImage) {
        if displayLayer.status == .failed { displayLayer.flush() }
        let key = "\(Int(image.size.width))x\(Int(image.size.height))"
        let f: PixelBufferFactory
        if let existing = factories[key] { f = existing }
        else { f = PixelBufferFactory(size: image.size); factories[key] = f }
        guard displayLayer.isReadyForMoreMediaData,
              let pb = f.pixelBuffer(from: image),
              let sb = f.sampleBuffer(from: pb) else { return }
        displayLayer.enqueue(sb)
        framesSent += 1
    }

    // ───────────────────────── gestion d'un média ─────────────────────────

    private func beginMedia(_ event: MediaEvent) async {
        guard let media = await MediaLoader.load(event, rest: rest, volume: volume) else {
            ui { self.onMessage?("Média de \(event.sender) impossible à télécharger.") }
            queueSerial.async { self.loading = false }
            return
        }
        // Durée effective (= logique de OverlayWindow.PlayAsync)
        var dur = LivechatMessage.clampDuration(event.duration)
        if event.cutShort {
            if media.kind == .gif, media.gifLoopSeconds > 0.2 { dur = min(dur, media.gifLoopSeconds) }
            if media.kind == .video, media.videoNaturalDuration > 0 { dur = min(dur, media.videoNaturalDuration) }
            if media.kind == .audio, let d = media.audioPlayer?.duration, d > 0 { dur = min(dur, d) }
        }

        queueSerial.async {
            self.current = media
            self.mediaCanvas = FrameComposer.canvasSize(for: media)
            self.currentStart = CACurrentMediaTime()
            self.currentDuration = dur
            self.loading = false
            self.lastVideoImage = nil
            self.isPlaying = true
            self.ui {
                self.onPlaying?(true)
                self.onMediaShown?(event, media.still ?? media.gifFrames.first ?? media.avatar)
            }

            media.player?.seek(to: .zero)
            media.player?.play()
            media.audioPlayer?.play()
            media.bgAudioPlayer?.play()

            if media.kind == .video {
                NotificationCenter.default.addObserver(self, selector: #selector(self.loopToStart(_:)),
                    name: .AVPlayerItemDidPlayToEndTime, object: media.player?.currentItem)
            }
        }
    }

    @objc private func loopToStart(_ note: Notification) {
        queueSerial.async {
            guard let media = self.current, !media.event.cutShort else { return }
            media.player?.seek(to: .zero)
            media.player?.play()
        }
    }

    private func endCurrent() {
        if let item = current?.player?.currentItem {
            NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: item)
        }
        current?.teardown()
        current = nil
        isPlaying = false
        ui { self.onPlaying?(false); self.onIdle?() }
    }

    // ───────────────────────── image courante d'un média ─────────────────────────

    private func frameImage(for media: LoadedMedia, elapsed: TimeInterval) -> UIImage? {
        switch media.kind {
        case .image:
            return media.still
        case .gif:
            return gifFrame(media, elapsed: elapsed)
        case .audio:
            return nil   // le panneau audio est dessiné par le composeur
        case .video:
            if let out = media.videoOutput, let player = media.player {
                let t = player.currentTime()
                if out.hasNewPixelBuffer(forItemTime: t),
                   let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
                    let ci = CIImage(cvPixelBuffer: pb)
                    if let cg = ciContext.createCGImage(ci, from: ci.extent) {
                        lastVideoImage = UIImage(cgImage: cg)
                    }
                }
            }
            return lastVideoImage
        }
    }

    private func gifFrame(_ media: LoadedMedia, elapsed: TimeInterval) -> UIImage? {
        guard !media.gifFrames.isEmpty else { return media.still }
        let loop = max(0.1, media.gifLoopSeconds)
        var t = elapsed.truncatingRemainder(dividingBy: loop)
        for (i, d) in media.gifDelays.enumerated() {
            if t < d { return media.gifFrames[i] }
            t -= d
        }
        return media.gifFrames.last
    }

    // ───────────────────────── frame « au repos » ─────────────────────────

    private lazy var cachedIdle: UIImage = makeIdleFrame()

    private func idleFrame() -> UIImage { cachedIdle }

    /// Au repos : petite fenêtre discrète. iOS impose la SURFACE de la fenêtre flottante,
    /// pas sa forme : on choisit donc une forme étroite à coller contre un bord.
    private func makeIdleFrame() -> UIImage {
        let size = idleCanvas
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor.black.setFill()
            ctx.cgContext.fill(CGRect(origin: .zero, size: size))

            // Carré : uniquement le logo, bord à bord (pas de fond noir visible)
            if size.width == size.height {
                UIImage(named: "Logo")?.draw(in: CGRect(origin: .zero, size: size))
                return
            }

            let vertical = size.height >= size.width
            let short = min(size.width, size.height)
            let side = short * 0.72
            let d = short * 0.16
            let logoRect: CGRect
            let dotRect: CGRect
            if vertical {
                // logo + point vert au centre de la barre (le plus visible quelle que soit la façon dont on la range)
                let total = side + d * 1.8
                let y0 = (size.height - total) / 2
                logoRect = CGRect(x: (size.width - side) / 2, y: y0, width: side, height: side)
                dotRect = CGRect(x: (size.width - d) / 2, y: logoRect.maxY + d * 0.8, width: d, height: d)
            } else {
                let total = side + d * 1.8
                let x0 = (size.width - total) / 2
                logoRect = CGRect(x: x0, y: (size.height - side) / 2, width: side, height: side)
                dotRect = CGRect(x: logoRect.maxX + d * 0.8, y: (size.height - d) / 2, width: d, height: d)
            }
            if let logo = UIImage(named: "Logo") {
                ctx.cgContext.saveGState()
                UIBezierPath(roundedRect: logoRect, cornerRadius: side * 0.24).addClip()
                logo.draw(in: logoRect)
                ctx.cgContext.restoreGState()
            }
            OverlayTheme.green.setFill()
            UIBezierPath(ovalIn: dotRect).fill()
        }
    }
}

/// Formes possibles de la fenêtre flottante quand aucun livechat n'est affiché.
enum IdleStyle: String, CaseIterable, Identifiable {
    case square, bar, thin, horizontal
    var id: String { rawValue }
    var label: String {
        switch self {
        case .square: return "Carré"
        case .bar: return "Barre"
        case .thin: return "Ultra-fine"
        case .horizontal: return "Horizontale"
        }
    }
    var canvas: CGSize {
        switch self {
        case .square: return CGSize(width: 256, height: 256)
        case .bar: return CGSize(width: 100, height: 360)
        case .thin: return CGSize(width: 60, height: 400)
        case .horizontal: return CGSize(width: 360, height: 100)
        }
    }
}




// ───────────────────────── délégués PiP ─────────────────────────

extension PipEngine: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        // Flux « live » : pas de barre de lecture.
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

extension PipEngine: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        ui { self.onPiPState?(true); self.onMessage?("Fenêtre flottante ouverte. Tu peux quitter l'app.") }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        ui { self.onPiPState?(false) }
    }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        ui {
            self.onPiPState?(false)
            self.onMessage?("Fenêtre flottante refusée par iOS : \(error.localizedDescription)")
        }
    }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}
