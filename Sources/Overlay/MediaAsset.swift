import UIKit
import AVFoundation
import ImageIO

/// Média téléchargé et préparé pour l'affichage.
final class LoadedMedia {
    let event: MediaEvent
    let kind: MediaKind
    var naturalSize: CGSize = CGSize(width: 640, height: 360)

    // Image fixe
    var still: UIImage?

    // GIF : images + délais, et durée d'une boucle
    var gifFrames: [UIImage] = []
    var gifDelays: [TimeInterval] = []
    var gifLoopSeconds: TimeInterval = 0

    // Vidéo
    var player: AVPlayer?
    var videoOutput: AVPlayerItemVideoOutput?
    var videoNaturalDuration: TimeInterval = 0

    // Audio (fichier principal audio OU musique de fond)
    var audioPlayer: AVAudioPlayer?
    var bgAudioPlayer: AVAudioPlayer?

    // Avatar
    var avatar: UIImage?

    init(event: MediaEvent) {
        self.event = event
        self.kind = event.kind
    }

    func teardown() {
        player?.pause()
        player = nil
        videoOutput = nil
        audioPlayer?.stop(); audioPlayer = nil
        bgAudioPlayer?.stop(); bgAudioPlayer = nil
    }
}

/// Télécharge et prépare le média d'un MediaEvent (équivalent de MediaPreparer.cs).
enum MediaLoader {
    static func load(_ event: MediaEvent, rest: DiscordRest, volume: Float) async -> LoadedMedia? {
        let media = LoadedMedia(event: event)

        // Média de test local (bouton « Tester l'affichage ») : aucun réseau.
        if event.mainUrl.hasPrefix("test://") {
            let logo = UIImage(named: "Logo")
            media.still = logo
            media.avatar = logo
            media.naturalSize = CGSize(width: 1024, height: 1024)
            return media
        }

        // Avatar (best-effort, ne bloque pas l'affichage s'il échoue)
        if !event.avatarUrl.isEmpty, let data = try? await rest.download(event.avatarUrl) {
            media.avatar = UIImage(data: data)
        }

        guard let data = try? await rest.download(event.mainUrl) else { return nil }

        // Fichier temporaire pour AVFoundation
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension((event.mainFileName as NSString).pathExtension.isEmpty ? "bin" : (event.mainFileName as NSString).pathExtension)
        try? data.write(to: tmp)

        switch event.kind {
        case .image:
            media.still = UIImage(data: data)
            media.naturalSize = media.still?.size ?? media.naturalSize

        case .gif:
            loadGif(data: data, into: media)

        case .video:
            await loadVideo(url: tmp, into: media, volume: volume)

        case .audio:
            media.audioPlayer = try? AVAudioPlayer(data: data)
            media.audioPlayer?.volume = volume
            media.audioPlayer?.numberOfLoops = event.cutShort ? 0 : -1
            media.naturalSize = CGSize(width: 520, height: 220)   // taille du panneau audio
        }

        // Musique de fond éventuelle
        if let bgUrl = event.backgroundUrl, let bgData = try? await rest.download(bgUrl) {
            media.bgAudioPlayer = try? AVAudioPlayer(data: bgData)
            let level: Float = event.kind == .video ? 0.55 : 1.0
            media.bgAudioPlayer?.volume = level * volume
            media.bgAudioPlayer?.numberOfLoops = event.cutShort ? 0 : -1
        }

        return media
    }

    private static func loadGif(data: Data, into media: LoadedMedia) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            media.still = UIImage(data: data); return
        }
        let count = CGImageSourceGetCount(src)
        var total: TimeInterval = 0
        for i in 0..<count {
            guard let cg = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            media.gifFrames.append(UIImage(cgImage: cg))
            let delay = gifDelay(src, i)
            media.gifDelays.append(delay)
            total += delay
        }
        media.gifLoopSeconds = total
        if let first = media.gifFrames.first { media.naturalSize = first.size }
        if media.gifFrames.isEmpty { media.still = UIImage(data: data) }
    }

    private static func gifDelay(_ src: CGImageSource, _ i: Int) -> TimeInterval {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
              let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else { return 0.1 }
        let unclamped = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double
        let clamped = gif[kCGImagePropertyGIFDelayTime] as? Double
        let d = unclamped ?? clamped ?? 0.1
        return d < 0.02 ? 0.1 : d
    }

    private static func loadVideo(url: URL, into media: LoadedMedia, volume: Float) async {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.volume = volume
        player.actionAtItemEnd = .none
        media.player = player
        media.videoOutput = output

        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let size = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let s = size.applying(transform)
            media.naturalSize = CGSize(width: abs(s.width), height: abs(s.height))
        }
        if let dur = try? await asset.load(.duration) {
            media.videoNaturalDuration = CMTimeGetSeconds(dur)
        }
    }
}
