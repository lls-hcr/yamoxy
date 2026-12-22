import Foundation
import KidSafeCore

// `YamoxyService ctl` : client en ligne de commande du service, pour les tests (y compris par SSH depuis un
// compte enfant). Lit des commandes sur l'entrée standard, toutes envoyées sur UNE connexion : le
// déverrouillage obtenu par `unlock` vaut pour les commandes suivantes.
//
//   status | unlock <mot de passe> | lock | block <domaine> | unblock <domaine>
//   password <nouveau> | password-remove | takeover on|off | pause <secondes> | resume
//   refresh | restart | firefox on|off | logging on|off | log <nombre> | clear-log | monitor
//   social <réseau> allowed|blocked | social <réseau> during|only <début> <fin> (minutes depuis minuit)
//   import <catalog.json> | uninstall | protection
//
// Une ligne de résultat par commande. Les mots de passe ne passent jamais par la ligne de commande.

func runCtl() -> Never {
    let client = ServiceClient()
    var catalog: Catalog?
    var failed = false

    func show(_ name: String, _ result: Result<ServiceReply, ServiceClient.Failure>) {
        switch result {
        case .failure(let f):
            failed = true
            print("\(name): ÉCHEC \(f)")
        case .success(let r):
            if let c = r.catalog { catalog = c } else { catalog = nil }
            var parts = ["\(name): \(r.error.map { "REFUSÉ(\($0.rawValue))" } ?? "ok")",
                         "motDePasse=\(r.hasPassword)", "peutModifier=\(r.canModify)"]
            if let c = r.catalog { parts.append("filtrage=\(c.filteringEnabled)"); parts.append("bloqués=\(c.blockedDomains)") }
            if r.status?.standby == true { parts.append("veille=true") }
            if let retry = r.retryAfter { parts.append("attendre=\(Int(retry.timeIntervalSinceNow.rounded(.up)))s") }
            if let blocks = r.blocks { parts.append("journal=\(blocks.count) \(blocks.prefix(3).map(\.host))") }
            if let m = r.monitor {
                parts.append("compteurs=\(m.counters.map { "\($0.requests) requêtes, \($0.blocked) bloquées" } ?? "aucun")")
                parts.append("listes=\(m.lists.domainCounts.values.reduce(0, +)) domaines")
            }
            if let s = r.status {
                if let until = s.pausedUntil { parts.append("pauseJusqu'à=\(Int(until.timeIntervalSinceNow))s") }
                parts.append("réseauxBloqués=\(s.blockedServices) firefox=\(s.firefoxLocked)")
                parts.append("service=\(s.version) port=\(s.port) privoxy=\(s.privoxyListening) proxyDuMac=\(s.takesOverSystemProxy)")
            }
            print(parts.joined(separator: " "))
        }
    }

    while let line = readLine() {
        let words = line.split(separator: " ", maxSplits: 1).map(String.init)
        guard let cmd = words.first else { continue }
        let arg = words.count > 1 ? words[1] : ""
        // Sans réglages lisibles (connexion verrouillée), on envoie quand même une modification à partir des
        // réglages par défaut : c'est le service qui doit la refuser.
        var c = catalog ?? .default
        switch cmd {
        case "status": show(cmd, client.send(.status))
        case "unlock": show(cmd, client.send(.unlock(password: arg)))
        case "lock": show(cmd, client.send(.lock))
        case "block":
            if !c.blockedDomains.contains(arg) { c.blockedDomains.append(arg) }
            show(cmd, client.send(.setCatalog(c)))
        case "unblock":
            c.blockedDomains.removeAll { $0 == arg }
            show(cmd, client.send(.setCatalog(c)))
        case "pause":
            c.filteringEnabled = false
            c.pausedUntil = Date().addingTimeInterval(Double(arg) ?? 30)
            show(cmd, client.send(.setCatalog(c)))
        case "resume":
            c.filteringEnabled = true
            c.pausedUntil = nil
            show(cmd, client.send(.setCatalog(c)))
        case "password": show(cmd, client.send(.setPassword(arg)))
        case "password-remove": show(cmd, client.send(.setPassword(nil)))
        case "takeover": show(cmd, client.send(.setTakeover(arg == "on")))
        case "admins": show(cmd, client.send(.setAdminsUnlocked(arg == "unlocked")))
        case "account":   // `account lou off` : ne plus filtrer ce compte ; `account lou on`
            let words = arg.split(separator: " ").map(String.init)
            if words.count == 2 { show(cmd, client.send(.setAccountFiltered(account: words[0], filtered: words[1] != "off"))) }
        case "logging":
            c.advanced.logBlocked = arg == "on"
            show(cmd, client.send(.setCatalog(c)))
        case "social":
            // `social bereal blocked|allowed`, ou une plage tous les jours, en minutes depuis minuit :
            // `social bereal during 480 1020` (bloqué pendant), `social bereal only 480 1020` (autorisé seulement pendant).
            let w = arg.split(separator: " ").map(String.init)
            let modes: [String: ServicePolicy.Mode] = ["allowed": .allowed, "blocked": .blocked, "during": .blockedDuring, "only": .allowedOnlyDuring]
            guard w.count >= 2, SocialService.byID(w[0]) != nil, let mode = modes[w[1]] else { print("social: commande incomplète"); continue }
            var windows: [TimeWindow] = []
            if w.count == 4, let start = Int(w[2]), let end = Int(w[3]) { windows = [TimeWindow(days: Array(1...7), start: start, end: end)] }
            c.services[w[0]] = ServicePolicy(mode: mode, windows: windows)
            show(cmd, client.send(.setCatalog(c)))
        case "refresh": show(cmd, client.send(.refreshLists))
        case "restart": show(cmd, client.send(.restartPrivoxy))
        case "firefox": show(cmd, client.send(.setFirefoxLock(arg == "on")))
        case "log": show(cmd, client.send(.blockLog(limit: Int(arg) ?? 5)))
        case "clear-log": show(cmd, client.send(.clearBlockLog))
        case "monitor": show(cmd, client.send(.monitor))
        case "recent":
            let r = try? client.send(.recentBlock).get()
            print("recent: \(r?.recentBlock.map { "\($0.site) (\($0.reason))" } ?? "aucun")")
        case "import":
            // Reprise des réglages d'un compte en 0.9 : chemin de son catalog.json.
            if let legacy = try? Catalog.load(from: URL(fileURLWithPath: arg)) { show(cmd, client.send(.importLegacy(legacy))) }
            else { failed = true; print("import: fichier illisible") }
        case "uninstall": show(cmd, client.send(.uninstall, timeout: 30))   // retirer le proxy de chaque réseau prend du temps
        case "protection":
            // Ce que le menu d'un compte enfant afficherait : l'état du service, puis qui filtre vraiment le Mac.
            let reply = try? client.send(.status).get()
            let legacy = ProxyOwner.detect()
            let proxy = legacy.map { "\($0.owner) port=\($0.endpoint.port) filtrage=\($0.filtering.map { "\($0)" } ?? "inconnu")" } ?? "aucun"
            print("protection: service=\(ServiceProtection.evaluate(reply, reachable: reply != nil)) proxyDuMac=[\(proxy)] "
                  + "menuEnfant=\(ServiceProtection.evaluate(reply, reachable: reply != nil, legacy: legacy))")
        default: print("\(cmd): commande inconnue")
        }
    }
    exit(failed ? 1 : 0)
}


/// `YamoxyService reset-password` : supprime le mot de passe parent. Doit être lancé en root : c'est la voie de
/// « Mot de passe oublié ? », après que macOS a authentifié un administrateur (le service laisse toujours passer root).
func runResetPassword() -> Never {
    guard getuid() == 0 || geteuid() == 0 else {
        FileHandle.standardError.write(Data("reset-password : réservé à root\n".utf8))
        exit(77)
    }
    switch ServiceClient().send(.setPassword(nil), timeout: 10) {
    case .success(let r) where r.error == nil: exit(0)
    case .success(let r):
        FileHandle.standardError.write(Data("reset-password : refusé (\(r.error?.rawValue ?? "?"))\n".utf8))
        exit(1)
    case .failure(let f):
        FileHandle.standardError.write(Data("reset-password : service injoignable (\(f))\n".utf8))
        exit(69)
    }
}


/// `YamoxyService tidy-plan [app]` : affiche ce que le ménage des sessions ferait maintenant, sans rien faire.
func runTidyPlan() -> Never {
    let app = CommandLine.arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0) } ?? Bundle.main.bundleURL
    let exe = app.appendingPathComponent("Contents/MacOS/\(Brand.name)")
    let replaced = (try? exe.resourceValues(forKeys: [.attributeModificationDateKey]))?.attributeModificationDate
    let out = Service.run("/bin/ps", SessionCleanup.psArguments)
    let procs = SessionCleanup.parse(out ?? "")
    print("app : \(exe.path)\nremplacée : \(replaced.map { "\($0)" } ?? "illisible")\nps : \(out?.split(separator: "\n").count ?? -1) lignes, \(procs.count) lues")
    guard let replaced else { exit(1) }
    let missing = SessionCleanup.sessionsWithoutApp(procs)
    print("sessions ouvertes sans Yamoxy : \(missing.sorted()), dont comptes standard : \(missing.filter { !YamoxyService.isAdmin(uid: $0) }.sorted())")
    for takeover in [false, true] {
        let plan = SessionCleanup.plan(procs, appExecutable: exe.path, replacedAt: replaced, now: Date(), takeover: takeover,
                                       ownConfig: YamoxyService.supportDir.appendingPathComponent("privoxy/config").path)
        print("proxy géré par le service = \(takeover) : relancer \(plan.relaunch.map { "\($0.pid) (compte \($0.uid))" }), arrêter \(plan.stop.map { "\($0.pid) (compte \($0.uid))" })")
    }
    exit(0)
}
