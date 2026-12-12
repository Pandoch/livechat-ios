import UIKit

/// État d'animation d'un média en cours d'affichage.
struct FrameState {
    var media: LoadedMedia
    var currentImage: UIImage?        // image à afficher maintenant (still / frame gif / frame vidéo)
    var elapsed: TimeInterval         // temps écoulé depuis l'apparition
    var duration: TimeInterval        // durée d'affichage demandée
    var equalizerPhase: Double = 0    // pour l'audio
}

/// Dessine UNE frame de l'overlay, au plus près de OverlayWindow.xaml.
/// Utilisé à la fois pour la PiP (par-dessus les autres apps) et l'aperçu plein écran dans l'app.
enum FrameComposer {

    /// Taille du canevas pour un média : EXACTEMENT son format (borné 1:2 → 2:1),
    /// pour que la fenêtre flottante épouse le média sans bandes noires autour.
    static func canvasSize(for media: LoadedMedia) -> CGSize {
        if media.kind == .audio { return CGSize(width: 960, height: 720) }
        let n = media.naturalSize
        var ratio = max(1, n.width) / max(1, n.height)
        ratio = min(2.0, max(0.5, ratio))
        let long: CGFloat = 960
        let w = ratio >= 1 ? long : long * ratio
        let h = ratio >= 1 ? long / ratio : long
        func even(_ v: CGFloat) -> CGFloat { CGFloat(Int(v.rounded()) & ~1) }
        return CGSize(width: even(w), height: even(h))
    }

    static func render(_ state: FrameState, canvas: CGSize) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvas, format: fmt)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let ev = state.media.event
            let full = CGRect(origin: .zero, size: canvas)
            UIColor.black.setFill(); cg.fill(full)

            // Fondu d'entrée / de sortie (pas de zoom : il ferait réapparaître du noir sur les bords)
            let anim = animation(elapsed: state.elapsed, duration: state.duration, fullscreen: true)
            cg.saveGState()
            cg.setAlpha(anim.opacity)

            // Média bord à bord (le canevas a déjà le format du média)
            if state.media.kind == .audio {
                drawAudioPanel(in: full, phase: state.equalizerPhase, barCount: 9, ctx: cg)
            } else if let img = state.currentImage {
                drawAspectFill(img, in: full, ctx: cg)
            }

            let unit = min(canvas.width, canvas.height)

            // Pseudo façon PC : avatar rond à anneau vert + pseudo blanc gras contouré de noir
            if !ev.noPseudo && !ev.fullscreen {
                drawHeader(sender: ev.sender, avatar: state.media.avatar, canvas: canvas, unit: unit, ctx: cg)
            }

            // Légende « meme » (Impact blanc contour noir) en bas
            let caption = ev.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !caption.isEmpty && !ev.fullscreen {
                drawCaption(caption, canvas: canvas, unit: unit)
            }

            // Barre de progression verte tout en bas
            let frac = max(0, min(1, state.duration > 0 ? state.elapsed / state.duration : 0))
            if frac > 0 {
                let h = max(4, unit * 0.012)
                OverlayTheme.green.setFill()
                cg.fill(CGRect(x: 0, y: canvas.height - h, width: canvas.width * frac, height: h))
            }
            cg.restoreGState()
        }
    }

    // ───────────────────────── éléments ─────────────────────────

    private static func drawAspectFill(_ img: UIImage, in rect: CGRect, ctx cg: CGContext) {
        let s = max(rect.width / img.size.width, rect.height / img.size.height)
        let w = img.size.width * s, h = img.size.height * s
        cg.saveGState()
        cg.clip(to: rect)
        img.draw(in: CGRect(x: rect.midX - w/2, y: rect.midY - h/2, width: w, height: h))
        cg.restoreGState()
    }

    /// Texte blanc avec contour noir épais (comme le pseudo et la légende sur PC).
    private static func drawOutlined(_ text: String, in rect: CGRect, font: UIFont,
                                     para: NSParagraphStyle, strokeRatio: CGFloat) {
        let stroke: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: para,
            .foregroundColor: UIColor.white, .strokeColor: UIColor.black,
            .strokeWidth: strokeRatio * 100      // en % de la taille de police
        ]
        let fill: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para,
                                                   .foregroundColor: UIColor.white]
        let opts: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        (text as NSString).draw(with: rect, options: opts, attributes: stroke, context: nil)
        (text as NSString).draw(with: rect, options: opts, attributes: fill, context: nil)
    }

    private static func drawHeader(sender: String, avatar: UIImage?, canvas: CGSize, unit: CGFloat, ctx cg: CGContext) {
        let avatarSize = unit * 0.15
        let margin = unit * 0.035
        let avRect = CGRect(x: margin, y: margin, width: avatarSize, height: avatarSize)

        // Ombre douce sous l'avatar pour le détacher du média
        cg.saveGState()
        cg.setShadow(offset: .zero, blur: avatarSize * 0.25, color: UIColor.black.withAlphaComponent(0.6).cgColor)
        OverlayTheme.avatarBg.setFill()
        UIBezierPath(ovalIn: avRect).fill()
        cg.restoreGState()

        if let avatar {
            cg.saveGState()
            UIBezierPath(ovalIn: avRect).addClip()
            let s = max(avRect.width / avatar.size.width, avRect.height / avatar.size.height)
            let w = avatar.size.width * s, h = avatar.size.height * s
            avatar.draw(in: CGRect(x: avRect.midX - w/2, y: avRect.midY - h/2, width: w, height: h))
            cg.restoreGState()
        }
        let ringW = max(3, avatarSize * 0.075)
        let ring = UIBezierPath(ovalIn: avRect.insetBy(dx: ringW/2, dy: ringW/2))
        OverlayTheme.green.setStroke(); ring.lineWidth = ringW; ring.stroke()

        // Pseudo
        let font = OverlayTheme.senderFont(size: avatarSize * 0.50)
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let x = avRect.maxX + avatarSize * 0.15
        let maxW = canvas.width - x - margin
        let nameH = font.lineHeight * 1.1
        let nameRect = CGRect(x: x, y: avRect.midY - nameH / 2, width: maxW, height: nameH)
        drawOutlined(sender, in: nameRect, font: font, para: para, strokeRatio: 0.09)
    }

    private static func drawCaption(_ text: String, canvas: CGSize, unit: CGFloat) {
        let fontSize = unit * 0.10
        let font = OverlayTheme.captionFont(size: fontSize)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        let maxW = canvas.width * 0.92
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para]
        let bounds = (text.uppercased() as NSString).boundingRect(
            with: CGSize(width: maxW, height: fontSize * 4),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil)
        let textH = min(ceil(bounds.height), fontSize * 3.6)
        let bottomPad = unit * 0.045
        let rect = CGRect(x: (canvas.width - maxW) / 2, y: canvas.height - bottomPad - textH,
                          width: maxW, height: textH)
        drawOutlined(text.uppercased(), in: rect, font: font, para: para, strokeRatio: 0.12)
    }

    private static func drawAudioPanel(in rect: CGRect, phase: Double, barCount: Int, ctx cg: CGContext) {
        // Dégradé diagonal
        let colors = [OverlayTheme.audioTop.cgColor, OverlayTheme.audioMid.cgColor, OverlayTheme.audioBottom.cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.6, 1]) {
            cg.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.minY),
                                  end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
        }
        // Égaliseur (barres vertes animées)
        let barW = rect.width * 0.018
        let gap = barW * 0.9
        let totalW = CGFloat(barCount) * barW + CGFloat(barCount - 1) * gap
        let maxBarH = rect.height * 0.4
        var x = rect.midX - totalW / 2
        let baseY = rect.midY + maxBarH / 2
        for i in 0..<barCount {
            let t = phase + Double(i) * 0.7
            let level = 0.2 + 0.8 * (0.5 + 0.5 * sin(t * 3.0))
            let h = maxBarH * CGFloat(level)
            let bar = UIBezierPath(roundedRect: CGRect(x: x, y: baseY - h, width: barW, height: h),
                                   cornerRadius: barW / 2)
            OverlayTheme.green.setFill(); bar.fill()
            x += barW + gap
        }
        // Icône note (simple cercle + hampe) au-dessus
        let noteY = rect.minY + rect.height * 0.28
        let note = UIBezierPath(ovalIn: CGRect(x: rect.midX - rect.width*0.03, y: noteY, width: rect.width*0.06, height: rect.width*0.045))
        UIColor.white.withAlphaComponent(0.9).setFill(); note.fill()
    }

    // ───────────────────────── animations (= AnimateIn / AnimateOut) ─────────────────────────

    struct Anim { var opacity: CGFloat; var scale: CGFloat; var translateY: CGFloat }

    static let exitDuration: TimeInterval = 0.22

    static func animation(elapsed: TimeInterval, duration: TimeInterval, fullscreen: Bool) -> Anim {
        let inDur = 0.32
        if elapsed < inDur {                      // entrée
            let t = CGFloat(elapsed / inDur)
            let opacity = min(1, CGFloat(elapsed / 0.20))
            if fullscreen { return Anim(opacity: opacity, scale: 1, translateY: 0) }
            let b = backOut(t)
            return Anim(opacity: opacity, scale: 0.88 + 0.12 * b, translateY: 24 * (1 - b))
        }
        if elapsed > duration {                   // sortie
            let t = CGFloat(min(1, (elapsed - duration) / exitDuration))
            let e = easeIn(t)
            return Anim(opacity: 1 - e, scale: fullscreen ? 1 : (1 - 0.05 * e), translateY: 0)
        }
        return Anim(opacity: 1, scale: 1, translateY: 0)
    }

    private static func backOut(_ t: CGFloat) -> CGFloat {
        let s: CGFloat = 1.5                       // overshoot (amplitude ~0.35)
        let p = t - 1
        return 1 + p * p * ((s + 1) * p + s)
    }
    private static func easeIn(_ t: CGFloat) -> CGFloat { t * t * t }
}
