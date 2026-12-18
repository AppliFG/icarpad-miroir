import SwiftUI
import ReplayKit

@main
struct EmetteurApp: App {
    var body: some Scene {
        WindowGroup { EcranEmetteur() }
    }
}

struct EcranEmetteur: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("ICARPAD Envoi").font(.largeTitle.bold())
            Text("Envoie l'écran de l'iPhone sur l'iPad.").foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                Text("1. Active le partage de connexion de l'iPhone.")
                Text("2. Sur l'iPad : Wi-Fi activé, connecté à l'iPhone, puis ouvre ICARPAD.")
                Text("3. Touche le bouton rond ci-dessous, puis « Commencer la diffusion ».")
                Text("Pour arrêter : touche la pastille rouge en haut de l'écran.")
                    .foregroundColor(.secondary)
            }
            .font(.body)

            HStack {
                Spacer()
                BoutonDiffusion().frame(width: 90, height: 90)
                Spacer()
            }
            .padding(.top, 20)

            Spacer()
            Text("À la maison, l'iPhone et l'iPad peuvent aussi être sur le même Wi-Fi.")
                .font(.footnote).foregroundColor(.secondary)
        }
        .padding(24)
    }
}

/// Le bouton système d'Apple qui lance la diffusion de l'écran vers notre extension.
struct BoutonDiffusion: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let bouton = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 90, height: 90))
        bouton.showsMicrophoneButton = false
        bouton.preferredExtension = identifiantExtension()
        return bouton
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}

    /// L'identifiant change quand Sideloadly re-signe l'appli : on le lit dans l'extension embarquée.
    private func identifiantExtension() -> String? {
        guard let dossier = Bundle.main.builtInPlugInsURL,
              let contenu = try? FileManager.default.contentsOfDirectory(at: dossier, includingPropertiesForKeys: nil),
              let appex = contenu.first(where: { $0.pathExtension == "appex" }) else { return nil }
        return Bundle(url: appex)?.bundleIdentifier
    }
}
