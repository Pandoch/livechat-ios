import UIKit

/// Couleurs et mesures de l'overlay, reprises au plus près de OverlayWindow.xaml.
enum OverlayTheme {
    // Couleurs
    static let green   = UIColor(red: 0.0,  green: 1.0,   blue: 70.0/255, alpha: 1.0)   // #00FF46 anneau / barre
    static let frameBg = UIColor(red: 0x10/255.0, green: 0x11/255.0, blue: 0x14/255.0, alpha: 1.0) // #101114
    static let pillBg  = UIColor(red: 0x10/255.0, green: 0x11/255.0, blue: 0x14/255.0, alpha: 0.90) // #E6101114
    static let pillBorder = OverlayTheme.green.withAlphaComponent(0.20)                 // #3300FF46
    static let avatarBg = UIColor(red: 0x1B/255.0, green: 0x1E/255.0, blue: 0x24/255.0, alpha: 1.0) // #1B1E24
    static let canvasBg = UIColor(red: 0x08/255.0, green: 0x09/255.0, blue: 0x0C/255.0, alpha: 1.0) // fond PiP

    // Dégradé du panneau audio (#2B2F7A → #16181F → #0F3A22)
    static let audioTop    = UIColor(red: 0x2B/255.0, green: 0x2F/255.0, blue: 0x7A/255.0, alpha: 1.0)
    static let audioMid    = UIColor(red: 0x16/255.0, green: 0x18/255.0, blue: 0x1F/255.0, alpha: 1.0)
    static let audioBottom = UIColor(red: 0x0F/255.0, green: 0x3A/255.0, blue: 0x22/255.0, alpha: 1.0)

    // Mesures (en points, sur un canevas dont la largeur sert de référence)
    static let mediaCornerRadius: CGFloat = 22
    static let progressHeight: CGFloat = 5
    static let greenRingWidth: CGFloat = 3

    /// Police « meme » : Impact si présente, sinon une grasse condensée de repli.
    static func captionFont(size: CGFloat) -> UIFont {
        if let f = UIFont(name: "Impact", size: size) { return f }
        if let f = UIFont(name: "HelveticaNeue-CondensedBlack", size: size) { return f }
        return UIFont.systemFont(ofSize: size, weight: .heavy)
    }

    static func senderFont(size: CGFloat) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: .semibold)
    }
}
