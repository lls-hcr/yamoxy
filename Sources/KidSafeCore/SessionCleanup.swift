import Foundation

/// Ménage fait par le service système dans les sessions ouvertes, après une mise à jour de l'app ou le
/// passage de la 0.9 au service : relancer les Yamoxy qui tournent encore sur l'ancienne version (une app
/// en 0.9 ne se relance pas toute seule), et arrêter les Privoxy que la 0.9 lançait dans chaque compte.
/// Ici, seulement le choix de quoi faire, sans effet de bord, pour être testé.
public enum SessionCleanup {
    public struct Proc: Equatable, Sendable {
        public var pid: Int32
        public var uid: UInt32
        public var started: Date
        public var command: String
        public init(pid: Int32, uid: UInt32, started: Date, command: String) {
            self.pid = pid; self.uid = uid; self.started = started; self.command = command
        }
    }

    public struct Plan: Equatable, Sendable {
        /// Apps à relancer dans leur session (ancienne version encore en mémoire).
        public var relaunch: [Proc] = []
        /// Privoxy de comptes, restés de la 0.9, à arrêter.
        public var stop: [Proc] = []
        /// Comptes standard dont la session est ouverte sans Yamoxy : l'app y est rouverte (voir `sessionsWithoutApp`).
        public var open: [UInt32] = []
        public var isEmpty: Bool { relaunch.isEmpty && stop.isEmpty && open.isEmpty }
    }

    /// Arguments de `ps` dont `parse` lit la sortie (avec LC_ALL=C).
    public static let psArguments = ["-axo", "pid=,uid=,lstart=,command="]

    /// Désinstallation : les apps Yamoxy ouvertes dans les AUTRES sessions n'ont plus rien à piloter et
    /// afficheraient « le service ne répond pas ». Celle du compte qui désinstalle se ferme elle-même.
    public static func appsToQuit(_ procs: [Proc], appExecutable: String, requestedBy uid: UInt32) -> [Proc] {
        procs.filter { $0.command == appExecutable && $0.uid != uid }
    }

    /// Une ligne : « 13333 502 Sat Dec 19 18:49:22 2026 /chemin/vers/programme arguments ».
    public static func parse(_ ps: String) -> [Proc] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return ps.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 7, omittingEmptySubsequences: true)
            guard parts.count == 8, let pid = Int32(parts[0]), let uid = UInt32(parts[1]),
                  let started = f.date(from: parts[2...6].joined(separator: " ")) else { return nil }
            // `ps` aligne ses colonnes : la commande peut commencer par plusieurs espaces.
            return Proc(pid: pid, uid: uid, started: started, command: String(parts[7].drop { $0 == " " }))
        }
    }

    static let appSuffix = "/Contents/MacOS/\(Brand.name)"
    static let legacyPrivoxy = "/Library/Application Support/\(Brand.name)/privoxy/bin/privoxy"

    /// - Parameters:
    ///   - appExecutable: le programme de l'app à côté du service (`…/Yamoxy.app/Contents/MacOS/Yamoxy`).
    ///   - replacedAt: quand ce programme a été mis en place sur le disque.
    ///   - grace: délai laissé aux apps récentes pour se relancer d'elles-mêmes.
    ///   - takeover: le service gère le proxy du Mac (sinon les Privoxy des comptes servent encore).
    ///   - ownConfig: fichier de configuration du Privoxy du service (jamais arrêté).
    ///   - handled: apps déjà relancées (une seule tentative par processus).
    /// Fichier de config d'un Privoxy de compte lancé par la 0.9 (`…/privoxy --no-daemon <config>`), sinon nil.
    public static func legacyConfig(of proc: Proc) -> String? {
        guard proc.command.contains(legacyPrivoxy), proc.command.hasPrefix("/Users/"),
              let r = proc.command.range(of: " --no-daemon ") else { return nil }
        let path = String(proc.command[r.upperBound...])
        return path.hasPrefix("/Users/") ? path : nil
    }

    /// Programme présent dans toute session graphique ouverte, y compris en arrière-plan (changement rapide d'utilisateur).
    static let sessionMarker = "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"

    /// Comptes dont la session graphique est ouverte sans aucun Yamoxy. Dans un compte standard, l'app n'est
    /// pas un réglage : sans elle, l'enfant n'a ni l'état de la protection, ni le message « site bloqué », ni le
    /// Mode parent. Elle a pu être fermée par une désinstallation, ou n'avoir jamais été ouverte dans ce compte.
    public static func sessionsWithoutApp(_ procs: [Proc]) -> Set<UInt32> {
        let sessions = Set(procs.filter { $0.uid >= 500 && $0.command == sessionMarker }.map(\.uid))
        let withApp = Set(procs.filter { $0.command.hasSuffix(appSuffix) }.map(\.uid))
        return sessions.subtracting(withApp)
    }

    /// - Parameters:
    ///   - slack: `ps` donne l'heure de lancement à la seconde, et macOS retouche les attributs du programme à
    ///     son premier lancement : une app lancée juste après sa mise en place n'est pas « ancienne ».
    ///   - missingBefore: comptes déjà vus sans app au relevé précédent. Il en faut deux de suite pour rouvrir
    ///     l'app : entre-temps, une app qui se relance d'elle-même (mise à jour) a disparu une seconde.
    ///   - isStandard: le compte est-il standard (non administrateur) ? Un parent peut quitter Yamoxy.
    public static func plan(_ procs: [Proc], appExecutable: String, replacedAt: Date, now: Date, grace: TimeInterval = 120,
                            slack: TimeInterval = 10, takeover: Bool, ownConfig: String, handled: Set<Int32> = [],
                            keep: Set<Int32> = [], missingBefore: Set<UInt32> = [],
                            isStandard: (UInt32) -> Bool = { _ in false }) -> Plan {
        var plan = Plan()
        let users = procs.filter { $0.uid != 0 }
        plan.open = sessionsWithoutApp(procs).intersection(missingBefore).filter(isStandard).sorted()
        let outdated = users.filter { $0.command == appExecutable && $0.started < replacedAt.addingTimeInterval(-slack) }
        if now.timeIntervalSince(replacedAt) >= grace {
            plan.relaunch = outdated.filter { !handled.contains($0.pid) }
        }
        guard takeover else { return plan }
        // Une app d'une autre version (ou d'une autre copie) surveille peut-être encore son Privoxy et le
        // relancerait : on attend que le compte n'ait plus que l'app à jour, ou plus d'app du tout.
        let busy = Set(users.filter { $0.command.hasSuffix(appSuffix) && ($0.command != appExecutable || outdated.contains($0)) }.map(\.uid))
        plan.stop = users.filter {
            $0.command.contains(legacyPrivoxy) && $0.command.hasPrefix("/Users/") && !$0.command.hasSuffix(" " + ownConfig)
                && !busy.contains($0.uid) && !keep.contains($0.pid)
        }
        return plan
    }

    /// Commande (lancée par root) qui ouvre l'app dans la session de l'utilisateur `uid`.
    public static func relaunchCommand(uid: UInt32, app: String) -> [String] {
        ["/bin/launchctl", "asuser", String(uid), "/usr/bin/sudo", "-u", "#\(uid)", "/usr/bin/open", "-n", app]
    }

    /// Commande (lancée par root) qui ouvre l'app dans une session où elle ne tourne pas : sans passer au
    /// premier plan, et sans second exemplaire si elle vient de s'y lancer.
    public static func openCommand(uid: UInt32, app: String) -> [String] {
        ["/bin/launchctl", "asuser", String(uid), "/usr/bin/sudo", "-u", "#\(uid)", "/usr/bin/open", "-g", app]
    }
}
