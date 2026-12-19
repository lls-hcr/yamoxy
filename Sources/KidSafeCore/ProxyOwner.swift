import Foundation

/// À qui appartient le Privoxy vers lequel pointe le proxy du Mac ?
/// Le proxy de macOS est commun à tous les comptes, mais chaque compte a son propre Yamoxy :
/// quand deux sessions sont ouvertes, un seul Privoxy filtre tout le Mac, celui du compte qui l'a réglé.
public struct ProxyOwner: Equatable, Sendable {
    public enum Owner: Equatable, Sendable {
        case thisAccount
        /// Nom court du compte (dossier /Users/<nom>).
        case otherAccount(String)
        /// Un Privoxy hors d'un dossier d'utilisateur (Homebrew, service système…).
        case otherPrivoxy
        /// Le proxy du Mac pointe vers quelque chose qui n'est pas Privoxy, ou qui ne répond pas.
        case unknown
    }

    public var owner: Owner
    public var endpoint: SystemStatus.Endpoint
    /// Privoxy filtre (« enabled ») ; faux en pause ou désactivé (« disabled ») ; nil si inconnu.
    public var filtering: Bool?

    public init(owner: Owner, endpoint: SystemStatus.Endpoint, filtering: Bool?) {
        self.owner = owner; self.endpoint = endpoint; self.filtering = filtering
    }

    /// Lit la page `http://p.p/show-status` de Privoxy : chemin de sa configuration (donc son compte)
    /// et état du filtrage.
    public static func parse(showStatus html: String, endpoint: SystemStatus.Endpoint, home: String) -> ProxyOwner {
        let text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        guard text.contains("Privoxy") else { return ProxyOwner(owner: .unknown, endpoint: endpoint, filtering: nil) }
        var filtering: Bool?
        // Dans la vraie page, un commentaire HTML sépare le port de la virgule (« port 8128<!-- … -->, enabled ») :
        // une fois les balises remplacées par des espaces, il reste « port 8128 , enabled ».
        if let r = text.range(of: #"port \d+\s*,\s*(enabled|disabled)"#, options: .regularExpression) {
            filtering = text[r].hasSuffix("enabled")
        }
        let me = URL(fileURLWithPath: home).lastPathComponent
        let owner: Owner
        if let r = text.range(of: #"/Users/[^/\s<>"]+/"#, options: .regularExpression) {
            let name = String(text[r].dropFirst("/Users/".count).dropLast())
            owner = name == me ? .thisAccount : .otherAccount(name)
        } else {
            owner = .otherPrivoxy
        }
        return ProxyOwner(owner: owner, endpoint: endpoint, filtering: filtering)
    }

    /// Interroge le Privoxy du proxy du Mac. nil si le proxy du Mac n'est pas activé.
    public static func detect(home: String = NSHomeDirectory()) -> ProxyOwner? {
        guard let e = SystemStatus.systemProxyEndpoint() else { return nil }
        guard let html = Monitor.rawGet(host: e.host, port: e.port, url: "http://p.p/show-status", timeout: 2) else {
            return ProxyOwner(owner: .unknown, endpoint: e, filtering: nil)
        }
        return parse(showStatus: html, endpoint: e, home: home)
    }
}
