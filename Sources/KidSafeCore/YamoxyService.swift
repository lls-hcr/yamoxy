import Foundation

/// Service système de Yamoxy (0.10) : un seul Privoxy pour tout le Mac, lancé par macOS au démarrage,
/// avec ses réglages dans `/Library/Application Support/Yamoxy`, hors de portée des comptes standard.
public enum YamoxyService {
    public static let label = "app.kidsafe.KidSafe.service"
    public static let plistName = "\(label).plist"
    public static let systemDir = URL(fileURLWithPath: "/Library/Application Support/\(Brand.name)", isDirectory: true)
    /// Utilisateur sans droits sous lequel tourne Privoxy.
    public static let privoxyUser = "nobody"

    /// Dossier du service (`KIDSAFE_SERVICE_DIR` pour les tests, sinon le dossier système).
    public static var supportDir: URL {
        ProcessInfo.processInfo.environment["KIDSAFE_SERVICE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? systemDir
    }
    public static func profilesFile(in dir: URL = supportDir) -> URL { dir.appendingPathComponent("profiles.json") }
    public static func statusFile(in dir: URL = supportDir) -> URL { dir.appendingPathComponent("service-status.json") }
    /// Signal du système (notify) que le service envoie quand un site vient d'être bloqué : les apps ouvertes
    /// demandent alors tout de suite s'il y a une fenêtre « site bloqué » à montrer, sans attendre leur
    /// minuterie. Il ne transporte rien : ni le site, ni le compte. Un service de test a son propre nom.
    public static var blockSignal: String {
        ProcessInfo.processInfo.environment["KIDSAFE_SERVICE_DIR"] == nil ? "\(label).block" : "\(label).block.test"
    }

    /// Suite des comptes passés à l'écran (voir `ScreenTimeline`) : lisible par root seulement.
    public static func timelineFile(in dir: URL = supportDir) -> URL { dir.appendingPathComponent("screen-timeline.json") }

    /// Compte auquel chaque site bloqué est rattaché (voir `BlockOwners`) : lisible par root seulement.
    public static func blockOwnersFile(in dir: URL = supportDir) -> URL { dir.appendingPathComponent("block-owners.json") }

    /// Blocages venus d'une session en arrière-plan (voir `BackgroundBlocks`) : lisible par root seulement.
    public static func backgroundBlocksFile(in dir: URL = supportDir) -> URL { dir.appendingPathComponent("background-blocks.json") }

    /// État publié par le service, lisible par tous les comptes (il ne contient aucun secret).
    public struct Status: Codable, Sendable, Equatable {
        public var version: String
        public var pid: Int32
        public var startedAt: Date
        public var updatedAt: Date
        public var port: Int
        public var privoxyListening: Bool
        public var privoxyRestarts: Int
        public var profileName: String
        public var filteringEnabled: Bool
        public var listsAppliedAt: Date?
        public var takesOverSystemProxy: Bool
        /// Le compte affiché à l'écran n'est pas filtré, par choix du parent : Privoxy transmet tout (nil : non).
        public var screenAccountUnfiltered: Bool?
        public var systemProxyOK: Bool
        public var lastError: String?
        /// Fin de la pause en cours (filtrage désactivé pour une durée) ; nil hors pause.
        public var pausedUntil: Date?
        /// Réseaux sociaux bloqués en ce moment (identifiants).
        public var blockedServices: [String] = []
        /// La règle « Firefox utilise le proxy du Mac » est-elle en place ?
        public var firefoxLocked = false
        /// Une mise à jour des listes est en cours.
        public var applyingLists = false
        /// Le proxy est enregistré sur tous les réseaux du Mac, mais macOS ne l'applique pas (VPN qui prend
        /// tout le trafic, configuration réseau temporaire). Facultatif : absent des services plus anciens.
        public var proxyNotApplied: Bool?
        /// Le service est en veille : son app a été supprimée sans désinstallation (ou mise à la corbeille). Il ne
        /// filtre rien et ne gère plus le proxy du Mac. Facultatif : absent des services plus anciens.
        public var standby: Bool?

        public init(version: String, pid: Int32, startedAt: Date, updatedAt: Date, port: Int, privoxyListening: Bool,
                    privoxyRestarts: Int, profileName: String, filteringEnabled: Bool, listsAppliedAt: Date?,
                    takesOverSystemProxy: Bool, systemProxyOK: Bool, lastError: String?) {
            self.version = version; self.pid = pid; self.startedAt = startedAt; self.updatedAt = updatedAt
            self.port = port; self.privoxyListening = privoxyListening; self.privoxyRestarts = privoxyRestarts
            self.profileName = profileName; self.filteringEnabled = filteringEnabled; self.listsAppliedAt = listsAppliedAt
            self.takesOverSystemProxy = takesOverSystemProxy; self.systemProxyOK = systemProxyOK; self.lastError = lastError
        }
    }

    public static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }
    public static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    public static func write(_ status: Status, in dir: URL = supportDir) throws {
        let url = statusFile(in: dir)
        try encoder.encode(status).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }

    public static func readStatus(in dir: URL = supportDir) -> Status? {
        (try? Data(contentsOf: statusFile(in: dir))).flatMap { try? decoder.decode(Status.self, from: $0) }
    }
}

// MARK: - XPC

/// Transport entre l'app et le service : une demande (`ServiceRequest` en JSON), une réponse (`ServiceReply`).
@objc public protocol YamoxyServiceXPC {
    func send(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
}

extension YamoxyService {
    /// Équipe Developer ID qui signe Yamoxy.
    public static let teamID = "SQMFQLF33A"
    /// Exigence de signature vérifiée par macOS des deux côtés de la connexion : un programme signé avec
    /// le Developer ID de l'équipe de Yamoxy. Un programme non signé, ou signé par quelqu'un d'autre, est refusé.
    public static let signingRequirement =
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        + " and certificate leaf[subject.OU] = \"\(teamID)\""
}

/// Connexion au service système. Une instance = une connexion = un déverrouillage (5 minutes) qui lui est propre.
public final class ServiceClient: @unchecked Sendable {
    public enum Failure: Error, Equatable {
        /// Service absent, pas encore approuvé, ou programme appelant refusé (signature).
        case unreachable(String)
        case timeout
        case badReply
    }

    private let connection: NSXPCConnection

    public init() {
        connection = NSXPCConnection(machServiceName: YamoxyService.label, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: YamoxyServiceXPC.self)
        connection.setCodeSigningRequirement(YamoxyService.signingRequirement)
        connection.resume()
    }

    deinit { connection.invalidate() }

    public func invalidate() { connection.invalidate() }

    /// Envoie une demande et attend la réponse (à ne pas appeler depuis le fil principal d'une app).
    public func send(_ request: ServiceRequest, timeout: TimeInterval = 10) -> Result<ServiceReply, Failure> {
        guard let data = try? ServiceReply.encoder.encode(request) else { return .failure(.badReply) }
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            box.set(.failure(.unreachable(error.localizedDescription)))
            done.signal()
        } as? YamoxyServiceXPC
        guard let proxy else { return .failure(.unreachable("proxy")) }
        proxy.send(data) { answer in
            if let reply = try? ServiceReply.decoder.decode(ServiceReply.self, from: answer) {
                box.set(.success(reply))
            } else {
                box.set(.failure(.badReply))
            }
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return .failure(.timeout) }
        return box.get() ?? .failure(.badReply)
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<ServiceReply, Failure>?
        func set(_ v: Result<ServiceReply, Failure>) { lock.lock(); if value == nil { value = v }; lock.unlock() }
        func get() -> Result<ServiceReply, Failure>? { lock.lock(); defer { lock.unlock() }; return value }
    }
}
