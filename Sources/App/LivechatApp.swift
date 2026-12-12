import SwiftUI

@main
struct LivechatApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Color(OverlayTheme.green))
                .onAppear { model.startIfLinked() }
                .onOpenURL { url in model.handle(linkString: url.absoluteString) }
        }
    }
}
