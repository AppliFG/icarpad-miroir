import ReplayKit
import VideoToolbox
import Network

/// Point d'entrée de la diffusion : iOS appelle cette classe pour chaque image de l'écran.
/// L'extension est limitée à environ 50 Mo de mémoire : on encode tout de suite en H.264
/// et on jette les images quand le réseau ne suit pas.
class SampleHandler: RPBroadcastSampleHandler {

    private let file = DispatchQueue(label: "icarpad.diffusion")
    private var serveur: Serveur?
    private var encodeur: Encodeur?
    private var derniereImage = CFAbsoluteTimeGetCurrent()
    private let intervalle = 1.0 / 30.0   // 30 images par seconde suffisent pour un GPS

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let encodeur = Encodeur()
        let serveur = Serveur(file: file)
        serveur.surNouveauClient = { [weak encodeur] in encodeur?.demanderImageCle() }
        serveur.surTailleEcran = { [weak encodeur] cote in encodeur?.ajusterTaille(coteMax: cote) }
        encodeur.surMessage = { [weak serveur] message, estCle in serveur?.envoyer(message, estImageCle: estCle) }
        self.encodeur = encodeur
        self.serveur = serveur
        serveur.demarrer()
    }

    // Écran de l'iPhone éteint puis rallumé : on repart d'une image complète
    override func broadcastResumed() {
        encodeur?.demanderImageCle()
    }

    override func broadcastFinished() {
        serveur?.arreter()
        encodeur?.arreter()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let encodeur = encodeur, let serveur = serveur else { return }
        guard serveur.aUnClient else { return }   // personne ne regarde : on n'encode rien

        let maintenant = CFAbsoluteTimeGetCurrent()
        if maintenant - derniereImage < intervalle { return }
        derniereImage = maintenant

        var orientation: UInt8 = 1
        if let o = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber {
            orientation = o.uint8Value
        }
        encodeur.encoder(sampleBuffer, orientation: orientation)
    }
}

// MARK: - Encodage H.264

final class Encodeur {
    var surMessage: ((Data, Bool) -> Void)?

    private var session: VTCompressionSession?
    private var largeurSource = 0, hauteurSource = 0
    private var forcerImageCle = true
    private let verrou = NSLock()

    /// Plus grand côté de l'image envoyée, en pixels. Réglé sur l'écran de l'iPad dès qu'il se connecte
    /// (2048 pour un iPad mini 4) : l'image arrive à la résolution exacte de l'iPad, sans agrandissement flou.
    private var tailleMax = 2048

    func ajusterTaille(coteMax: Int) {
        let nouvelle = min(2560, max(960, coteMax))
        verrou.lock()
        let change = nouvelle != tailleMax
        tailleMax = nouvelle
        if change { largeurSource = 0 }   // la session sera recréée à la prochaine image
        verrou.unlock()
    }

    func demanderImageCle() {
        verrou.lock(); forcerImageCle = true; verrou.unlock()
    }

    func arreter() {
        if let s = session {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
        session = nil
    }

    func encoder(_ sampleBuffer: CMSampleBuffer, orientation: UInt8) {
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let l = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        verrou.lock(); let aRecreer = session == nil || l != largeurSource || h != hauteurSource; verrou.unlock()
        if aRecreer {
            creerSession(largeur: l, hauteur: h)
        }
        guard let session = session else { return }

        verrou.lock(); let cle = forcerImageCle; forcerImageCle = false; verrou.unlock()
        let options: CFDictionary? = cle ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil

        VTCompressionSessionEncodeFrame(session,
                                        imageBuffer: image,
                                        presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                                        duration: .invalid,
                                        frameProperties: options,
                                        infoFlagsOut: nil) { [weak self] status, _, sortie in
            guard status == noErr, let sortie = sortie else { return }
            self?.emettre(sortie, orientation: orientation)
        }
    }

    private func creerSession(largeur: Int, hauteur: Int) {
        arreter()
        largeurSource = largeur; hauteurSource = hauteur

        // Réduction de la taille en gardant les proportions (dimensions paires pour H.264)
        let echelle = min(1.0, Double(tailleMax) / Double(max(largeur, hauteur)))
        let l = Int(Double(largeur) * echelle) & ~1
        let h = Int(Double(hauteur) * echelle) & ~1

        var s: VTCompressionSession?
        let statut = VTCompressionSessionCreate(allocator: nil, width: Int32(l), height: Int32(h),
                                                codecType: kCMVideoCodecType_H264,
                                                encoderSpecification: nil, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil,
                                                refcon: nil, compressionSessionOut: &s)
        guard statut == noErr, let session = s else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        // Débit proportionnel au nombre de pixels : environ 6 Mbit/s pour 2048 × 942
        let debit = min(10_000_000, max(3_000_000, l * h * 3))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: debit as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 60 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 30 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(session)
        self.session = session
        forcerImageCle = true
    }

    private func emettre(_ sortie: CMSampleBuffer, orientation: UInt8) {
        // Une image clé n'a pas l'attribut « NotSync »
        var estCle = true
        if let pieces = CMSampleBufferGetSampleAttachmentsArray(sortie, createIfNecessary: false) as? [[CFString: Any]],
           let premiere = pieces.first, let pasCle = premiere[kCMSampleAttachmentKey_NotSync] as? Bool {
            estCle = !pasCle
        }

        // Avant chaque image clé, on renvoie les paramètres (SPS/PPS) : l'iPad peut se connecter à tout moment
        if estCle, let format = CMSampleBufferGetFormatDescription(sortie) {
            var contenu = Data()
            for i in 0..<2 {
                var pointeur: UnsafePointer<UInt8>?
                var taille = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i,
                        parameterSetPointerOut: &pointeur, parameterSetSizeOut: &taille,
                        parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                      let p = pointeur else { return }
                contenu.append(UInt8(taille >> 8)); contenu.append(UInt8(taille & 0xFF))
                contenu.append(p, count: taille)
            }
            surMessage?(Protocole.message(type: Protocole.typeFormat, contenu: contenu), true)
        }

        guard let bloc = CMSampleBufferGetDataBuffer(sortie) else { return }
        var longueur = 0
        var pointeur: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(bloc, atOffset: 0, lengthAtOffsetOut: nil,
                                          totalLengthOut: &longueur, dataPointerOut: &pointeur) == noErr,
              let p = pointeur else { return }

        var contenu = Data(capacity: longueur + 2)
        contenu.append(orientation)
        contenu.append(estCle ? 1 : 0)
        p.withMemoryRebound(to: UInt8.self, capacity: longueur) { contenu.append($0, count: longueur) }
        surMessage?(Protocole.message(type: Protocole.typeImage, contenu: contenu), estCle)
    }
}

// MARK: - Serveur réseau

/// L'iPhone attend la connexion de l'iPad sur le port 7777.
/// En voiture, l'iPad est sur le partage de connexion et trouve l'iPhone à 172.20.10.1.
/// À la maison, sur le même Wi-Fi, l'iPad le trouve par Bonjour.
final class Serveur {
    var surNouveauClient: (() -> Void)?
    var surTailleEcran: ((Int) -> Void)?

    private let file: DispatchQueue
    private var ecouteur: NWListener?
    private var client: NWConnection?
    private var enAttente = 0          // messages envoyés mais pas encore partis
    private var attendreImageCle = false
    private let verrou = NSLock()
    private var _aUnClient = false

    var aUnClient: Bool { verrou.lock(); defer { verrou.unlock() }; return _aUnClient }

    init(file: DispatchQueue) { self.file = file }

    func demarrer() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parametres = NWParameters(tls: nil, tcp: tcp)
        parametres.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: Protocole.port),
              let ecouteur = try? NWListener(using: parametres, on: port) else { return }
        ecouteur.service = NWListener.Service(name: "ICARPAD", type: Protocole.serviceBonjour)
        ecouteur.newConnectionHandler = { [weak self] connexion in self?.accepter(connexion) }
        ecouteur.stateUpdateHandler = { [weak self] etat in
            if case .failed = etat { self?.file.asyncAfter(deadline: .now() + 2) { self?.redemarrer() } }
        }
        ecouteur.start(queue: file)
        self.ecouteur = ecouteur
    }

    private func redemarrer() {
        ecouteur?.cancel(); ecouteur = nil
        demarrer()
    }

    func arreter() {
        ecouteur?.cancel()
        client?.cancel()
    }

    private func accepter(_ connexion: NWConnection) {
        client?.cancel()                 // un seul iPad à la fois : le dernier arrivé gagne
        client = connexion
        enAttente = 0
        connexion.stateUpdateHandler = { [weak self, weak connexion] etat in
            guard let self = self else { return }
            switch etat {
            case .ready:
                self.changerClient(true)
                self.surNouveauClient?()
                if let c = connexion { self.lire(c) }
            case .failed, .cancelled:
                if self.client === connexion { self.client = nil; self.changerClient(false) }
            default: break
            }
        }
        connexion.start(queue: file)
    }

    /// Messages envoyés par l'iPad (pour l'instant : la taille de son écran)
    private func lire(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: Protocole.tailleEntete, maximumLength: Protocole.tailleEntete) { [weak self] d, _, fini, erreur in
            guard let self = self, erreur == nil, !fini, let d = d, d.count == Protocole.tailleEntete else { return }
            let type = d[d.startIndex]
            let longueur = Protocole.lireUInt32(d, 1)
            guard longueur > 0, longueur < 1024 else { c.cancel(); return }
            c.receive(minimumIncompleteLength: longueur, maximumLength: longueur) { contenu, _, fini2, erreur2 in
                guard erreur2 == nil, let contenu = contenu, contenu.count == longueur else { return }
                if type == Protocole.typeEcran, longueur >= 4 {
                    let l = Protocole.lireUInt16(contenu, 0), h = Protocole.lireUInt16(contenu, 2)
                    self.surTailleEcran?(max(l, h))
                    self.surNouveauClient?()
                }
                if !fini2 { self.lire(c) }
            }
        }
    }

    private func changerClient(_ v: Bool) { verrou.lock(); _aUnClient = v; verrou.unlock() }

    func envoyer(_ message: Data, estImageCle: Bool) {
        file.async {
            guard let client = self.client else { return }
            // Réseau saturé : on saute les images jusqu'à la prochaine image clé
            if self.enAttente > 6 && !self.attendreImageCle {
                self.attendreImageCle = true
                self.surNouveauClient?()   // demande une image clé pour repartir proprement
            }
            if self.attendreImageCle && !estImageCle { return }
            if estImageCle { self.attendreImageCle = false }

            self.enAttente += 1
            client.send(content: message, completion: .contentProcessed { [weak self] erreur in
                guard let self = self else { return }
                self.enAttente -= 1
                if erreur != nil { client.cancel() }
            })
        }
    }
}
