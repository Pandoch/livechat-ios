import SwiftUI
import AVKit

/// Hôte UIKit pour l'AVSampleBufferDisplayLayer du moteur : l'aperçu en direct dans l'app,
/// et le point de départ de la PiP.
struct DisplayLayerView: UIViewRepresentable {
    let engine: PipEngine

    func makeUIView(context: Context) -> LayerHostView {
        let v = LayerHostView()
        v.backgroundColor = .black
        v.attach(engine.displayLayer)
        // La PiP ne peut s'initialiser qu'une fois le layer dans une fenêtre visible.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            engine.setupPiPIfPossible()
        }
        return v
    }

    func updateUIView(_ uiView: LayerHostView, context: Context) {}

    final class LayerHostView: UIView {
        private weak var hosted: CALayer?
        func attach(_ layer: CALayer) {
            hosted = layer
            layer.frame = bounds
            self.layer.addSublayer(layer)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds
        }
    }
}
