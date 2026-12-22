import Foundation

// Ce que l'app fait quand le service système est installé : son rôle dans ce compte, et l'état de la
// protection tel que le service le rapporte. Sans effet de bord, pour être testé.

extension YamoxyService {
    /// Rôle de l'app dans le compte courant.
    public enum AppRole: String, Equatable, Sendable {
        /// Pas de service système : fonctionnement de la 0.9 (Privoxy du compte).
        case legacy
        /// Service installé, compte administrateur : interface complète, qui pilote le service.
        case parent
        /// Service installé, compte standard : interface minimale, en lecture seule, avec « Mode parent ».
        case child
    }

    /// `override` : valeur de KIDSAFE_ROLE (tests).
    public static func role(serviceInstalled: Bool, isAdmin: Bool, override: String? = nil) -> AppRole {
        if let forced = override.flatMap(AppRole.init(rawValue:)) { return forced }
        guard serviceInstalled else { return .legacy }
        return isAdmin ? .parent : .child
    }

    /// Ce que fait l'app tant que macOS attend l'accord du parent pour le service (Réglages Système).
    public enum InstallWait: Equatable, Sendable {
        /// Rien n'a été demandé dans ce compte, ou macOS n'a plus la demande : l'app n'attend rien.
        case forget
        /// La demande attend toujours : l'app surveille, sans limite de temps. Un accord donné tard (mot de
        /// passe à retrouver, pause) doit être suivi comme un accord immédiat.
        case wait
        /// Le service répond : l'app lui passe la main.
        case follow
    }

    /// - requested: le parent a cliqué « Installer » dans ce compte, et l'installation n'est pas finie.
    /// - installed, answers: le service a publié son état, et il répond.
    /// - pending: macOS garde la demande (en attente d'accord, ou accordée).
    public static func installWait(requested: Bool, installed: Bool, answers: Bool, pending: Bool) -> InstallWait {
        guard requested else { return .forget }
        if installed && answers { return .follow }
        return pending || installed ? .wait : .forget
    }

    /// Le service a-t-il été installé sur ce Mac ? Il publie son état dans un fichier lisible par tous.
    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: statusFile(in: systemDir).path) }

    /// Le compte fait-il partie du groupe des administrateurs du Mac ?
    public static func isAdmin(uid: uid_t) -> Bool {
        if uid == 0 { return true }
        guard let pw = getpwuid(uid), let admin = getgrnam("admin") else { return false }
        var count: Int32 = 128
        var groups = [Int32](repeating: 0, count: Int(count))
        _ = getgrouplist(pw.pointee.pw_name, Int32(bitPattern: pw.pointee.pw_gid), &groups, &count)
        return groups.prefix(Int(max(0, count))).contains(Int32(bitPattern: admin.pointee.gr_gid))
    }
}

/// État de la protection vu par un compte, d'après la dernière réponse du service.
/// Le service que macOS fait tourner n'est pas celui de l'app installée. macOS suit l'app qui a inscrit le
/// service là où elle est déplacée : mise à la corbeille puis remplacée à la main, elle reste l'app du service,
/// lancé depuis la corbeille au redémarrage suivant, jusqu'à ce que la corbeille soit vidée. Le service ne peut
/// pas changer lui-même son inscription : c'est l'app d'un administrateur qui la refait.
public enum ServiceRepair {
    public enum Reason: Equatable, Sendable {
        /// Le service répond « en veille » : son app a disparu de l'endroit d'où il a été lancé. Rien ne filtre.
        case standby
        /// Le service ne répond pas et aucun ne tourne : son programme n'existe plus, ou macOS a oublié son
        /// inscription (app mise à la corbeille, puis Mac redémarré).
        case stopped
        /// Le service qui répond est celui d'une version plus ancienne que l'app, et il ne se met pas à jour.
        case olderCopy
    }

    /// Durée pendant laquelle l'état doit durer avant d'agir : un service qui se relance tout seul (app remise
    /// au même endroit, mise à jour) revient bien avant.
    public static func patience(for reason: Reason) -> TimeInterval { reason == .olderCopy ? 60 : 30 }

    /// Ce que l'app voit, sans rien demander à macOS. `appVersion` : celle de l'app installée qui regarde.
    public static func suspicion(standby: Bool, unreachable: Bool, serviceVersion: String?, appVersion: String) -> Reason? {
        if unreachable { return .stopped }
        if standby { return .standby }
        if let serviceVersion, UpdateChecker.isNewer(appVersion, than: serviceVersion) { return .olderCopy }
        return nil
    }

    /// Faut-il refaire l'inscription ? Jamais deux fois par lancement, jamais depuis un compte standard. Service
    /// arrêté : seulement si aucun ne tourne (pendant une mise à jour, l'ancien tourne encore) et si macOS
    /// n'attend pas déjà l'accord du parent (`awaitsApproval` : service désactivé dans Réglages Système, ou
    /// inscription déjà refaite) : là, seul le parent peut agir.
    public static func needed(_ reason: Reason, lasting: TimeInterval, awaitsApproval: Bool, serviceRunning: Bool,
                              isAdmin: Bool, alreadyTried: Bool) -> Bool {
        guard isAdmin, !alreadyTried, lasting >= patience(for: reason) else { return false }
        return reason != .stopped || (!awaitsApproval && !serviceRunning)
    }
}

public enum ServiceProtection: Equatable, Sendable {
    case protected
    /// L'app vient d'être mise à jour et le service en mémoire est encore celui de l'ancienne version : macOS
    /// refuse qu'ils se parlent jusqu'à sa relance (quelques secondes). D'après l'état qu'il vient de publier,
    /// il filtre toujours.
    case updating
    /// Le service n'a pas (encore) le proxy du Mac, mais le Yamoxy 0.9 d'un autre compte filtre tout le Mac :
    /// c'est l'état entre l'installation du service et la reprise du proxy. Nom court du compte.
    case protectedByAccount(String)
    /// Pause temporaire : le filtrage reprend tout seul à `until`.
    case paused(until: Date)
    /// Filtrage désactivé sans date de reprise.
    case off
    /// Le compte affiché à l'écran n'est pas filtré : c'est le choix du parent (« Filtrer ce compte » décoché).
    case accountUnfiltered
    case problem(Problem)

    public enum Problem: Equatable, Sendable {
        /// Le service ne répond pas.
        case unreachable
        /// Privoxy est arrêté (le service le relance).
        case privoxyDown
        /// Le proxy du Mac ne passe pas par le Privoxy du service : rien n'est filtré.
        case proxyNotSet
        /// Le proxy est bien enregistré, mais macOS ne l'applique pas : le réécrire n'y change rien.
        case proxyNotApplied
        /// Le service est en veille parce que son app a été supprimée : rien n'est filtré.
        case standby
    }

    public var isProtected: Bool {
        if case .protectedByAccount = self { return true }
        return self == .protected || self == .updating
    }

    /// `legacy` : ce que dit le proxy du Mac (voir `ProxyOwner.detect`). Il ne compte que si le service
    /// lui-même ne protège pas : un Privoxy d'un autre compte qui filtre vaut alors protection.
    public static func evaluate(_ reply: ServiceReply?, reachable: Bool, legacy: ProxyOwner?, at now: Date = Date()) -> ServiceProtection {
        let own = evaluate(reply, reachable: reachable, at: now)
        guard case .problem = own, let legacy, legacy.filtering == true, case .otherAccount(let name) = legacy.owner else { return own }
        return .protectedByAccount(name)
    }

    /// `disk` : l'état que le service publie dans son fichier, relu quand il ne répond pas. S'il vient d'être
    /// écrit, le service tourne : c'est celui d'avant le remplacement de l'app (mise à jour, ou réinstallation
    /// de la même version), auquel macOS ne laisse plus parler la nouvelle app jusqu'à sa relance. On croit ce
    /// fichier (root seul peut l'écrire) plutôt que d'annoncer à tort un Mac sans filtre.
    public static func evaluate(_ reply: ServiceReply?, reachable: Bool, disk: YamoxyService.Status?, appVersion: String,
                                legacy: ProxyOwner? = nil, at now: Date = Date()) -> ServiceProtection {
        let own = evaluate(reply, reachable: reachable, legacy: legacy, at: now)
        guard own == .problem(.unreachable), let disk, disk.isFresh(at: now) else { return own }
        let published = evaluate(status: disk, at: now)
        return published == .protected ? .updating : published
    }

    public static func evaluate(_ reply: ServiceReply?, reachable: Bool, at now: Date = Date()) -> ServiceProtection {
        guard reachable, let status = reply?.status else { return .problem(.unreachable) }
        let state = evaluate(status: status, at: now)
        // Le compte de cette connexion n'est pas filtré : ce que son app affiche ne doit pas dire « actif », même
        // si l'état publié date d'avant son arrivée à l'écran.
        if state == .protected, reply?.accountFiltered == false { return .accountUnfiltered }
        return state
    }

    public static func evaluate(status: YamoxyService.Status, at now: Date = Date()) -> ServiceProtection {
        if status.standby == true { return .problem(.standby) }
        if !status.privoxyListening { return .problem(.privoxyDown) }
        if !status.systemProxyOK { return .problem(status.proxyNotApplied == true ? .proxyNotApplied : .proxyNotSet) }
        if !status.filteringEnabled {
            if let until = status.pausedUntil, until > now { return .paused(until: until) }
            return .off
        }
        if status.screenAccountUnfiltered == true { return .accountUnfiltered }
        return .protected
    }
}

extension YamoxyService.Status {
    /// Le service qui a écrit cet état est-il encore en marche ? Il publie son état toutes les 15 secondes :
    /// au-delà de `freshness`, il est arrêté et le fichier ne prouve plus rien.
    public func isFresh(at now: Date = Date(), freshness: TimeInterval = 45) -> Bool {
        abs(now.timeIntervalSince(updatedAt)) <= freshness
    }
}

extension Catalog {
    /// Autorise un site pour tout le Mac : ajouté à la liste blanche, retiré des domaines bloqués à la main.
    /// Renvoie le domaine nettoyé, ou nil si la saisie n'est pas une adresse.
    @discardableResult
    public mutating func allow(userInput: String) -> String? {
        guard let domain = Catalog.normalizeUserDomain(userInput) else { return nil }
        if !allowlist.contains(domain) { allowlist.append(domain) }
        blockedDomains.removeAll { $0 == domain }
        return domain
    }
}
