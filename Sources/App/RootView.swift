import SwiftUI

private extension Color {
    static let lcBg     = Color(red: 0x0B/255, green: 0x0C/255, blue: 0x10/255)
    static let lcCard   = Color(red: 0x15/255, green: 0x17/255, blue: 0x1E/255)
    static let lcGreen  = Color(OverlayTheme.green)
}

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
                                .background(Color.lcGreen, in: RoundedRectangle(cornerRadius: 14))
                                .foregroundStyle(.black)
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
        VStack(spacing: 18) {
            HStack {
                Image(uiImage: UIImage(named: "Logo") ?? UIImage())
                    .resizable().scaledToFit().frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("Livechat").font(.title2.bold())
                Spacer()
                Circle().fill(model.isLive ? Color.lcGreen : .gray).frame(width: 10, height: 10)
            }
            .padding(.horizontal, 20).padding(.top, 10)

            // Aperçu en direct (identique à ce qui s'affiche dans la fenêtre flottante)
            if let engine = model.engine {
                DisplayLayerView(engine: engine)
                    .aspectRatio(model.canvas.width / model.canvas.height, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.06)))
                    .padding(.horizontal, 20)
            }

            Text(model.statusText)
                .font(.callout).foregroundStyle(.secondary)

            Button {
                model.pipActive ? model.stopPiP() : model.startPiP()
            } label: {
                Label(model.pipActive ? "Fenêtre flottante active" : "Activer la fenêtre flottante",
                      systemImage: model.pipActive ? "pip.exit" : "pip.enter")
                    .bold().frame(maxWidth: .infinity).padding(.vertical, 15)
                    .background(model.pipActive ? Color.lcCard : Color.lcGreen,
                                in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(model.pipActive ? Color.white : Color.black)
            }
            .padding(.horizontal, 20)

            Text("Appuie, puis retourne à ton app ou ton écran d'accueil : les livechats apparaîtront dans une petite fenêtre par-dessus tout. Garde l'app Livechat ouverte en arrière-plan.")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 28)

            Spacer()

            HStack(spacing: 10) {
                Button {
                    if let url = URL(string: "discord://") { UIApplication.shared.open(url) }
                } label: {
                    Label("Discord", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Color.lcCard, in: RoundedRectangle(cornerRadius: 14))
                }
                Button(role: .destructive) {
                    if let a = model.active { model.unlink(a) }
                } label: {
                    Label("Délier", systemImage: "link.badge.minus")
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Color.lcCard, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
    }
}
