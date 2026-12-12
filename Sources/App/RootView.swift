import SwiftUI

private extension Color {
    static let lcBg     = Color(red: 0x0B/255, green: 0x0C/255, blue: 0x10/255)
    static let lcCard   = Color(red: 0x15/255, green: 0x17/255, blue: 0x1E/255)
    static let lcGreen  = Color(OverlayTheme.green)
    static let lcBlue   = Color(red: 0x4F/255, green: 0x6B/255, blue: 0xFF/255)
    static let lcPurple = Color(red: 0x9A/255, green: 0x4B/255, blue: 0xFF/255)
}

private let lcBrand = LinearGradient(colors: [.lcBlue, .lcPurple], startPoint: .leading, endPoint: .trailing)

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color.lcBg.ignoresSafeArea()
            if model.active == nil {
                LinkView()
            } else {
                LiveView()
            }
        }
    }
}

// ───────────────────────── écran de liage ─────────────────────────

struct LinkView: View {
    @EnvironmentObject var model: AppModel
    @State private var pasted = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 24)
                Image(uiImage: UIImage(named: "Logo") ?? UIImage())
                    .resizable().scaledToFit().frame(width: 92, height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                Text("Livechat").font(.largeTitle.bold())
                Text("Reçois les livechats de ton serveur Discord, en fenêtre flottante par-dessus tes autres apps.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 28)

                VStack(alignment: .leading, spacing: 14) {
                    step("1.", "Dans Discord, tape **/link** et choisis tes serveurs.")
                    step("2.", "Copie le **lien** que le bot te donne.")
                    step("3.", "Reviens ici et colle-le ci-dessous.")
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.lcCard, in: RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 20)

                VStack(spacing: 10) {
                    TextField("Colle ton lien Livechat ici", text: $pasted, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1...3)
                        .padding(14)
                        .background(Color.lcCard, in: RoundedRectangle(cornerRadius: 14))

                    HStack(spacing: 10) {
                        Button {
                            if let s = UIPasteboard.general.string { pasted = s }
                        } label: {
                            Label("Coller", systemImage: "doc.on.clipboard")
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(Color.lcCard, in: RoundedRectangle(cornerRadius: 14))
                        }
                        Button {
                            model.handle(linkString: pasted)
                        } label: {
                            Text("Lier mon Livechat").bold()
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(lcBrand, in: RoundedRectangle(cornerRadius: 14))
                                .foregroundStyle(.white)
                        }
                        .disabled(pasted.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.horizontal, 20)

                if let e = model.linkError {
                    Text(e).foregroundStyle(.red).font(.callout)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                }

                Button {
                    if let url = URL(string: "discord://") { UIApplication.shared.open(url) }
                } label: {
                    Label("Ouvrir Discord", systemImage: "arrow.up.forward.app")
                }
                .padding(.top, 4)
                Spacer(minLength: 24)
            }
        }
    }

    private func step(_ n: String, _ md: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(n).foregroundStyle(Color.lcGreen).bold()
            Text(.init(md))
        }
    }
}

// ───────────────────────── écran « en écoute » ─────────────────────────

struct LiveView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            // En-tête
            HStack(spacing: 10) {
                Image(uiImage: UIImage(named: "Logo") ?? UIImage())
                    .resizable().scaledToFit().frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                Text("Livechat").font(.title2.bold())
                Spacer()
                Circle().fill(model.isLive ? Color.lcGreen : .gray).frame(width: 10, height: 10)
            }
            .padding(.horizontal, 20).padding(.top, 8)

            // Aperçu en direct (exactement ce que montre la fenêtre flottante)
            if let engine = model.engine {
                DisplayLayerView(engine: engine)
                    .aspectRatio(model.canvas.width / model.canvas.height, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .overlay {
                        // Quand la fenêtre flottante est ouverte, iOS met un message système
                        // (« This video is playing in picture in picture ») : on le cache.
                        if model.pipActive { PipActiveCard() }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.08)))
                    .padding(.horizontal, 20)
                    .layoutPriority(1)
            }

            Text(model.statusText).font(.callout).foregroundStyle(.secondary)

            // Bouton principal : reflète l'état RÉEL de la fenêtre flottante
            Button {
                model.pipActive ? model.stopPiP() : model.startPiP()
            } label: {
                Label(model.pipActive ? "Fenêtre flottante ouverte — fermer" : "Ouvrir la fenêtre flottante",
                      systemImage: model.pipActive ? "pip.exit" : "pip.enter")
                    .bold().frame(maxWidth: .infinity).padding(.vertical, 15)
                    .background(model.pipActive ? AnyShapeStyle(Color.lcCard) : AnyShapeStyle(lcBrand),
                                in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 20)

            HStack(spacing: 10) {
                Button { model.sendTest() } label: {
                    Label("Tester l'affichage", systemImage: "play.rectangle")
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(Color.lcCard, in: RoundedRectangle(cornerRadius: 14))
                }
                Button {
                    if let url = URL(string: "discord://") { UIApplication.shared.open(url) }
                } label: {
                    Label("Discord", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(Color.lcCard, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(.horizontal, 20)

            // Réglages de la fenêtre flottante
            VStack(alignment: .leading, spacing: 8) {
                Text("Fenêtre au repos").font(.caption).foregroundStyle(.secondary)
                Picker("Fenêtre au repos", selection: $model.idleStyle) {
                    ForEach(IdleStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle(isOn: $model.notifyEnabled) {
                    Text("Notification avec l'image à chaque livechat").font(.footnote)
                }
                Text("Astuce : glisse la fenêtre contre le bord de l'écran pour la ranger en languette ; la notification te prévient quand un média arrive.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)

            // Infos + diagnostic de réception
            VStack(alignment: .leading, spacing: 4) {
                if let info = model.infoText {
                    Text(info).font(.footnote).foregroundStyle(.primary)
                }
                let d = model.diag
                Text("Salons dump : \(d.dumpChannels) · messages lus : \(d.messagesRead) · livechats : \(d.livechatsSeen) · affichés : \(d.shown)")
                    .font(.caption2).foregroundStyle(.secondary)
                if d.notForMe + d.tooOld + d.noAttachment > 0 {
                    Text("Ignorés — pas pour toi : \(d.notForMe) · trop vieux : \(d.tooOld) · sans pièce jointe : \(d.noAttachment)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if d.emptyContent > 0 {
                    Text("⚠️ \(d.emptyContent) message(s) illisible(s) : active « Message Content Intent » du bot sur le portail Discord.")
                        .font(.caption2).foregroundStyle(.orange)
                }
                if let last = model.lastShown {
                    Text("Dernier livechat : \(last)").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)

            Button(role: .destructive) {
                if let a = model.active { model.unlink(a) }
            } label: {
                Text("Délier ce Livechat").font(.footnote)
            }
            .padding(.bottom, 8)
        }
    }
}


/// Carte affichée à la place de l'aperçu pendant que la fenêtre flottante est ouverte.
struct PipActiveCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.lcBlue.opacity(0.35), Color.lcPurple.opacity(0.25), Color.black],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Color.black.opacity(0.35)
            VStack(spacing: 14) {
                Image(uiImage: UIImage(named: "Logo") ?? UIImage())
                    .resizable().scaledToFit().frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .shadow(color: Color.lcPurple.opacity(0.6), radius: 18)
                HStack(spacing: 8) {
                    Circle().fill(Color.lcGreen).frame(width: 9, height: 9)
                    Text("Fenêtre flottante active").font(.headline)
                }
                Text("Les livechats s'affichent par-dessus tes autres apps.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 24)
                if let last = model.lastShown {
                    Text("Dernier : \(last)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
