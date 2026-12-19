import SwiftUI
import AVFoundation
import Network

@main
struct RecepteurApp: App {
    @StateObject private var recepteur = Recepteur()

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color.black.ignoresSafeArea()
                VueVideo(recepteur: recepteur).ignoresSafeArea()
                if recepteur.aDejaRecu {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button(action: { recepteur.basculerCadrage?() }) {
                                Text(recepteur.libelleCadrage)
                                    .font(.headline).foregroundColor(.white)
                                    .padding(.horizontal, 16).padding(.vertical, 10)
                                    .background(Color.black.opacity(0.55)).cornerRadius(12)
                            }
                            .padding(16)
                        }
                    }
                }
                if !recepteur.recoitImages && recepteur.aDejaRecu {
                    // L'iPhone s'est mis en veille : on garde la dernière image à l'écran
                    VStack {
                        Text("iPhone en veille · l'image reprendra quand il se rallume")
                            .font(.headline).foregroundColor(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Color.black.opacity(0.7)).cornerRadius(14)
                            .padding(.top, 16)
                        Spacer()
                    }
                } else if !recepteur.recoitImages {
                    VStack(spacing: 14) {
                        Text("ICARPAD").font(.system(size: 54, weight: .bold))
                        Text(recepteur.etat).font(.title3).foregroundColor(.gray)
                        Text("Sur l'iPhone : partage de connexion activé, puis ICARPAD Envoi › bouton rond › Commencer la diffusion.\nImage dans le mauvais sens : touche deux fois l'écran pour la tourner.\nBouton en bas à droite : image entière, équilibré ou plein écran. Tu peux aussi pincer pour régler entre les deux.")
                            .font(.body).foregroundColor(.gray).multilineTextAlignment(.center)
                            .frame(maxWidth: 520)
                    }
                    .foregroundColor(.white)
                }
            }
            .statusBar(hidden: true)
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = true   // l'écran reste allumé
                recepteur.demarrer()
            }
        }
    }
}

// MARK: - Réception réseau et décodage

final class Recepteur: ObservableObject {
    @Published var etat = "Recherche de l'iPhone…"
    @Published var recoitImages = false
    @Published var aDejaRecu = false   // au moins une image reçue depuis la connexion

    let affichage = AVSampleBufferDisplayLayer()
    var surOrientation: ((UInt8) -> Void)?
    var surTailleVideo: ((CGSize) -> Void)?
    var basculerCadrage: (() -> Void)?
    @Published var libelleCadrage = "Équilibré"

    private let file = DispatchQueue(label: "icarpad.reception")
    private var connexion: NWConnection?
    private var navigateur: NWBrowser?
    private var format: CMVideoFormatDescription?
    private var orientation: UInt8 = 0
    private var derniereImage = Date.distantPast
    private var lance = false

    init() {
        affichage.videoGravity = .resizeAspect
        affichage.contentsScale = UIScreen.main.scale
        affichage.backgroundColor = UIColor.black.cgColor
    }

    func demarrer() {
        guard !lance else { return }
        lance = true

        // 1) À la maison : l'iPhone s'annonce par Bonjour sur le Wi-Fi
        let navigateur = NWBrowser(for: .bonjour(type: Protocole.serviceBonjour, domain: nil), using: .tcp)
        navigateur.browseResultsChangedHandler = { [weak self] resultats, _ in
            guard let self = self, self.connexion == nil, let r = resultats.first else { return }
            self.connecter(r.endpoint)
        }
        navigateur.start(queue: file)
        self.navigateur = navigateur

        // 2) En voiture : l'iPhone est toujours à 172.20.10.1 sur son partage de connexion
        essayerPartageConnexion()

        // Surveillance : si plus aucune image pendant 4 s, on considère la diffusion arrêtée
        file.async { self.surveiller() }
    }

    private func essayerPartageConnexion() {
        file.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self else { return }
            if self.connexion == nil {
                self.connecter(.hostPort(host: NWEndpoint.Host(Protocole.adressePartageConnexion),
                                         port: NWEndpoint.Port(rawValue: Protocole.port)!))
            }
            self.essayerPartageConnexion()
        }
    }

    private func surveiller() {
        let actif = Date().timeIntervalSince(derniereImage) < 4
        DispatchQueue.main.async {
            if self.recoitImages != actif { self.recoitImages = actif }
            if actif && !self.aDejaRecu { self.aDejaRecu = true }
            if self.connexion == nil && self.aDejaRecu { self.aDejaRecu = false }
            if !actif && self.connexion != nil && self.etat != "iPhone trouvé · en attente de la diffusion" {
                self.etat = "iPhone trouvé · en attente de la diffusion"
            }
        }
        file.asyncAfter(deadline: .now() + 1) { [weak self] in self?.surveiller() }
    }

    private func connecter(_ cible: NWEndpoint) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 3
        let c = NWConnection(to: cible, using: NWParameters(tls: nil, tcp: tcp))
        connexion = c
        c.stateUpdateHandler = { [weak self, weak c] etat in
            guard let self = self, let c = c else { return }
            switch etat {
            case .ready:
                self.majEtat("iPhone trouvé · en attente de la diffusion")
                self.envoyerTailleEcran(c)
                self.lireEntete(c)
            case .failed, .cancelled, .waiting:
                c.cancel()
                if self.connexion === c {
                    self.connexion = nil
                    self.format = nil
                    self.majEtat("Recherche de l'iPhone…")
                }
            default: break
            }
        }
        c.start(queue: file)
    }

    /// Donne à l'iPhone la taille réelle de l'écran de l'iPad (2048 × 1536 sur un iPad mini 4),
    /// pour qu'il envoie l'image directement à la bonne résolution.
    private func envoyerTailleEcran(_ c: NWConnection) {
        let taille = UIScreen.main.nativeBounds.size
        let l = Int(taille.width), h = Int(taille.height)
        let contenu = Data([UInt8(l >> 8), UInt8(l & 0xFF), UInt8(h >> 8), UInt8(h & 0xFF)])
        c.send(content: Protocole.message(type: Protocole.typeEcran, contenu: contenu), completion: .contentProcessed { _ in })
    }

    private func majEtat(_ texte: String) {
        DispatchQueue.main.async { self.etat = texte }
    }

    private func lireEntete(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: Protocole.tailleEntete, maximumLength: Protocole.tailleEntete) { [weak self] donnees, _, fini, erreur in
            guard let self = self else { return }
            guard erreur == nil, !fini, let d = donnees, d.count == Protocole.tailleEntete else { c.cancel(); return }
            let type = d[d.startIndex]
            let longueur = Protocole.lireUInt32(d, 1)
            guard longueur > 0, longueur < 20_000_000 else { c.cancel(); return }
            c.receive(minimumIncompleteLength: longueur, maximumLength: longueur) { contenu, _, fini2, erreur2 in
                guard erreur2 == nil, let contenu = contenu, contenu.count == longueur else { c.cancel(); return }
                self.traiter(type: type, contenu: contenu)
                if !fini2 { self.lireEntete(c) } else { c.cancel() }
            }
        }
    }

    private func traiter(type: UInt8, contenu: Data) {
        switch type {
        case Protocole.typeFormat:
            let tailleSPS = Protocole.lireUInt16(contenu, 0)
            let sps = [UInt8](contenu[contenu.startIndex + 2 ..< contenu.startIndex + 2 + tailleSPS])
            let debutPPS = 2 + tailleSPS
            let taillePPS = Protocole.lireUInt16(contenu, debutPPS)
            let pps = [UInt8](contenu[contenu.startIndex + debutPPS + 2 ..< contenu.startIndex + debutPPS + 2 + taillePPS])
            var nouveau: CMVideoFormatDescription?
            sps.withUnsafeBufferPointer { s in
                pps.withUnsafeBufferPointer { p in
                    let pointeurs = [s.baseAddress!, p.baseAddress!]
                    let tailles = [sps.count, pps.count]
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                        parameterSetCount: 2, parameterSetPointers: pointeurs, parameterSetSizes: tailles,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &nouveau)
                }
            }
            format = nouveau
            if let f = nouveau {
                let d = CMVideoFormatDescriptionGetDimensions(f)
                let taille = CGSize(width: CGFloat(d.width), height: CGFloat(d.height))
                DispatchQueue.main.async { self.surTailleVideo?(taille) }
            }

        case Protocole.typeImage:
            guard let format = format, contenu.count > 2 else { return }
            let o = contenu[contenu.startIndex]
            if o != orientation {
                orientation = o
                DispatchQueue.main.async { self.surOrientation?(o) }
            }
            let video = contenu.dropFirst(2)
            afficher(Data(video), format: format)

        default: break
        }
    }

    private func afficher(_ video: Data, format: CMVideoFormatDescription) {
        var bloc: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                blockLength: video.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: video.count, flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &bloc) == noErr, let bloc = bloc else { return }
        video.withUnsafeBytes { octets in
            _ = CMBlockBufferReplaceDataBytes(with: octets.baseAddress!, blockBuffer: bloc,
                                              offsetIntoDestination: 0, dataLength: video.count)
        }

        var echantillon: CMSampleBuffer?
        var taille = video.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: bloc, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                sampleSizeEntryCount: 1, sampleSizeArray: &taille, sampleBufferOut: &echantillon) == noErr,
              let echantillon = echantillon else { return }
        if let pieces = CMSampleBufferGetSampleAttachmentsArray(echantillon, createIfNecessary: true),
           CFArrayGetCount(pieces) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(pieces, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }

        derniereImage = Date()
        DispatchQueue.main.async {
            if self.affichage.status == .failed { self.affichage.flush() }
            self.affichage.enqueue(echantillon)
        }
    }
}

// MARK: - Vue qui affiche la vidéo, tournée selon l'orientation de l'iPhone

struct VueVideo: UIViewRepresentable {
    let recepteur: Recepteur

    func makeUIView(context: Context) -> VueCalque {
        let vue = VueCalque()
        vue.backgroundColor = .black
        vue.clipsToBounds = true
        vue.calque = recepteur.affichage
        vue.layer.addSublayer(recepteur.affichage)
        recepteur.surTailleVideo = { [weak vue] t in
            vue?.tailleVideo = t
            vue?.setNeedsLayout()
        }
        recepteur.basculerCadrage = { [weak vue, weak recepteur] in
            guard let vue = vue else { return }
            recepteur?.libelleCadrage = vue.basculerCadrage()
        }
        vue.surChangementZoom = { [weak recepteur] libelle in
            DispatchQueue.main.async {
                if let r = recepteur, r.libelleCadrage != libelle { r.libelleCadrage = libelle }
            }
        }
        recepteur.surOrientation = { [weak vue] o in
            vue?.orientation = o
            vue?.setNeedsLayout()
        }
        return vue
    }

    func updateUIView(_ uiView: VueCalque, context: Context) {}
}

final class VueCalque: UIView {
    var calque: AVSampleBufferDisplayLayer?
    /// Valeur CGImagePropertyOrientation envoyée par ReplayKit (1 = droit, 3 = retourné, 6 / 8 = couché)
    var orientation: UInt8 = 1
    /// Quarts de tour ajoutés à la main (double toucher sur l'écran), gardés en mémoire
    private var correction = UserDefaults.standard.integer(forKey: "correctionRotation")

    override init(frame: CGRect) {
        super.init(frame: frame)
        let double = UITapGestureRecognizer(target: self, action: #selector(tournerDUnQuart))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pincer(_:))))
    }

    /// Zoom réglé en pinçant l'écran : 1 = image entière, plus grand = image agrandie, bords coupés.
    /// Le réglage est retenu d'une fois sur l'autre.
    private var zoom: CGFloat = {
        let z = CGFloat(UserDefaults.standard.double(forKey: "zoomImage"))
        return z >= 1 ? z : 1
    }()
    private var zoomAuDebut: CGFloat = 1

    @objc private func pincer(_ geste: UIPinchGestureRecognizer) {
        switch geste.state {
        case .began:
            zoomAuDebut = zoom
        case .changed:
            zoom = max(1, zoomAuDebut * geste.scale)   // limité au plein écran dans layoutSubviews
            setNeedsLayout()
            layoutIfNeeded()
        case .ended, .cancelled:
            UserDefaults.standard.set(Double(zoom), forKey: "zoomImage")
        default: break
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func tournerDUnQuart() {
        correction = (correction + 1) % 4
        UserDefaults.standard.set(correction, forKey: "correctionRotation")
        setNeedsLayout()
    }

    /// Taille de l'image reçue (en pixels, avant rotation)
    var tailleVideo: CGSize = .zero
    var surChangementZoom: ((String) -> Void)?
    private var zoomPleinEcran: CGFloat = 1

    /// Bouton : Image entière → Équilibré → Plein écran → Image entière…
    /// « Équilibré » partage la différence : un peu de bandes noires, un peu de bords coupés.
    /// Renvoie le nom du mode suivant, affiché sur le bouton.
    func basculerCadrage() -> String {
        let equilibre = sqrt(zoomPleinEcran)
        if zoom < equilibre - 0.01 { zoom = equilibre }
        else if zoom < zoomPleinEcran - 0.01 { zoom = zoomPleinEcran }
        else { zoom = 1 }
        UserDefaults.standard.set(Double(zoom), forKey: "zoomImage")
        setNeedsLayout()
        return nomModeSuivant()
    }

    func nomModeSuivant() -> String {
        let equilibre = sqrt(zoomPleinEcran)
        if zoomPleinEcran <= 1.01 { return "Image entière" }
        if zoom < equilibre - 0.01 { return "Équilibré" }
        if zoom < zoomPleinEcran - 0.01 { return "Plein écran" }
        return "Image entière"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let calque = calque else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Quarts de tour (sens horaire) pour remettre l'image droite
        var quarts: Int
        switch orientation {
        case 6: quarts = 3   // iPhone couché : image à tourner d'un quart de tour vers la gauche
        case 8: quarts = 1   // iPhone couché dans l'autre sens : un quart de tour vers la droite
        case 3: quarts = 2
        default: quarts = 0
        }
        quarts = (quarts + correction) % 4
        let couche = quarts % 2 == 1
        // Zone disponible, vue dans le sens de l'image
        let zone = couche ? CGSize(width: bounds.height, height: bounds.width) : bounds.size

        // Zoom qui remplit tout l'écran sans déformation (calculé avec la vraie taille de l'image)
        if tailleVideo.width > 0, tailleVideo.height > 0, zone.width > 0, zone.height > 0 {
            let rapport = tailleVideo.width / tailleVideo.height
            let largeurEntiere = min(zone.width, zone.height * rapport)
            let hauteurEntiere = largeurEntiere / rapport
            zoomPleinEcran = max(zone.width / largeurEntiere, zone.height / hauteurEntiere)
        }
        zoom = min(max(zoom, 1), max(zoomPleinEcran, 1))
        surChangementZoom?(nomModeSuivant())

        // On agrandit le calque lui-même (l'image reste nette) ; ce qui dépasse de l'écran est masqué
        calque.setAffineTransform(.identity)
        calque.bounds = CGRect(x: 0, y: 0, width: zone.width * zoom, height: zone.height * zoom)
        calque.position = CGPoint(x: bounds.midX, y: bounds.midY)
        calque.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(quarts) * .pi / 2))
        CATransaction.commit()
    }
}
