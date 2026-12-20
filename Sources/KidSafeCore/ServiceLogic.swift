import Foundation

// Messages entre l'app (ou l'outil en ligne de commande) et le service système, et règles
// « qui peut modifier quoi ». Tout est ici, sans XPC, pour pouvoir être testé.

/// Demande envoyée au service.
public enum ServiceRequest: Codable, Sendable, Equatable {
    /// Lire l'état. Autorisé pour tout compte.
    case status
    /// Saisir le mot de passe parent : déverrouille CETTE connexion pour 5 minutes.
    case unlock(password: String)
    /// Reverrouiller cette connexion tout de suite.
    case lock
    /// Remplacer les réglages. Depuis un compte administrateur : ceux du Mac. Depuis un compte standard déverrouillé
    /// (Mode parent) : ses propres listes, domaines et horaires s'il en a, sinon ceux du Mac.
    case setCatalog(Catalog)
    /// Donner à un compte ses propres listes, domaines et horaires, ou les modifier ; nil = il reprend ceux du Mac.
    /// Réservé aux administrateurs, avec le mot de passe parent s'il y en a un.
    case setAccountCatalog(account: String, catalog: Catalog?)
    /// Définir ou changer le mot de passe parent ; nil ou vide = le supprimer.
    case setPassword(String?)
    /// Le service prend (ou rend) la main sur le proxy du Mac. Réservé aux administrateurs.
    case setTakeover(Bool)
    /// Dispenser (ou non) les comptes administrateur du mot de passe parent. Réservé aux administrateurs ;
    /// l'activer demande le mot de passe saisi à l'instant, comme pour le changer.
    case setAdminsUnlocked(Bool)
    /// Filtrer (ou non) un compte macOS, désigné par son nom court, quand il est à l'écran. Réservé aux
    /// administrateurs, avec le mot de passe parent s'il y en a un.
    case setAccountFiltered(account: String, filtered: Bool)
    /// Télécharger et réappliquer les listes maintenant. Autorisé pour tout compte, au plus une fois par minute.
    case refreshLists
    /// Redémarrer Privoxy (coupe les connexions en cours).
    case restartPrivoxy
    /// Poser ou retirer la règle « Firefox utilise le proxy du Mac », verrouillée, pour tous les comptes.
    case setFirefoxLock(Bool)
    /// Dernières requêtes bloquées (les plus récentes d'abord). Réservé au parent : c'est l'historique de tous les comptes.
    case blockLog(limit: Int)
    case clearBlockLog
    /// Blocages comptés pour la page du moniteur : tout le Mac, et chaque compte passé à l'écran. Réservé au
    /// parent, comme le journal : c'est l'activité de tous les comptes.
    case activity
    /// Compteurs de Privoxy et état des listes.
    case monitor
    /// Le dernier site bloqué, pour la fenêtre « site bloqué ». Autorisé pour tout compte, mais le service ne
    /// répond qu'à l'app du compte qui est à l'écran, et seulement pour un blocage tout récent.
    case recentBlock
    /// Reprendre les réglages d'un compte qui utilisait Yamoxy 0.9 (une seule fois, avant que le service
    /// ne gère le proxy du Mac). Le mot de passe parent de ce compte est repris s'il n'y en a pas encore.
    case importLegacy(Catalog)
    /// Désinstallation : le service retire le proxy du Mac, la règle de Firefox et ses propres fichiers.
    /// L'app le désinscrit ensuite de macOS. Réservé aux administrateurs.
    case uninstall
}

public enum ServiceError: String, Codable, Sendable, Equatable {
    /// Le mot de passe parent est requis (connexion verrouillée).
    case locked
    case wrongPassword
    /// Trop d'essais : attendre `retryAfter`.
    case throttled
    /// Réservé à un compte administrateur.
    case adminOnly
    case invalid
    /// Demande répétée trop vite (mise à jour des listes) : réessayer à `retryAfter`.
    case tooSoon
    /// L'action a été acceptée mais a échoué (détail dans `status.lastError`).
    case failed
}

/// Chiffres du moniteur, pour le parent.
public struct ServiceMonitor: Codable, Sendable, Equatable {
    /// Compteurs que Privoxy tient en mémoire depuis son démarrage ; nil s'il ne répond pas.
    public var counters: Monitor.Counters?
    /// État de la dernière mise à jour des listes.
    public var lists: KidSafeStatus
    public init(counters: Monitor.Counters?, lists: KidSafeStatus) { self.counters = counters; self.lists = lists }
}

/// Réponse du service : toujours l'état vu par cette connexion, plus l'erreur éventuelle.
public struct ServiceReply: Codable, Sendable, Equatable {
    public var error: ServiceError?
    public var hasPassword: Bool
    /// Vrai si cette connexion peut modifier les réglages maintenant.
    public var canModify: Bool
    public var retryAfter: Date?
    public var profileName: String
    /// Réglages du profil : pour une connexion qui peut les modifier, ou un compte administrateur (lecture).
    public var catalog: Catalog?
    /// État des listes (dernière mise à jour, nombre de domaines) : joint par le service avec `catalog`.
    public var lists: KidSafeStatus?
    /// État du service (rempli par le service, pas par `ServiceLogic`).
    public var status: YamoxyService.Status?
    /// Réponse à `blockLog` (remplie par le service).
    public var blocks: [BlockLog.Entry]?
    /// Réponse à `monitor` (remplie par le service).
    public var monitor: ServiceMonitor?
    /// Réponse à `activity` (remplie par le service).
    public var activity: ServiceActivity?
    /// Réponse à `recentBlock` (remplie par le service) : nil s'il n'y a rien à montrer à ce compte.
    public var recentBlock: BlockAlert?
    /// Les comptes administrateur sont dispensés du mot de passe parent (nil : service plus ancien).
    public var adminsUnlocked: Bool?
    /// Le compte de cette connexion est-il filtré quand il est à l'écran ? (nil : service plus ancien)
    public var accountFiltered: Bool?
    /// Comptes que le parent a choisi de ne pas filtrer : pour un administrateur ou une connexion déverrouillée.
    public var unfilteredAccounts: [String]?
    /// Réglages des comptes qui ont les leurs (nom court → réglages appliqués quand il est à l'écran) : pour un
    /// administrateur. nil : service plus ancien, ou compte standard.
    public var accountCatalogs: [String: Catalog]?

    public init(error: ServiceError?, hasPassword: Bool, canModify: Bool, retryAfter: Date?, profileName: String,
                catalog: Catalog?, status: YamoxyService.Status?, blocks: [BlockLog.Entry]? = nil, monitor: ServiceMonitor? = nil,
                lists: KidSafeStatus? = nil) {
        self.error = error; self.hasPassword = hasPassword; self.canModify = canModify; self.retryAfter = retryAfter
        self.profileName = profileName; self.catalog = catalog; self.status = status; self.blocks = blocks; self.monitor = monitor
        self.lists = lists
    }

    public static var encoder: JSONEncoder { YamoxyService.encoder }
    public static var decoder: JSONDecoder { YamoxyService.decoder }
}

/// Qui parle au service : identité donnée par macOS (XPC), jamais par le client lui-même.
public struct ServiceClientInfo: Sendable, Equatable {
    public var uid: UInt32
    public var isAdmin: Bool
    /// Nom court du compte (nil s'il n'a pas pu être lu).
    public var account: String?
    public init(uid: UInt32, isAdmin: Bool, account: String? = nil) { self.uid = uid; self.isAdmin = isAdmin; self.account = account }
}

/// État propre à une connexion : son déverrouillage ne vaut pas pour les autres.
public struct ServiceSession: Sendable, Equatable {
    public var lock = ParentLock()
    public init() {}
}

/// Frein aux essais de mot de passe, commun à toutes les connexions (se reconnecter ne le remet pas à zéro).
/// Après `freeAttempts` erreurs de suite, chaque nouvelle erreur impose une attente qui double, jusqu'à `maxDelay`.
public struct AttemptThrottle: Sendable, Equatable {
    public static let freeAttempts = 5
    public static let baseDelay: TimeInterval = 30
    public static let maxDelay: TimeInterval = 15 * 60

    public private(set) var failures = 0
    public private(set) var blockedUntil: Date?

    public init() {}

    public func canTry(at now: Date) -> Bool { blockedUntil.map { $0 <= now } ?? true }

    public mutating func recordFailure(at now: Date) {
        failures += 1
        guard failures >= Self.freeAttempts else { return }
        let delay = min(Self.baseDelay * pow(2, Double(failures - Self.freeAttempts)), Self.maxDelay)
        blockedUntil = now.addingTimeInterval(delay)
    }

    public mutating func recordSuccess() { failures = 0; blockedUntil = nil }
}

/// Règles du service. Sans effet de bord : renvoie la réponse et ce que le service doit faire ensuite.
public struct ServiceLogic: Sendable {
    public var store: ProfileStore
    public var throttle = AttemptThrottle()
    /// Dernière mise à jour des listes demandée par un client.
    public private(set) var lastRefreshRequest: Date?
    public static let refreshInterval: TimeInterval = 60
    /// Nombre d'itérations pour les nouveaux mots de passe (réduit dans les tests).
    public var hashIterations = PasswordHash.defaultIterations

    public enum Effect: Sendable, Equatable {
        /// Enregistrer `profiles.json`.
        case save
        /// Réappliquer les réglages à Privoxy.
        case reapply
        /// Mettre en place ou retirer le proxy du Mac.
        case proxy
        /// Le choix « filtrer ce compte » a changé : revoir tout de suite le compte affiché à l'écran.
        case screenAccount
        /// Télécharger et réappliquer les listes.
        case refreshLists
        case restartPrivoxy
        /// Poser (vrai) ou retirer (faux) la règle de Firefox.
        case firefox(Bool)
        case clearLog
        /// Joindre à la réponse les blocages comptés par compte.
        case attachActivity
        /// Joindre à la réponse les dernières requêtes bloquées.
        case attachLog(limit: Int)
        /// Joindre à la réponse les chiffres du moniteur.
        case attachMonitor
        /// Tout retirer du Mac (proxy, règle de Firefox, fichiers du service).
        case uninstall
    }

    public static let maxLogEntries = 500

    public init(store: ProfileStore) { self.store = store }

    /// Avec un mot de passe parent : toute connexion déverrouillée, depuis n'importe quel compte (le parent
    /// peut le saisir dans la session de l'enfant). Sans mot de passe : seulement un compte administrateur,
    /// pour qu'un enfant ne profite pas d'un Mac pas encore protégé.
    /// root passe toujours : il peut de toute façon modifier les fichiers du service (c'est la voie de
    /// « Mot de passe oublié ? », après authentification d'un administrateur par macOS).
    public func canModify(client: ServiceClientInfo, session: ServiceSession, at now: Date) -> Bool {
        if client.uid == 0 { return true }
        if let pw = store.parentPassword {
            // Choix du parent : un administrateur du Mac n'a pas à saisir le mot de passe parent.
            if store.adminsUnlocked, client.isAdmin { return true }
            return !session.lock.isLocked(password: pw, at: now)
        }
        return client.isAdmin
    }

    public func reply(client: ServiceClientInfo, session: ServiceSession, at now: Date, error: ServiceError? = nil) -> ServiceReply {
        let allowed = canModify(client: client, session: session, at: now)
        let profile = store.profile(forAccount: nil)
        // Un administrateur voit les réglages du Mac ; un compte standard en Mode parent, ceux qui s'appliquent à lui.
        let parentView = Self.managesAccounts(client)
        let visible = parentView ? profile.catalog : store.catalog(forAccount: client.account)
        var r = ServiceReply(error: error, hasPassword: store.parentPassword != nil, canModify: allowed,
                             retryAfter: throttle.canTry(at: now) ? nil : throttle.blockedUntil,
                             profileName: profile.name, catalog: allowed || client.isAdmin ? visible : nil, status: nil,
                             blocks: nil, monitor: nil)
        if parentView {
            r.accountCatalogs = Dictionary(uniqueKeysWithValues: store.accountsWithOwnRules.map { ($0, store.catalog(forAccount: $0)) })
        }
        r.adminsUnlocked = store.adminsUnlocked
        r.accountFiltered = store.isFiltered(account: client.account)
        r.unfilteredAccounts = allowed || client.isAdmin ? store.unfilteredAccounts : nil
        return r
    }

    public mutating func handle(_ request: ServiceRequest, client: ServiceClientInfo, session: inout ServiceSession,
                                at now: Date = Date()) -> (reply: ServiceReply, effects: [Effect]) {
        session.lock.expire(at: now)
        func done(_ error: ServiceError? = nil, _ effects: [Effect] = []) -> (ServiceReply, [Effect]) {
            (reply(client: client, session: session, at: now, error: error), error == nil ? effects : [])
        }
        switch request {
        case .status:
            return done()

        case .lock:
            session.lock.lock()
            return done()

        case .unlock(let attempt):
            guard let pw = store.parentPassword else { return done() }
            guard throttle.canTry(at: now) else { return done(.throttled) }
            if session.lock.unlock(password: pw, attempt: attempt, at: now) {
                throttle.recordSuccess()
                return done()
            }
            throttle.recordFailure(at: now)
            return done(.wrongPassword)

        case .setCatalog(let catalog):
            guard canModify(client: client, session: session, at: now) else { return done(denial(client)) }
            guard store.setCatalog(catalog, forAccount: Self.managesAccounts(client) ? nil : client.account) else { return done(.invalid) }
            return done(nil, [.save, .reapply])

        case .setAccountCatalog(let account, let catalog):
            guard Self.managesAccounts(client) else { return done(.adminOnly) }
            guard canModify(client: client, session: session, at: now) else { return done(.locked) }
            guard Self.isAccountName(account) else { return done(.invalid) }
            if let catalog {
                store.setOwnRules(true, account: account)
                guard store.setCatalog(catalog, forAccount: account) else { return done(.invalid) }
            } else {
                guard store.setOwnRules(false, account: account) else { return done() }
            }
            return done(nil, [.save, .reapply])

        case .setPassword(let new):
            guard canModify(client: client, session: session, at: now) else { return done(denial(client)) }
            // Changer ou supprimer un mot de passe existant : il faut venir de le saisir, être déverrouillé ne suffit pas.
            // Root (« Mot de passe oublié ? », authentifié par macOS) en est dispensé.
            if store.parentPassword != nil, client.uid != 0, !session.lock.hasFreshProof(at: now) { return done(.locked) }
            let trimmed = new?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                store.parentPassword = nil
                store.adminsUnlocked = false   // un prochain mot de passe repart verrouillé pour tous
                // Comme dans l'app : sans mot de passe, « couper internet quand Yamoxy est fermé » s'éteint.
                for p in store.profiles { store.update(profileID: p.id) { $0.blockWhenClosed = false } }
                session.lock.lock()
                return done(nil, [.save, .reapply])
            }
            store.parentPassword = PasswordHash.make(trimmed, iterations: hashIterations)
            session.lock.unlockByParent(at: now)   // celui qui vient de le choisir reste déverrouillé
            return done(nil, [.save])

        case .setAccountFiltered(let account, let filtered):
            guard client.isAdmin || client.uid == 0 else { return done(.adminOnly) }
            guard canModify(client: client, session: session, at: now) else { return done(.locked) }
            guard Self.isAccountName(account) else { return done(.invalid) }
            guard store.setFiltered(filtered, account: account) else { return done() }
            return done(nil, [.save, .screenAccount])

        case .setAdminsUnlocked(let on):
            guard client.isAdmin || client.uid == 0 else { return done(.adminOnly) }
            guard store.parentPassword != nil else { return done(.invalid) }   // sans mot de passe, rien à dispenser
            guard canModify(client: client, session: session, at: now) else { return done(.locked) }
            guard store.adminsUnlocked != on else { return done() }
            // L'activer affaiblit le mot de passe : il faut venir de le saisir. Le désactiver ne demande rien de plus.
            if on, client.uid != 0, !session.lock.hasFreshProof(at: now) { return done(.locked) }
            store.adminsUnlocked = on
            return done(nil, [.save])

        case .setTakeover(let on):
            guard client.isAdmin else { return done(.adminOnly) }
            guard canModify(client: client, session: session, at: now) else { return done(.locked) }
            // Déjà demandé : « Configurer » remet quand même le proxy tout de suite s'il a été retiré.
            guard store.takesOverSystemProxy != on else { return done(nil, on ? [.proxy] : []) }
            store.takesOverSystemProxy = on
            return done(nil, [.save, .proxy])

        case .refreshLists:
            if let last = lastRefreshRequest, now.timeIntervalSince(last) < Self.refreshInterval {
                var r = reply(client: client, session: session, at: now, error: .tooSoon)
                r.retryAfter = last.addingTimeInterval(Self.refreshInterval)
                return (r, [])
            }
            lastRefreshRequest = now
            return done(nil, [.refreshLists])

        case .restartPrivoxy:
            guard canModify(client: client, session: session, at: now) else { return done(denial(client)) }
            return done(nil, [.restartPrivoxy])

        case .setFirefoxLock(let on):
            guard canModify(client: client, session: session, at: now) else { return done(denial(client)) }
            return done(nil, [.firefox(on)])

        case .blockLog(let limit):
            guard canModify(client: client, session: session, at: now) else { return done(denial(client)) }
            return done(nil, [.attachLog(limit: min(max(limit, 1), Self.maxLogEntries))])

        case .clearBlockLog:
            guard canModify(client: client, session: session, at: now) else { return done(denial(client)) }
            return done(nil, [.clearLog])

        case .activity:
            guard canModify(client: client, session: session, at: now) else { return done(denial(client)) }
            return done(nil, [.attachActivity])

        case .recentBlock:
            // Pas d'historique : un seul site, tout récent, et pour le compte à l'écran (décidé par le service).
            return done()

        case .monitor:
            // Des compteurs, pas d'historique : un compte administrateur peut les lire même verrouillé.
            guard client.isAdmin || canModify(client: client, session: session, at: now) else { return done(denial(client)) }
            return done(nil, [.attachMonitor])

        case .importLegacy(let legacy):
            guard client.isAdmin else { return done(.adminOnly) }
            guard canModify(client: client, session: session, at: now) else { return done(.locked) }
            // Une fois que le service gère le proxy du Mac, ses réglages font foi : plus de reprise.
            guard !store.takesOverSystemProxy else { return done(.invalid) }
            guard store.update(profileID: store.profile(forAccount: nil).id, { $0 = legacy }) else { return done(.invalid) }
            if store.parentPassword == nil, let hash = legacy.parentPassword {
                store.parentPassword = hash
                session.lock.unlockByParent(at: now)   // le parent vient de lancer la reprise depuis son compte
            }
            return done(nil, [.save, .reapply])

        case .uninstall:
            guard client.isAdmin else { return done(.adminOnly) }
            guard canModify(client: client, session: session, at: now) else { return done(.locked) }
            return done(nil, [.uninstall])
        }
    }

    private func denial(_ client: ServiceClientInfo) -> ServiceError { store.parentPassword != nil ? .locked : .adminOnly }

    /// Ce client règle-t-il les comptes du Mac (administrateur, ou root) ?
    static func managesAccounts(_ client: ServiceClientInfo) -> Bool { client.isAdmin || client.uid == 0 }

    /// Un nom court de compte macOS, rien d'autre.
    static func isAccountName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && name.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
    }
}
