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
    private let factory: PixelBufferFactory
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

    // Rapport à l'UI
    var onState: ((Bool) -> Void)?          // true = un média est en cours
    private(set) var isPlaying = false

    init(rest: DiscordRest, canvas: CGSize) {
        self.rest = rest
        self.canvas = canvas
        self.factory = PixelBufferFactory(size: canvas)
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = CGRect(origin: .zero, size: canvas)
    }

    // ───────────────────────── session audio + PiP ─────────────────────────

    func configureAudioSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? s.setActive(true)
    }

    /// À appeler une fois que displayLayer est dans une fenêtre visible.
    func setupPiPIfPossible() {
        guard AVPictureInPictureController.isPictureInPictureSupported(), pipController == nil else { return }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        pipController = controller
    }

    func startPiP() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive { return }
        pip.startPictureInPicture()
    }

    func stopPiP() { pipController?.stopPictureInPicture() }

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
        queueSerial.async { self.current?.teardown(); self.current = nil }
    }

    func enqueue(_ event: MediaEvent) {
        queueSerial.async { self.pending.append(event) }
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
                image = FrameComposer.render(state, canvas: canvas)
            }
        } else {
            // Au repos : on alimente quand même la PiP, mais moins souvent (économie).
            idleFrameCounter += 1
            if idleFrameCounter % 3 != 0 { return }
            image = idleFrame()
        }

        enqueueImage(image)
    }

    private func enqueueImage(_ image: UIImage) {
        guard displayLayer.isReadyForMoreMediaData,
              let pb = factory.pixelBuffer(from: image),
              let sb = factory.sampleBuffer(from: pb) else { return }
        displayLayer.enqueue(sb)
    }

    // ───────────────────────── gestion d'un média ─────────────────────────

    private func beginMedia(_ event: MediaEvent) async {
        guard let media = await MediaLoader.load(event, rest: rest, volume: volume) else {
            queueSerial.async { self.loading = false }        // média cassé : on passe
            return
        }
        // Durée effective (= logique de OverlayWindow.PlayAsync)
        var dur = LivechatMessage.clampDuration(event.duration)
        if event.cutShort {
            if media.kind == .gif, media.gifLoopSeconds > 0.2 { dur = min(dur, media.gifLoopSeconds) }
            if media.kind == .video || media.kind == .audio, media.videoNaturalDuration > 0 {
                dur = min(dur, max(media.videoNaturalDuration, media.audioPlayer?.duration ?? 0))
            }
        }

        queueSerial.async {
            self.current = media
            self.currentStart = CACurrentMediaTime()
            self.currentDuration = dur
            self.loading = false
            self.lastVideoImage = nil
            self.isPlaying = true
            DispatchQueue.main.async { self.onState?(true) }

            // Lecture
            media.player?.seek(to: .zero)
            media.player?.play()
            media.audioPlayer?.play()
            media.bgAudioPlayer?.play()

            if media.kind == .video || media.kind == .audio {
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
        DispatchQueue.main.async { self.onState?(false) }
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

    private func makeIdleFrame() -> UIImage {
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        return UIGraphicsImageRenderer(size: canvas, format: fmt).image { ctx in
            OverlayTheme.canvasBg.setFill()
            ctx.cgContext.fill(CGRect(origin: .zero, size: canvas))
            let txt = "Livechat\nen écoute…"
            let para = NSMutableParagraphStyle(); para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: canvas.width * 0.055, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.65),
                .paragraphStyle: para]
            let s = (txt as NSString).boundingRect(with: canvas, options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
            (txt as NSString).draw(with: CGRect(x: 0, y: canvas.height/2 - s.height/2, width: canvas.width, height: s.height),
                                   options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
            // petit point vert « en ligne »
            OverlayTheme.green.setFill()
            let r: CGFloat = canvas.width * 0.012
            UIBezierPath(ovalIn: CGRect(x: canvas.width/2 - r, y: canvas.height/2 - s.height/2 - r*4, width: r*2, height: r*2)).fill()
        }
    }
}

// ───────────────────────── délégués PiP ─────────────────────────

extension PipEngine: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        // Flux « live » : pas de barre de lecture.
        CMTimeRange(start: .zero, duration: .positiveInfinity)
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
    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        NSLog("[Livechat] PiP n'a pas pu démarrer : \(error.localizedDescription)")
    }
}
