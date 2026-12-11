import Foundation

/// Type de média, déterminé à partir du mimetype et de l'extension (même logique que le PC).
enum MediaKind { case image, gif, video, audio }

/// Message "[LIVECHAT]" posté dans le salon #livechat-dump.
/// FORMAT STRICTEMENT IDENTIQUE à la version PC (port de LivechatMessage.cs) :
///
///   [LIVECHAT]
///   targets:everyone
///   sender:Pseudo
///   avatar:https://cdn…
///   texte:Légende
///   mimetype:video/mp4
///   has_bg:0|1
///   fullscreen:0|1
///   nopseudo:0|1
///   duration:10.00
///   cut_short:0|1
struct LivechatMessage {
    static let prefix = "[LIVECHAT]"
    static let defaultDuration = 10.0
    static let minDuration = 1.0
    static let maxDuration = 40.0

    var targets: [String] = ["everyone"]
    var sender: String = "Inconnu"
    var avatarUrl: String = ""
    var text: String = ""
    var mimeType: String = "application/octet-stream"
    var hasBackgroundAudio = false
    var fullscreen = false
    var noPseudo = false
    var duration = defaultDuration
    var cutShort = false

    static func clampDuration(_ value: Double?) -> Double {
        guard let v = value, !v.isNaN else { return defaultDuration }
        return min(max(v, minDuration), maxDuration)
    }

    /// Ce message est-il destiné à cet utilisateur ? (everyone ou mon User ID)
    func isFor(_ userId: String) -> Bool {
        targets.contains { $0.caseInsensitiveCompare("everyone") == .orderedSame || $0 == userId }
    }

    static func parse(_ content: String?) -> LivechatMessage? {
        guard let content, content.hasPrefix(prefix) else { return nil }

        var targets: [String] = []
        var sender = "Inconnu", avatar = "", text = "", mime = "application/octet-stream"
        var hasBg = false, fs = false, nop = false, cut = false
        var dur = defaultDuration

        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { continue }
            let key = String(line[..<colon])
            let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "targets":
                targets.append(contentsOf: val.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty })
            case "sender":   sender = val
            case "avatar":   avatar = val
            case "texte":    text = val
            case "mimetype": mime = val
            case "has_bg":   hasBg = (val == "1")
            case "fullscreen": fs = isTrue(val)
            case "nopseudo":   nop = isTrue(val)
            case "cut_short":  cut = isTrue(val)
            case "duration":
                if let d = Double(val) { dur = d }
            default: break
            }
        }

        // Les flags peuvent aussi être tapés dans le texte (!fullscreen, !nopseudo, !duree=N, !couper).
        let flags = DisplayFlags.extract(text)
        return LivechatMessage(
            targets: targets.isEmpty ? ["everyone"] : targets,
            sender: sender.trimmingCharacters(in: .whitespaces).isEmpty ? "Inconnu" : sender,
            avatarUrl: avatar,
            text: flags.cleanText,
            mimeType: mime,
            hasBackgroundAudio: hasBg,
            fullscreen: fs || flags.fullscreen,
            noPseudo: nop || flags.noPseudo,
            duration: clampDuration(flags.duration ?? dur),
            cutShort: cut || flags.cutShort)
    }

    /// Détermine le type de média (même table que le PC).
    static func detectKind(mimeType: String?, fileName: String?) -> MediaKind {
        let mime = (mimeType ?? "").lowercased()
        let ext = ((fileName ?? "") as NSString).pathExtension.lowercased()
        if mime.contains("audio") || ["mp3","wav","ogg","flac","m4a","aac","opus","wma"].contains(ext) { return .audio }
        if mime.contains("gif") || ext == "gif" { return .gif }
        if mime.contains("video") || ["mp4","avi","mov","mkv","webm","m4v","wmv"].contains(ext) { return .video }
        return .image
    }

    private static func isTrue(_ v: String) -> Bool { v == "1" || v == "true" || v == "yes" }
}

/// Flags d'affichage tapés dans le texte : !fullscreen, !nopseudo, !duree=N, !couper.
struct DisplayFlags {
    let cleanText: String
    let fullscreen: Bool
    let noPseudo: Bool
    let duration: Double?
    let cutShort: Bool

    static func extract(_ text: String?) -> DisplayFlags {
        var fs = false, nop = false, cut = false
        var dur: Double? = nil
        var kept: [String] = []
        for tok in (text ?? "").split(separator: " ", omittingEmptySubsequences: true) {
            let low = tok.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.;"))
            switch low {
            case "!fullscreen", "fullscreen": fs = true; continue
            case "!nopseudo", "nopseudo": nop = true; continue
            case "!couper", "couper", "!couper_court", "couper_court": cut = true; continue
            default: break
            }
            if let eq = low.firstIndex(of: "=") {
                let name = String(low[..<eq]).replacingOccurrences(of: "!", with: "")
                if name == "duree" || name == "duration" {
                    if let d = Double(low[low.index(after: eq)...]) { dur = d }
                    continue
                }
            }
            kept.append(String(tok))
        }
        return DisplayFlags(cleanText: kept.joined(separator: " ").trimmingCharacters(in: .whitespaces),
                            fullscreen: fs, noPseudo: nop, duration: dur, cutShort: cut)
    }
}

/// Outils Discord : horodatage d'un snowflake.
enum Snowflake {
    private static let discordEpochMs: Int64 = 1_420_070_400_000

    static func toDate(_ id: UInt64) -> Date {
        let ms = Int64(id >> 22) + discordEpochMs
        return Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }
}
