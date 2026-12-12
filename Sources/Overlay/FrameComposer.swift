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

    static func render(_ state: FrameState, canvas: CGSize) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvas, format: fmt)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let ev = state.media.event
            let fullscreen = ev.fullscreen

            // Fond
            (fullscreen ? UIColor.black : OverlayTheme.canvasBg).setFill()
            cg.fill(CGRect(origin: .zero, size: canvas))

            // ── Animation d'ensemble (entrée : bounce + fondu ; sortie : fondu + léger retrait) ──
            let anim = animation(elapsed: state.elapsed, duration: state.duration, fullscreen: fullscreen)
            cg.saveGState()
            cg.setAlpha(anim.opacity)
            // scale + translation autour du centre du canevas
            cg.translateBy(x: canvas.width / 2, y: canvas.height / 2)
            cg.scaleBy(x: anim.scale, y: anim.scale)
            cg.translateBy(x: -canvas.width / 2, y: -canvas.height / 2 + anim.translateY)

            // ── Mise en page ──
            let hasCaption = !fullscreen && !ev.text.trimmingCharacters(in: .whitespaces).isEmpty
            let showHeader = !ev.noPseudo && !fullscreen
            let layout = computeLayout(natural: state.media.naturalSize, canvas: canvas,
                                       fullscreen: fullscreen, hasCaption: hasCaption,
                                       isAudio: state.media.kind == .audio)
            let mediaRect = layout.mediaRect
            let radius = fullscreen ? 0 : layout.cornerRadius

            // Ombre portée (mode normal)
            if !fullscreen {
                cg.saveGState()
                let shadowPath = UIBezierPath(roundedRect: mediaRect.offsetBy(dx: 0, dy: 6), cornerRadius: radius)
                cg.setShadow(offset: CGSize(width: 0, height: 8), blur: 30, color: UIColor.black.withAlphaComponent(0.5).cgColor)
                UIColor.black.withAlphaComponent(0.5).setFill()
                shadowPath.fill()
                cg.restoreGState()
            }

            // Cadre du média (fond + clip arrondi)
            let clip = UIBezierPath(roundedRect: mediaRect, cornerRadius: radius)
            cg.saveGState()
            OverlayTheme.frameBg.setFill()
            clip.fill()
            clip.addClip()

            if state.media.kind == .audio {
                drawAudioPanel(in: mediaRect, phase: state.equalizerPhase, barCount: 9, ctx: cg)
            } else if let img = state.currentImage {
                drawAspectFit(img, in: mediaRect)
            }
            cg.restoreGState()

            // Barre de progression (verte) en bas du média
            let frac = max(0, min(1, state.duration > 0 ? state.elapsed / state.duration : 0))
            if frac > 0 {
                let h = max(3, canvas.width * 0.007)
                let barRect = CGRect(x: mediaRect.minX, y: mediaRect.maxY - h,
                                     width: mediaRect.width * frac, height: h)
                cg.saveGState()
                clip.addClip()
                OverlayTheme.green.withAlphaComponent(0.9).setFill()
                UIBezierPath(rect: barRect).fill()
                cg.restoreGState()
            }

            // En-tête : pastille avatar (anneau vert) + pseudo, à cheval sur le bord haut du média
            if showHeader {
                drawHeader(sender: ev.sender, avatar: state.media.avatar,
                           mediaRect: mediaRect, canvas: canvas, ctx: cg)
            }

            // Légende « meme » : blanche, contour noir, chevauche le bas du média
            if hasCaption {
                drawCaption(ev.text, mediaRect: mediaRect, canvas: canvas)
            }

            cg.restoreGState()
        }
    }

    // ───────────────────────── mise en page (= Layout()) ─────────────────────────

    struct Layout { var mediaRect: CGRect; var cornerRadius: CGFloat }

    static func computeLayout(natural: CGSize, canvas: CGSize, fullscreen: Bool,
                              hasCaption: Bool, isAudio: Bool) -> Layout {
        let natW = max(1, natural.width), natH = max(1, natural.height)
        if fullscreen {
            let s = min(canvas.width / natW, canvas.height / natH)
            let w = natW * s, h = natH * s
            return Layout(mediaRect: CGRect(x: (canvas.width - w)/2, y: (canvas.height - h)/2, width: w, height: h),
                          cornerRadius: 0)
        }
        let side = canvas.width * 0.045
        let top = canvas.height * 0.10
        let bottom = (hasCaption ? canvas.height * 0.16 : canvas.height * 0.055)
        let maxW = canvas.width - 2 * side
        let maxH = canvas.height - top - bottom
        let maxUpscale: CGFloat = isAudio ? 1.0 : 2.0
        let scale = min(min(maxW / natW, maxH / natH), maxUpscale)
        var w = (natW * scale).rounded()
        var h = (natH * scale).rounded()
        if w < canvas.width * 0.3 { let k = (canvas.width * 0.3) / w; w = canvas.width * 0.3; h = min(maxH, h * k) }
        let x = (canvas.width - w) / 2
        let radius = max(14, min(w, h) * 0.055)
        return Layout(mediaRect: CGRect(x: x, y: top, width: w, height: h), cornerRadius: radius)
    }

    // ───────────────────────── éléments ─────────────────────────

    private static func drawAspectFit(_ img: UIImage, in rect: CGRect) {
        let s = min(rect.width / img.size.width, rect.height / img.size.height)
        let w = img.size.width * s, h = img.size.height * s
        img.draw(in: CGRect(x: rect.midX - w/2, y: rect.midY - h/2, width: w, height: h))
    }

    private static func drawHeader(sender: String, avatar: UIImage?, mediaRect: CGRect, canvas: CGSize, ctx cg: CGContext) {
        let avatarSize = canvas.width * 0.11
        let pad = avatarSize * 0.09
        let senderFont = OverlayTheme.senderFont(size: avatarSize * 0.42)
        let textAttrs: [NSAttributedString.Key: Any] = [.font: senderFont, .foregroundColor: UIColor.white]
        let maxNameW = min(canvas.width * 0.55, 420)
        let nameSize = (sender as NSString).size(withAttributes: textAttrs)
        let nameW = min(nameSize.width, maxNameW)

        let pillH = avatarSize + pad * 2
        let pillW = pad + avatarSize + avatarSize * 0.22 + nameW + avatarSize * 0.38
        let pillX = mediaRect.minX + canvas.width * 0.014
        let pillY = mediaRect.minY - pillH * 0.55
        let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)

        // Pastille
        let pill = UIBezierPath(roundedRect: pillRect, cornerRadius: pillH / 2)
        OverlayTheme.pillBg.setFill(); pill.fill()
        OverlayTheme.pillBorder.setStroke(); pill.lineWidth = 1; pill.stroke()

        // Avatar + anneau vert
        let avRect = CGRect(x: pillRect.minX + pad, y: pillRect.minY + pad, width: avatarSize, height: avatarSize)
        OverlayTheme.avatarBg.setFill()
        UIBezierPath(ovalIn: avRect).fill()
        if let avatar {
            cg.saveGState()
            UIBezierPath(ovalIn: avRect).addClip()
            let s = max(avRect.width / avatar.size.width, avRect.height / avatar.size.height)
            let w = avatar.size.width * s, h = avatar.size.height * s
            avatar.draw(in: CGRect(x: avRect.midX - w/2, y: avRect.midY - h/2, width: w, height: h))
            cg.restoreGState()
        }
        let ring = UIBezierPath(ovalIn: avRect.insetBy(dx: OverlayTheme.greenRingWidth/2, dy: OverlayTheme.greenRingWidth/2))
        OverlayTheme.green.setStroke(); ring.lineWidth = OverlayTheme.greenRingWidth; ring.stroke()

        // Pseudo
        let nameRect = CGRect(x: avRect.maxX + avatarSize * 0.22,
                              y: pillRect.midY - nameSize.height / 2,
                              width: nameW, height: nameSize.height)
        (sender as NSString).draw(in: nameRect, withAttributes: textAttrs)
    }

    private static func drawCaption(_ text: String, mediaRect: CGRect, canvas: CGSize) {
        let fontSize = canvas.width * 0.072
        let font = OverlayTheme.captionFont(size: fontSize)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        let maxW = min(mediaRect.width - 24, min(canvas.width - 40, canvas.width * 0.92))

        // Mesure (max 3 lignes)
        let fill: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white, .paragraphStyle: para]
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: maxW, height: fontSize * 4.2),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: fill, context: nil)
        let textH = min(bounds.height, fontSize * 3.4)
        let rect = CGRect(x: (canvas.width - maxW)/2,
                          y: mediaRect.maxY - fontSize * 0.75,
                          width: maxW, height: textH)

        // Contour noir
        let strokeAttrs: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: para,
            .strokeColor: UIColor.black, .foregroundColor: UIColor.white,
            .strokeWidth: 11.0   // positif + foreground => dessine fond blanc et contour noir épais
        ]
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: strokeAttrs, context: nil)
        // Remplissage blanc par-dessus pour un intérieur net
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: fill, context: nil)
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
