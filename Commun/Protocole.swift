import Foundation

/// Format des messages entre l'iPhone et l'iPad, sur une connexion TCP :
/// [type : 1 octet][longueur : 4 octets, big-endian][contenu]
///
/// - type 1 (format) : [taille SPS : 2 octets][SPS][taille PPS : 2 octets][PPS]
/// - type 2 (image)  : [orientation : 1 octet][image clé : 1 octet][données H.264 au format AVCC]
/// - type 3 (écran, de l'iPad vers l'iPhone) : [largeur : 2 octets][hauteur : 2 octets] en pixels réels
enum Protocole {
    static let port: UInt16 = 7777
    static let serviceBonjour = "_icarpad._tcp"
    /// Adresse de l'iPhone quand l'iPad est connecté à son partage de connexion.
    static let adressePartageConnexion = "172.20.10.1"

    static let typeFormat: UInt8 = 1
    static let typeImage: UInt8 = 2
    static let typeEcran: UInt8 = 3
    static let tailleEntete = 5

    static func message(type: UInt8, contenu: Data) -> Data {
        var d = Data(capacity: contenu.count + tailleEntete)
        d.append(type)
        var longueur = UInt32(contenu.count).bigEndian
        withUnsafeBytes(of: &longueur) { d.append(contentsOf: $0) }
        d.append(contenu)
        return d
    }

    static func lireUInt32(_ d: Data, _ i: Int) -> Int {
        let b = [UInt8](d[d.startIndex + i ..< d.startIndex + i + 4])
        return Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
    }

    static func lireUInt16(_ d: Data, _ i: Int) -> Int {
        return Int(d[d.startIndex + i]) << 8 | Int(d[d.startIndex + i + 1])
    }
}
