import Foundation
import notify
import KidSafeCore
import Security
import SystemConfiguration

// Service système de Yamoxy (0.10) : lancé par launchd en tant que root, au démarrage du Mac, avant toute
// session. Il fait tourner UN Privoxy pour tout le Mac, sous l'utilisateur `nobody`, avec les réglages du
// profil « Ce Mac » (`/Library/Application Support/Yamoxy/profiles.json`), et répond aux apps par XPC.
//
// Tant que `takesOverSystemProxy` est faux (premiers tests), il ne touche pas au proxy du Mac.
// Hors root (tests), `KIDSAFE_SERVICE_DIR` doit désigner un dossier de test : Privoxy garde l'utilisateur
// courant et il n'y a pas de XPC.
//
// `YamoxyService ctl` : petit client en ligne de commande (voir Ctl.swift), pour les tests.

setvbuf(stdout, nil, _IOLBF, 0)
func log(_ s: String) {
    let f = ISO8601DateFormatter()
    FileHandle.standardError.write(Data("\(f.string(from: Date())) \(s)\n".utf8))
}

if CommandLine.arguments.dropFirst().first == "ctl" { runCtl() }
if CommandLine.arguments.dropFirst().first == "reset-password" { runResetPassword() }
if CommandLine.arguments.dropFirst().first == "tidy-plan" { runTidyPlan() }

enum Ctx {
    static let isRoot = getuid() == 0
    static let dir = YamoxyService.supportDir
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    static let startedAt = Date()
    /// Essais hors root (KIDSAFE_SERVICE_DIR) : surveille aussi le remplacement de l'app, puis s'arrête.
    static let watchesVersion = ProcessInfo.processInfo.environment["KIDSAFE_SERVICE_WATCH"] == "1"
}
guard Ctx.isRoot || ProcessInfo.processInfo.environment["KIDSAFE_SERVICE_DIR"] != nil else {
    log("YamoxyService doit tourner en tant que root (ou avec KIDSAFE_SERVICE_DIR pour un test).")
    exit(64)
}
umask(0o022)
_ = Ctx.startedAt

final class Service: @unchecked Sendable {
    var logic: ServiceLogic
    var controller: PrivoxyController?
    var installer: PrivoxyInstaller?
    var port = BundledPrivoxy.port
    var restarts = 0
    var listsAppliedAt: Date?
    var applying = false
    var applyAgain = false
    var lastError: String?
    var lastBlockedServiceIDs: Set<String> = []
    /// Fenêtre « site bloqué » : le service lit le journal de Privoxy (réservé à root et à Privoxy) et garde le
    /// dernier blocage à signaler, pour l'app du compte à l'écran.
    var blockNotifier: BlockNotifier?
    var recentBlock: BlockAlert?
    /// Surveillance du journal de Privoxy : une ligne ajoutée est lue tout de suite (voir `watchBlockLog`).
    var blockLogWatch: DispatchSourceFileSystemObject?
    /// Exclusions du proxy posées en dernier sur le Mac.
    var pushedBypass: [String]?
    /// Un réglage du proxy du Mac est en cours (voir `syncProxy`).
    var proxyBusy = false
    /// Pas de nouvelle réécriture du proxy avant cette heure, après un échec.
    var proxyRetryAfter: Date?
    /// Le proxy est enregistré partout, mais macOS ne l'applique pas.
    var proxyIgnored = false
    /// Dernières vérifications lentes (`lsof`, `ps`, `scutil`, préférences de Firefox). Elles lancent des
    /// programmes, qui peuvent prendre des secondes quand le Mac est chargé (changement de session) : faites à
    /// part sur `probeQueue`, jamais pendant une réponse à une app. Les réponses lisent ce dernier relevé.
    struct Probe: Sendable { var privoxyUp = false; var proxyOK = false; var firefox = false }
    var probe = Probe()
    var probing = false
    var probeAgain = false
    var probeWaiters: [@Sendable () -> Void] = []
    let probeQueue = DispatchQueue(label: "yamoxy.service.probe")
    /// Vrai après une désinstallation : le service attend d'être désinscrit, sans plus rien écrire.
    var uninstalled = false
    /// App supprimée sans désinstallation (voir `AppPresenceWatch`) : le service s'est mis en veille. Le proxy
    /// du Mac est retiré, mais les réglages restent sur le disque : si l'app revient, il reprend tel quel.
    /// Relevée toutes les 2 s : 5 absences de suite, soit 10 secondes sans l'app.
    var presence = AppPresenceWatch(needed: 5)
    var suspended = false
    /// Le compte à l'écran n'est pas filtré (choix du parent) : Privoxy est en simple relais.
    var screenUnfiltered = false
    /// Tests seulement (commande `screen`) : compte à l'écran imposé.
    var screenOverride: String?
    var hasScreenOverride = false
    var screenWatch: SCDynamicStore?
    /// Désinstallé ou en veille : plus de minuterie, plus d'écriture, plus de Privoxy à surveiller.
    var idle: Bool { uninstalled || suspended }
    /// Apps d'autres sessions déjà relancées après une mise à jour (une tentative par processus).
    var relaunched: Set<Int32> = []
    /// Version du service sur le disque, pour se relancer après une mise à jour de l'app.
    var versionWatch = AppVersionWatch(running: AppVersionWatch.launchIdentity(
        of: Bundle.main.bundleURL, version: Ctx.version, build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String))
    /// Comptes vus sans Yamoxy dans leur session au relevé précédent (voir `SessionCleanup.plan`).
    var sessionsWithoutApp: Set<UInt32> = []
    /// Un second relevé de la version sur le disque est déjà programmé.
    var recheckPending = false
    var ticks = 0
    let engine: KidSafeEngine
    /// Tout l'état du service est lu et modifié sur cette file.
    let queue = DispatchQueue(label: "yamoxy.service")

    init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Ctx.dir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Ctx.dir.path)
        let file = YamoxyService.profilesFile(in: Ctx.dir)
        var store: ProfileStore
        if let s = try? ProfileStore.load(from: file) {
            store = s
        } else {
            if fm.fileExists(atPath: file.path) {
                // Fichier illisible ou d'une version plus récente : on le garde de côté, sans l'écraser.
                let aside = Ctx.dir.appendingPathComponent("profiles-illisible-\(Int(Date().timeIntervalSince1970)).json")
                try? fm.moveItem(at: file, to: aside)
                log("profiles.json illisible, mis de côté : \(aside.lastPathComponent)")
            }
            store = .fresh(catalog: .default, name: "Ce Mac")
            do { try store.save(to: file) } catch { log("profiles.json non enregistré : \(error)") }
        }
        logic = ServiceLogic(store: store)
        engine = KidSafeEngine(paths: KidSafePaths(supportDir: Ctx.dir))
    }

    var store: ProfileStore { logic.store }
    /// Compte à l'écran au dernier relevé (voir `syncScreenAccount`).
    var screenName: String?
    /// Qui était à l'écran, et quand : pour rattacher les blocages du journal à un compte (page du moniteur).
    var timeline = ScreenTimeline.load(from: YamoxyService.timelineFile(in: Ctx.dir))
    /// Compte auquel chaque site bloqué est rattaché : pas de fenêtre chez un compte pour l'action d'un autre.
    var blockOwners = BlockOwners.load(from: YamoxyService.blockOwnersFile(in: Ctx.dir))
    /// Blocages venus d'une session en arrière-plan : la page du moniteur les compte à leur compte.
    var backgroundBlocks = BackgroundBlocks.load(from: YamoxyService.backgroundBlocksFile(in: Ctx.dir))
    /// Dernière ligne du journal du service sur un blocage en arrière-plan, par site : une par période.
    var backgroundLogged: [String: Date] = [:]
    /// Essais hors root : compte à l'écran et sessions ouvertes imposés (commandes `console` et `sessions`).
    var testConsoleUID: UInt32?
    var testSessions: Set<UInt32>?
    var testNames: [UInt32: String] = [:]
    /// Prochain essai de téléchargement d'une liste manquante pour le compte à l'écran.
    var missingRetryAt: Date?
    /// Réglages appliqués : ceux du compte à l'écran (les siens s'il en a, sinon ceux du Mac).
    var catalog: Catalog { store.catalog(forAccount: screenName) }
    var endpoint: SystemStatus.Endpoint { .init(host: "127.0.0.1", port: port) }
    var configPath: String { BundledPrivoxy.installDir(supportDir: Ctx.dir).appendingPathComponent("config").path }

    /// Vrai si c'est notre Privoxy (et pas celui d'un compte) qui écoute sur ce port.
    func isOurs(port: Int) -> Bool {
        // Fin exacte de la ligne de commande : « /Users/x/Library/Application Support/Yamoxy/… » contient
        // aussi notre chemin, mais sans l'espace qui le précède.
        PrivoxyController.listenerCommand(port: port)?.hasSuffix(" " + configPath) == true
    }

    /// Refait les vérifications lentes à part, puis range le relevé, publie l'état et appelle `then` (sur `queue`).
    /// Une demande arrivée pendant un relevé en déclenche un nouveau : `then` voit toujours un relevé commencé
    /// après sa demande.
    func refreshProbe(then: (@Sendable () -> Void)? = nil) {
        if probing {
            probeAgain = true
            if let then { probeWaiters.append(then) }
            return
        }
        probing = true
        let port = self.port, endpoint = self.endpoint, config = configPath, started = controller != nil
        probeQueue.async { [self] in
            var up = false
            if started, PrivoxyController.isListening(host: "127.0.0.1", port: port),
               let command = PrivoxyController.listenerCommand(port: port) {
                // Fin exacte de la ligne de commande : c'est bien notre Privoxy qui écoute, pas celui d'un compte.
                up = command.hasSuffix(" " + config)
            }
            let proxyOK = SystemStatus.systemProxyPointsTo(endpoint)
            let fresh = Probe(privoxyUp: up, proxyOK: proxyOK, firefox: FirefoxPolicy.isInstalled)
            queue.async {
                self.probing = false
                // Le port a changé entre-temps (Privoxy relancé ailleurs) : ce relevé ne vaut plus, le suivant oui.
                if port == self.port { self.probe = fresh } else { self.probeAgain = true }
                self.publish()
                then?()
                self.runProbeAgainIfAsked()
            }
        }
    }

    private func runProbeAgainIfAsked() {
        guard probeAgain else { return }
        probeAgain = false
        let waiters = probeWaiters
        probeWaiters = []
        if waiters.isEmpty {
            refreshProbe()
        } else {
            let all: @Sendable () -> Void = { for waiter in waiters { waiter() } }
            refreshProbe(then: all)
        }
    }

    /// Fichiers de Privoxy à root, lisibles par tous (Privoxy tourne sous `nobody`), modifiables par root seul.
    func secure(_ confDir: URL) {
        for (tool, args) in [("/usr/sbin/chown", ["-R", "root:wheel", confDir.path]),
                             ("/bin/chmod", ["-R", "u+rwX,go+rX,go-w", confDir.path])] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            try? p.run()
            p.waitUntilExit()
        }
        secureLog(confDir)
    }

    /// Le journal des blocages est l'historique de navigation de tous les comptes : lisible par le service
    /// (root) et par Privoxy (`nobody`) seulement, jamais par les comptes du Mac.
    func secureLog(_ confDir: URL) {
        let file = BlockLog.logFile(confDir: confDir), dir = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        for (path, mode) in [(dir.path, 0o700), (file.path, 0o600)] {
            try? FileManager.default.setAttributes([.ownerAccountName: YamoxyService.privoxyUser, .groupOwnerAccountName: "wheel",
                                                    .posixPermissions: mode], ofItemAtPath: path)
        }
    }

    var logFile: URL? { installer.map { BlockLog.logFile(confDir: $0.confDir) } }

    /// Prépare les fichiers de Privoxy et le démarre sous `nobody`.
    func startPrivoxy() {
        // Port : celui que le service avait déjà (son fichier de réglages), s'il est libre ou tenu par notre
        // Privoxy. Le proxy du Mac et les relais des comptes pointent dessus : le garder d'un lancement à l'autre
        // (mise à jour de l'app, redémarrage) évite de couper internet le temps de tout rediriger.
        // Sinon, quand le service gère le proxy du Mac, le premier libre à partir de 8128 ; tant qu'il observe
        // seulement (tests), un port pris en haut de la plage (8199 en descendant), pour ne pas gêner les Privoxy
        // des comptes en 0.9.
        let current = FileManager.default.fileExists(atPath: configPath)
            ? SystemStatus.listenAddress(configFile: URL(fileURLWithPath: configPath)).port : nil
        // Réinstallation avant un redémarrage du Mac : le relais sans filtre laissé par la désinstallation est
        // arrêté, et son port repris, pour que les programmes qui l'ont mémorisé soient de nouveau filtrés.
        let relayPort = stopUninstallRelay()
        let why: String
        if let current, isOurs(port: current) || !PrivoxyController.isListening(host: "127.0.0.1", port: current) {
            port = current; why = "celui du lancement précédent"
        } else if let relayPort {
            port = relayPort; why = "repris au relais de désinstallation"
        } else if store.takesOverSystemProxy {
            port = BundledPrivoxy.freePort(preferred: BundledPrivoxy.port) ?? BundledPrivoxy.port; why = "premier libre"
        } else {
            port = BundledPrivoxy.portRange.reversed().first { !PrivoxyController.isListening(host: "127.0.0.1", port: $0) } ?? 8199
            why = "premier libre en haut de la plage"
        }
        log("Port \(port) : \(why) (réglages : \(current.map(String.init) ?? "aucun"), relais : \(relayPort.map(String.init) ?? "aucun"))")
        do {
            // Le programme Privoxy déjà installé : s'il change avec cette version, un Privoxy resté en marche
            // doit être relancé pour l'utiliser. Sinon il est repris tel quel, sans coupure.
            let installedBinary = BundledPrivoxy.installDir(supportDir: Ctx.dir).appendingPathComponent("bin/privoxy")
            let before = Self.codeIdentity(installedBinary)
            guard let inst = try BundledPrivoxy.prepare(bundle: .main, supportDir: Ctx.dir, port: port) else {
                lastError = "Privoxy introuvable dans l'app"; log(lastError!); return
            }
            try BundledPrivoxy.setPort(port, configFile: inst.configFile)
            if Ctx.isRoot { secure(inst.confDir) }
            installer = inst
            let c = PrivoxyController(binary: inst.privoxyBinary, configFile: inst.configFile, host: "127.0.0.1",
                                      port: port, useLaunchAgent: false)
            if Ctx.isRoot { c.extraArguments = ["--user", YamoxyService.privoxyUser] }
            c.detached = true
            c.onUnexpectedExit = { [weak self] in self?.queue.async { self?.privoxyDied() } }
            controller = c
            guard c.start() else { lastError = "Privoxy ne démarre pas"; log(lastError!); return }
            lastError = nil
            if c.adopted, before != nil, before != Self.codeIdentity(installedBinary) {
                log("Privoxy a changé avec cette version : relancé")
                _ = c.restart()
            } else if c.adopted {
                log("Privoxy déjà en marche sur le port \(port) : repris sans coupure")
            } else {
                log("Privoxy démarré sur le port \(port)")
            }
        } catch {
            lastError = "Préparation de Privoxy : \(error.localizedDescription)"; log(lastError!)
        }
    }

    /// Identité du code d'un programme signé (son « cdhash »). Deux constructions de l'app signent le même
    /// Privoxy avec un horodatage différent : les fichiers diffèrent, le code non. Sans signature : le contenu.
    static func codeIdentity(_ url: URL) -> Data? {
        var code: SecStaticCode?
        var info: CFDictionary?
        if SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
           SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
           let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data {
            return hash
        }
        return try? Data(contentsOf: url)
    }

    /// Compte dont la session est à l'écran (nil à la fenêtre d'ouverture de session). Hors root (dossier de
    /// test), le compte qui a lancé le service.
    static func consoleUID() -> UInt32? {
        guard Ctx.isRoot else { return getuid() }
        var uid: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) as String?, name != "loginwindow" else { return nil }
        return uid
    }

    /// Compte à l'écran pour la fenêtre « site bloqué » ; hors root, celui de la commande `console`.
    func alertScreenUID() -> UInt32? {
        Ctx.isRoot ? Self.consoleUID() : (testConsoleUID ?? getuid())
    }

    /// Nom court d'un compte ; hors root, celui de la commande `names` s'il y est.
    func accountName(uid: UInt32) -> String? {
        if !Ctx.isRoot, let name = testNames[uid] { return name }
        return getpwuid(uid).map { String(cString: $0.pointee.pw_name) }
    }

    /// Comptes dont la session est ouverte, à l'écran ou en arrière-plan.
    func openSessionUIDs() -> Set<UInt32> {
        if !Ctx.isRoot { return testSessions ?? [getuid()] }
        let info = SCDynamicStoreCopyValue(nil, "State:/Users/ConsoleUser" as CFString) as? [String: Any]
        return BlockOwners.openSessions(in: info)
    }

    /// Nom court du compte dont la session est à l'écran (nil à la fenêtre d'ouverture de session). Hors root
    /// (dossier de test), le compte qui a lancé le service, ou celui de la commande `screen`.
    func screenAccount() -> String? {
        if hasScreenOverride { return screenOverride }
        guard Ctx.isRoot else { return NSUserName() }
        var uid: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) as String?, name != "loginwindow" else { return nil }
        return name
    }

    /// Note le compte à l'écran dans la suite des changements ; n'écrit le fichier que s'il a changé.
    func noteScreen(_ account: String?) {
        guard !idle, timeline.record(account, at: Date()) else { return }
        try? timeline.save(to: YamoxyService.timelineFile(in: Ctx.dir))
    }

    /// Le filtrage suit le compte affiché à l'écran : si le parent a décoché « Filtrer ce compte » pour lui,
    /// Privoxy passe en simple relais (`toggle 0`, même adresse, listes gardées) ; sinon il filtre. Seule la
    /// config change : rien n'est téléchargé, aucune connexion n'est coupée. Sans effet si rien n'a changé.
    func syncScreenAccount() {
        guard !idle, let installer else { return }
        let account = screenAccount()
        let arrived = account != screenName
        screenName = account
        noteScreen(account)
        let unfiltered = !store.isFiltered(account: account)
        let report: PrivoxyInstaller.SwitchReport
        do { report = try installer.switchRules(to: catalog, relay: unfiltered) } catch {
            lastError = "Compte à l'écran : \(error.localizedDescription)"; log(lastError!)
            return
        }
        // Une liste cochée pour ce compte n'a jamais été téléchargée (échec précédent) : nouvel essai, pas en boucle.
        if !report.missing.isEmpty, !applying, missingRetryAt.map({ $0 <= Date() }) ?? true {
            missingRetryAt = Date().addingTimeInterval(10 * 60)
            log("Liste(s) à télécharger pour le compte à l'écran : \(report.missing.joined(separator: ", "))")
            reapply()
        }
        if unfiltered != screenUnfiltered {
            screenUnfiltered = unfiltered
            log(unfiltered ? "Compte \(account ?? "?") à l'écran : non filtré (choix du parent)"
                           : "\(account.map { "Compte \($0) à l'écran" } ?? "Fenêtre d'ouverture de session") : filtrage repris")
        } else if arrived, report.changed, !unfiltered {
            log("\(account.map { "Compte \($0) à l'écran" } ?? "Fenêtre d'ouverture de session") : "
                + "\(store.hasOwnRules(account: account) ? "ses réglages" : "réglages du Mac") appliqués")
        } else if !arrived, !report.changed {
            return
        }
        publish()
    }

    /// macOS prévient dès que le compte à l'écran change (ouverture de session, permutation rapide) : le
    /// filtrage est revu tout de suite, sans attendre le tic suivant.
    func watchScreenAccount() {
        guard Ctx.isRoot, screenWatch == nil else { return }
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        guard let watch = SCDynamicStoreCreate(nil, "app.kidsafe.KidSafe.service.screen" as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<Service>.fromOpaque(info).takeUnretainedValue().syncScreenAccount()
        }, &context) else { return }
        SCDynamicStoreSetNotificationKeys(watch, ["State:/Users/ConsoleUser"] as CFArray, nil)
        SCDynamicStoreSetDispatchQueue(watch, queue)
        screenWatch = watch
    }

    /// Un compte supprimé du Mac sort de la liste des comptes non filtrés : un nouveau compte du même nom
    /// repart filtré. Seulement si l'annuaire répond (sinon on ne conclut rien).
    func pruneUnfilteredAccounts() {
        guard Ctx.isRoot, !(store.unfilteredAccounts.isEmpty && store.accountsWithOwnRules.isEmpty), getpwnam("root") != nil else { return }
        for name in store.unfilteredAccounts where getpwnam(name) == nil {
            logic.store.setFiltered(true, account: name)
            log("Compte \(name) supprimé du Mac : retiré des comptes non filtrés")
            save()
        }
        for name in store.accountsWithOwnRules where getpwnam(name) == nil {
            logic.store.setOwnRules(false, account: name)
            log("Compte \(name) supprimé du Mac : ses réglages propres sont retirés")
            save()
        }
    }

    /// Nouvelles lignes du journal de Privoxy, pour la fenêtre « site bloqué ». Appelé dès que le journal
    /// grossit (`watchBlockLog`), et toutes les 2 s par sécurité.
    func pollBlocks() {
        // Même sans fenêtre « site bloqué » (réglage décoché), le journal est suivi : le moniteur en a besoin
        // pour compter au bon compte les relances d'une session en arrière-plan.
        guard !idle, catalog.filteringEnabled, let installer else {
            blockNotifier = nil; blockLogWatch?.cancel(); blockLogWatch = nil
            return
        }
        watchBlockLog(BlockLog.logFile(confDir: installer.confDir))
        guard let notifier = blockNotifier else {
            blockNotifier = BlockNotifier(confDir: installer.confDir)
            _ = blockNotifier?.poll()   // se place à la fin du journal : rien d'ancien n'est signalé
            return
        }
        let seen = notifier.pollAlertable()
        guard !seen.isEmpty else { return }
        let now = Date(), screen = alertScreenUID(), open = openSessionUIDs()
        let owners = blockOwners, background = backgroundBlocks
        var mine: Set<String> = []   // sites qui reviennent au compte à l'écran
        for s in seen {
            let owner = blockOwners.owner(of: s.match.key, screen: screen, open: open, now: now)
            guard let owner, owner != screen else { mine.insert(s.match.key); continue }
            // Site déjà demandé par un compte dont la session est restée ouverte : son navigateur le redemande.
            // Pas de fenêtre à l'écran, et le blocage est compté pour ce compte dans le moniteur.
            guard let name = accountName(uid: owner) else { continue }
            backgroundBlocks.note(host: s.entry.host, account: name, since: blockOwners.assignedAt(s.match.key), at: s.entry.date)
            if backgroundLogged[s.match.key].map({ now.timeIntervalSince($0) >= BlockNotifier.repeatInterval }) ?? true {
                backgroundLogged[s.match.key] = now
                log("Blocage venu d'une session en arrière-plan (compte \(owner)) : pas de fenêtre à l'écran, compté pour ce compte")
            }
        }
        if blockOwners != owners { try? blockOwners.save(to: YamoxyService.blockOwnersFile(in: Ctx.dir)) }
        if backgroundBlocks != background { try? backgroundBlocks.save(to: YamoxyService.backgroundBlocksFile(in: Ctx.dir)) }
        guard catalog.notifyBlocked, let screen,
              let m = notifier.choose(from: seen, now: now, eligible: { mine.contains($0.key) }) else { return }
        recentBlock = BlockAlert(site: m.site, reason: m.reason, key: m.key, at: now, uid: screen)
        // Les apps ouvertes viennent chercher ce blocage tout de suite, au lieu d'attendre leur minuterie.
        notify_post(YamoxyService.blockSignal)
    }

    /// Fait lire le journal de Privoxy dès qu'il grossit, pour que la fenêtre « site bloqué » suive le blocage
    /// de près. Le fichier remplacé ou supprimé : la surveillance est reposée au passage suivant de la minuterie.
    func watchBlockLog(_ file: URL) {
        guard blockLogWatch == nil else { return }
        let fd = open(file.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.extend, .write, .delete, .rename],
                                                              queue: queue)
        watch.setEventHandler { [weak self, weak watch] in
            guard let self, let watch else { return }
            if !watch.data.isDisjoint(with: [.delete, .rename]) {
                watch.cancel()
                if self.blockLogWatch === watch { self.blockLogWatch = nil }
            } else {
                self.pollBlocks()
            }
        }
        watch.setCancelHandler { close(fd) }
        blockLogWatch = watch
        watch.resume()
    }

    /// Privoxy s'est arrêté tout seul : relancé tout de suite, sans attendre la minuterie.
    func privoxyDied() {
        guard !idle, let c = controller, !c.childIsRunning else { return }
        restarts += 1
        log("Privoxy s'est arrêté : relancé (\(restarts))")
        _ = c.start()
        refreshProbe()
    }

    /// Applique les réglages du profil à Privoxy : filtrage actif → listes téléchargées et installées ;
    /// pause ou filtrage désactivé → Privoxy en simple relais.
    func reapply() {
        guard !idle, let installer else { return }
        screenName = screenAccount()
        noteScreen(screenName)
        let catalog = self.catalog
        // Les listes des autres comptes sont téléchargées aussi : changer de compte à l'écran ne télécharge rien.
        let others = store.allCatalogs
        guard catalog.filteringEnabled else {
            do { try engine.pause(catalog, installer: installer); lastError = nil; log("Filtrage en pause") }
            catch { lastError = "Pause : \(error.localizedDescription)"; log(lastError!) }
            return
        }
        guard !applying else { applyAgain = true; return }
        applying = true
        Task.detached { [self] in
            var failure: String?
            do {
                _ = try await engine.apply(catalog, others: others, installer: installer)
                _ = try engine.refreshServices(catalog, installer: installer)
            } catch {
                failure = "Listes : \(error.localizedDescription)"
            }
            let outcome = failure
            queue.async {
                self.applying = false
                // Désinstallé pendant que les listes s'appliquaient : on efface ce que ce travail a pu recréer.
                if self.uninstalled { self.removeFiles(); return }
                if self.suspended { return }
                if let outcome { self.lastError = outcome; log(outcome) }
                else { self.listsAppliedAt = Date(); self.lastError = nil; log("Listes appliquées") }
                if Ctx.isRoot, let dir = self.installer?.confDir { self.secure(dir) }
                if self.applyAgain { self.applyAgain = false; self.reapply() }
                // L'installation des listes réécrit la config en mode filtrant : on remet le relais si le compte
                // à l'écran n'est pas filtré.
                else { self.syncScreenAccount() }
                self.publish()
            }
        }
    }

    func save() {
        do { try store.save(to: YamoxyService.profilesFile(in: Ctx.dir)) }
        catch { lastError = "profiles.json : \(error.localizedDescription)"; log(lastError!) }
    }

    /// Met le proxy du Mac en accord avec `takesOverSystemProxy`.
    func syncProxy(removeIfOff: Bool = false, asked: Bool = false) {
        guard Ctx.isRoot, !proxyBusy else { return }
        let endpoint = self.endpoint, port = self.port
        if store.takesOverSystemProxy {
            // Exclusions du proxy choisies par le parent : remises quand elles changent.
            let bypass = catalog.advanced.bypassDomains
            let changed = bypass != pushedBypass
            guard probe.privoxyUp else { return }
            // Déjà appliqué (lu à chaque tour) : rien à écrire, et une erreur passée n'a plus cours.
            if probe.proxyOK, !changed { proxyRetryAfter = nil; proxyIgnored = false; noteProxy(nil); return }
            // Après un échec, on n'insiste pas : chaque réécriture fait recharger toute la configuration réseau du
            // Mac. Nouvel essai au bout de cinq minutes, ou tout de suite si le parent le demande (« Configurer »).
            if !asked, let wait = proxyRetryAfter, Date() < wait, !changed || pushedBypass == nil { return }
            // `networksetup` passe sur chaque réseau du Mac : jusqu'à 30 s. Fait à part, pour que le service
            // continue de répondre aux apps pendant ce temps.
            proxyBusy = true
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                guard changed || !SystemStatus.systemProxyPointsTo(endpoint) else {
                    queue.async { self.proxyBusy = false; self.proxyRetryAfter = nil; self.noteProxy(nil) }
                    return
                }
                // Déjà enregistré sur tous les réseaux, mais macOS ne l'applique pas (le Mac vient de changer de
                // réseau, ou une autre configuration a pris la main) : le réécrire n'y changerait rien.
                let all = SystemStatus.networkServices()
                if !changed, !asked, !all.isEmpty, Set(SystemStatus.servicesUsingProxy(endpoint, among: all)) == Set(all) {
                    queue.async {
                        self.proxyBusy = false
                        self.proxyRetryAfter = Date().addingTimeInterval(300)
                        self.proxyIgnored = true
                        self.noteProxy("Proxy du Mac : enregistré sur tous les réseaux, mais macOS ne l'applique pas")
                        self.publish()
                    }
                    return
                }
                SystemStatus.bypassDomains = bypass
                let err = SystemStatus.setSystemProxy(endpoint, enable: true, prompt: nil)
                // En root l'écriture réussit : un échec ici veut dire que macOS n'applique pas ce qui est enregistré.
                let saved = err != nil && !all.isEmpty
                    && Set(SystemStatus.servicesUsingProxy(endpoint, among: all)) == Set(all)
                queue.async {
                    self.proxyBusy = false
                    if let err {
                        if saved { self.pushedBypass = bypass }
                        self.proxyIgnored = saved
                        self.proxyRetryAfter = Date().addingTimeInterval(300)
                        self.noteProxy(saved ? "Proxy du Mac : enregistré sur tous les réseaux, mais macOS ne l'applique pas"
                                             : "Proxy du Mac : \(err)")
                    } else {
                        self.pushedBypass = bypass
                        self.probe.proxyOK = true
                        self.proxyIgnored = false
                        self.proxyRetryAfter = nil
                        self.noteProxy(nil)
                        log("Proxy du Mac dirigé vers le port \(port)")
                    }
                    self.publish()
                }
            }
        } else if removeIfOff {
            proxyBusy = true
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let pointed = SystemStatus.systemProxyPointsTo(endpoint)
                if pointed { _ = SystemStatus.setSystemProxy(endpoint, enable: false, prompt: nil) }
                queue.async {
                    self.proxyBusy = false
                    if pointed { self.probe.proxyOK = false; log("Proxy du Mac retiré") }
                    self.publish()
                }
            }
        }
    }

    /// Erreur du proxy du Mac : gardée pour l'état, écrite au journal seulement quand elle change.
    private func noteProxy(_ error: String?) {
        if let error {
            if lastError != error { log(error) }
            lastError = error
        } else if lastError?.hasPrefix("Proxy du Mac") == true {
            log("Proxy du Mac : de nouveau appliqué")
            lastError = nil
        }
    }

    /// Toutes les 15 s : Privoxy relancé s'il s'est arrêté, fin de pause, horaires des réseaux sociaux,
    /// rafraîchissement des listes, proxy du Mac, état publié.
    func tick() {
        guard !idle else { relaunchIfAppIsBack(); return }
        // Relevé frais d'abord, à part : Privoxy arrêté → relancé ; proxy du Mac déplacé → remis.
        refreshProbe { [self] in
            guard !idle else { return }
            if let c = controller, !probe.privoxyUp {
                restarts += 1
                log("Privoxy ne répond plus : redémarrage (\(restarts))")
                c.stop(timeout: 1)
                _ = c.start()
                refreshProbe()
            }
            syncProxy()
        }
        let now = Date()
        if catalog.pauseExpired(at: now) {
            logic.store.update(profileID: store.profile(forAccount: nil).id) { $0.filteringEnabled = true; $0.pausedUntil = nil }
            save()
            log("Fin de la pause")
            reapply()
        }
        // Éditeur de Privoxy ouvert pour une durée limitée : refermé à l'échéance.
        if let until = catalog.advanced.editorUntil, until <= now {
            logic.store.update(profileID: store.profile(forAccount: nil).id) { $0.advanced.editorUntil = nil }
            save()
            log("Éditeur de Privoxy refermé")
            reapply()
        }
        if let installer, catalog.filteringEnabled, (try? engine.refreshServices(catalog, installer: installer)) == true {
            // Un réseau social vient d'être bloqué par son horaire : on coupe ses connexions déjà ouvertes.
            let ids = Set(catalog.blockedServices(at: now).map(\.id))
            if !ids.isSubset(of: lastBlockedServiceIDs) { log("Horaire : réseau bloqué, Privoxy redémarré"); controller?.restart() }
            lastBlockedServiceIDs = ids
        }
        ticks += 1
        if ticks % 20 == 0, catalog.recordsBlocks, let logFile { BlockLog.trim(logFile) }   // toutes les 5 minutes
        if ticks % 20 == 0 { pruneUnfilteredAccounts() }
        syncScreenAccount()   // filet : macOS prévient déjà à chaque changement de compte à l'écran
        let hours = catalog.refreshHours
        if catalog.filteringEnabled, hours > 0, let last = listsAppliedAt, now.timeIntervalSince(last) > Double(hours) * 3600 { reapply() }
        publish()
        if Ctx.isRoot || Ctx.watchesVersion {
            if Ctx.isRoot { tidySessions() }   // à chaque tic (15 s) : un `ps`, quelques millisecondes
            // À chaque tic : tant que l'ancien service tourne après une mise à jour, la nouvelle app ne peut pas
            // lui parler (macOS refuse : sa signature ne correspond plus au fichier sur le disque).
            restartIfReplaced()
        }
    }

    /// L'app a disparu sans désinstallation (corbeille, `brew uninstall`) : le service se met en veille. Sans
    /// cela, le Mac redémarrerait avec un proxy pointant vers un service que macOS ne peut plus lancer.
    func suspendIfAppGone() -> Bool {
        guard presence.observe(present: AppPresenceWatch.isPresent(Bundle.main.bundleURL)) else { return false }
        log("App supprimée sans désinstallation (\(Bundle.main.bundlePath)) : le service se met en veille")
        if let err = suspend() {
            // Proxy non retiré : rien n'a été défait, nouvel essai après une nouvelle série de relevés.
            lastError = err; log(err)
            presence = AppPresenceWatch(needed: presence.needed)
            return false
        }
        quitOtherApps(requestedBy: .max)   // aucune app n'a demandé cette veille : toutes n'ont plus rien à piloter
        return true
    }

    /// Veille : le proxy du Mac est retiré et Privoxy laisse sa place, sur le même port, au relais sans filtre.
    /// Rien n'est effacé ni modifié sur le disque (réglages, mot de passe parent, listes) : ce n'est pas une
    /// désinstallation, que seul un parent peut demander.
    func suspend() -> String? {
        if Ctx.isRoot, SystemStatus.systemProxyPointsTo(endpoint),
           let err = SystemStatus.setSystemProxy(endpoint, enable: false, prompt: nil) {
            return "Veille : proxy du Mac non retiré (\(err))"
        }
        leaveRelay()
        suspended = true
        log("Veille : proxy du Mac retiré, réglages gardés")
        return nil
    }

    /// Au démarrage : l'app est à la corbeille. C'est le cas après un redémarrage du Mac, car macOS suit l'app
    /// là où elle a été déplacée et lance le service depuis la corbeille.
    /// - Aucun Yamoxy dans Applications : le parent a retiré l'app. Le service reste en veille, comme avant le
    ///   redémarrage, au lieu de reprendre le proxy du Mac. Si le Mac a redémarré avant la mise en veille, le proxy
    ///   pointe encore sur le filtre : il est retiré ici, pour ne pas couper internet.
    /// - Un Yamoxy est installé : le parent a remplacé l'app à la main. Ce service continue de filtrer, jusqu'à
    ///   ce que l'app installée refasse l'inscription (`ServiceRepair`).
    func standbyIfInTrash() -> Bool {
        guard AppPresenceWatch.isInTrash(Bundle.main.bundleURL) else { return false }
        let installed = URL(fileURLWithPath: "/Applications/\(Brand.name).app")
        if AppPresenceWatch.isPresent(installed), AppVersionWatch.isLaunchable(installed, expectedTeam: YamoxyService.teamID) {
            log("App à la corbeille (\(Bundle.main.bundlePath)), une autre est installée : le service continue de filtrer")
            return false
        }
        log("App à la corbeille (\(Bundle.main.bundlePath)) : le service reste en veille")
        if let err = suspend() { lastError = err; log(err); return false }
        return true
    }

    /// En veille, le service reste en mémoire (launchd ne peut pas relancer un programme supprimé). L'app est
    /// remise au même endroit : il s'arrête, launchd le relance sur cette app, et il reprend avec ses réglages.
    func relaunchIfAppIsBack() {
        guard suspended, AppPresenceWatch.isInstalled(Bundle.main.bundleURL),
              AppVersionWatch.isLaunchable(Bundle.main.bundleURL, expectedTeam: YamoxyService.teamID) else { return }
        log("App de retour : le service se relance")
        exit(0)
    }

    /// Relance dans leur session les Yamoxy restés sur une ancienne version, et arrête les Privoxy que la
    /// 0.9 faisait tourner dans les comptes (voir `SessionCleanup`).
    /// Premier relevé des sessions dès le démarrage : une session de compte standard restée sans Yamoxy
    /// est rouverte au premier tic, 15 secondes plus tard, au lieu d'attendre deux tics.
    func noteSessionsWithoutApp() {
        guard let out = Self.run("/bin/ps", SessionCleanup.psArguments) else { return }
        sessionsWithoutApp = SessionCleanup.sessionsWithoutApp(SessionCleanup.parse(out))
    }

    func tidySessions() {
        let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(Brand.name)")
        guard let replaced = (try? exe.resourceValues(forKeys: [.attributeModificationDateKey]))?.attributeModificationDate,
              let out = Self.run("/bin/ps", SessionCleanup.psArguments) else { return }
        let procs = SessionCleanup.parse(out)
        // Un Privoxy de la 0.9 devenu relais vers le nôtre reste en place : des programmes ouverts avant le passage
        // au service ont mémorisé son adresse. Il disparaît avec la session du compte.
        let relays = Set(procs.filter { p in
            SessionCleanup.legacyConfig(of: p).flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
                .flatMap(PrivoxyConfigEditor.forwardPort(in:)) == port
        }.map(\.pid))
        let plan = SessionCleanup.plan(procs, appExecutable: exe.path, replacedAt: replaced, now: Date(),
                                       takeover: store.takesOverSystemProxy, ownConfig: configPath, handled: relaunched, keep: relays,
                                       missingBefore: sessionsWithoutApp, isStandard: { !YamoxyService.isAdmin(uid: $0) })
        sessionsWithoutApp = SessionCleanup.sessionsWithoutApp(procs)
        for uid in plan.open {
            log("Compte \(uid) : session ouverte sans Yamoxy, app rouverte")
            let cmd = SessionCleanup.openCommand(uid: uid, app: Bundle.main.bundlePath)
            _ = Self.run(cmd[0], Array(cmd.dropFirst()))
            sessionsWithoutApp.remove(uid)   // deux relevés de suite avant un nouvel essai
        }
        for p in plan.relaunch {
            relaunched.insert(p.pid)
            let cmd = SessionCleanup.relaunchCommand(uid: p.uid, app: Bundle.main.bundlePath)
            log("Mise à jour : relance de l'app du compte \(p.uid) (processus \(p.pid))")
            // L'ancienne app d'abord (sinon deux geckos dans la barre des menus), sans lui laisser retirer le proxy.
            kill(p.pid, SIGTERM)
            for _ in 0..<15 where kill(p.pid, 0) == 0 { usleep(200_000) }
            _ = Self.run(cmd[0], Array(cmd.dropFirst()))
        }
        for p in plan.stop {
            log("Privoxy de la 0.9 arrêté dans le compte \(p.uid) (processus \(p.pid))")
            kill(p.pid, SIGTERM)
        }
    }

    /// L'app a été mise à jour, ou remplacée par une copie de la même version : le service s'arrête, launchd le
    /// relance sur la copie du disque. Seulement si elle est complète et signée par la même équipe (sinon le
    /// Mac resterait sans filtre).
    func restartIfReplaced() {
        guard versionWatch.observe(disk: AppVersionWatch.diskIdentity(of: Bundle.main.bundleURL)) else {
            // Nouvelle version vue une première fois : second relevé dans 3 s, sans attendre le prochain tic.
            if versionWatch.pending, !recheckPending {
                recheckPending = true
                queue.asyncAfter(deadline: .now() + 3) { [self] in
                    recheckPending = false
                    if !idle { restartIfReplaced() }
                }
            }
            return
        }
        // App incomplète (copie en cours) ou signée par une autre équipe : nouvel essai au prochain tic.
        guard AppVersionWatch.isLaunchable(Bundle.main.bundleURL, expectedTeam: YamoxyService.teamID) else { return }
        // Privoxy reste en marche : la nouvelle version du service le reprend, internet n'est pas coupé.
        log("App remplacée sur le disque (\(AppVersionWatch.diskVersion(of: Bundle.main.bundleURL) ?? "?")) : le service se relance, Privoxy reste en marche")
        exit(0)
    }

    static func run(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    func currentStatus() -> YamoxyService.Status {
        var s = YamoxyService.Status(
            version: Ctx.version, pid: getpid(), startedAt: Ctx.startedAt, updatedAt: Date(), port: port,
            privoxyListening: probe.privoxyUp, privoxyRestarts: restarts,
            profileName: store.profile(forAccount: nil).name, filteringEnabled: catalog.filteringEnabled,
            listsAppliedAt: listsAppliedAt, takesOverSystemProxy: store.takesOverSystemProxy,
            systemProxyOK: probe.proxyOK, lastError: lastError)
        s.proxyNotApplied = store.takesOverSystemProxy && !probe.proxyOK && proxyIgnored
        s.screenAccountUnfiltered = screenUnfiltered ? true : nil
        let now = Date()
        s.pausedUntil = catalog.filteringEnabled ? nil : catalog.pausedUntil
        s.blockedServices = catalog.filteringEnabled ? catalog.blockedServices(at: now).map(\.id) : []
        s.firefoxLocked = probe.firefox
        s.applyingLists = applying
        // En veille, plus aucun relevé : l'état dit ce qui est vrai, pas le dernier relevé d'avant la veille.
        if suspended { s.standby = true; s.privoxyListening = false; s.systemProxyOK = false }
        return s
    }

    func publish() {
        guard !idle else { return }
        do { try YamoxyService.write(currentStatus(), in: Ctx.dir) } catch { log("État non publié : \(error)") }
    }

    /// Une demande XPC (déjà sur `queue`).
    func handle(_ data: Data, client: ServiceClientInfo, session: inout ServiceSession) -> Data {
        var reply: ServiceReply
        if let request = try? ServiceReply.decoder.decode(ServiceRequest.self, from: data) {
            let result = logic.handle(request, client: client, session: &session)
            reply = result.reply
            switch request {
            case .status: break
            case .recentBlock:   // lu toutes les 2 s par chaque app : pas de ligne au journal
                reply.recentBlock = BlockAlert.visible(recentBlock, to: client.uid, consoleUID: alertScreenUID(), now: Date())
            default:
                log("Demande \(Self.name(request)) du compte \(client.uid) : \(reply.error?.rawValue ?? "ok")")
            }
            for effect in result.effects {
                // Après une désinstallation, le service n'écrit plus rien.
                if idle { break }
                switch effect {
                case .save: save()
                case .reapply, .refreshLists: reapply()
                case .proxy: refreshProbe { [self] in syncProxy(removeIfOff: true, asked: true) }
                case .screenAccount: syncScreenAccount()
                case .restartPrivoxy:
                    controller?.restart()
                    log("Privoxy redémarré à la demande")
                    refreshProbe()
                case .firefox(let on):
                    // Hors root (dossier de test), on ne touche pas aux réglages du Mac.
                    if let err = Ctx.isRoot ? FirefoxPolicy.setDirect(on) : "service de test : réglage du Mac non modifié" {
                        lastError = "Firefox : \(err)"; log(lastError!)
                        reply.error = .failed
                    } else {
                        probe.firefox = on
                    }
                case .clearLog:
                    if let logFile { BlockLog.clear(logFile); secureLog(logFile.deletingLastPathComponent().deletingLastPathComponent()) }
                    // Le journal repart de zéro : l'historique des comptes à l'écran aussi.
                    timeline.reset(to: screenName, at: Date())
                    backgroundBlocks.reset()
                    try? backgroundBlocks.save(to: YamoxyService.backgroundBlocksFile(in: Ctx.dir))
                    try? timeline.save(to: YamoxyService.timelineFile(in: Ctx.dir))
                case .attachActivity:
                    reply.activity = ServiceActivity.make(entries: logFile.map(BlockLog.all) ?? [], timeline: timeline,
                                                          background: backgroundBlocks)
                case .attachLog(let limit):
                    reply.blocks = logFile.map { BlockLog.recent($0, limit: limit) } ?? []
                case .attachMonitor:
                    reply.monitor = ServiceMonitor(counters: Monitor.countersNow(host: "127.0.0.1", port: port), lists: engine.loadStatus())
                case .uninstall:
                    if let err = uninstall() { lastError = err; log(err); reply.error = .failed }
                    else { quitOtherApps(requestedBy: client.uid) }
                }
            }
            if !result.effects.isEmpty, !idle { publish() }
        } else {
            reply = logic.reply(client: client, session: session, at: Date(), error: .invalid)
        }
        reply.status = currentStatus()
        if reply.catalog != nil { reply.lists = engine.loadStatus() }
        return (try? ServiceReply.encoder.encode(reply)) ?? Data()
    }

    /// Nom de la demande pour le journal, sans son contenu (jamais de mot de passe dans le journal).
    static func name(_ r: ServiceRequest) -> String {
        switch r {
        case .status: return "status"
        case .unlock: return "unlock"
        case .lock: return "lock"
        case .setCatalog: return "setCatalog"
        case .setPassword: return "setPassword"
        case .setTakeover: return "setTakeover"
        case .setAdminsUnlocked(let on): return "setAdminsUnlocked(\(on))"
        case .setAccountFiltered(let account, let filtered): return "setAccountFiltered(\(account), \(filtered))"
        case .setAccountCatalog(let account, let catalog): return "setAccountCatalog(\(account), \(catalog == nil ? "retiré" : "réglages"))"
        case .refreshLists: return "refreshLists"
        case .restartPrivoxy: return "restartPrivoxy"
        case .setFirefoxLock(let on): return "setFirefoxLock(\(on))"
        case .activity: return "activity"
        case .blockLog: return "blockLog"
        case .clearBlockLog: return "clearBlockLog"
        case .monitor: return "monitor"
        case .recentBlock: return "recentBlock"
        case .importLegacy: return "importLegacy"
        case .uninstall: return "uninstall"
        }
    }

    /// Désinstallation : le proxy du Mac d'abord (jamais de proxy vers un Privoxy arrêté), puis la règle de
    /// Firefox, Privoxy et les fichiers du service. Après cela le service n'écrit plus rien ; l'app le
    /// désinscrit de macOS. Renvoie un message si le proxy n'a pas pu être retiré (rien d'autre n'est alors fait).
    func uninstall() -> String? {
        guard Ctx.isRoot else {
            // Dossier de test : on vide seulement ce dossier.
            leaveRelay()
            uninstalled = true
            removeFiles()
            return nil
        }
        if SystemStatus.systemProxyPointsTo(endpoint), let err = SystemStatus.setSystemProxy(endpoint, enable: false, prompt: nil) {
            return "Désinstallation : proxy du Mac non retiré (\(err))"
        }
        logic.store.takesOverSystemProxy = false
        if FirefoxPolicy.isInstalled { _ = FirefoxPolicy.setDirect(false) }
        leaveRelay()
        uninstalled = true
        removeFiles()
        log("Désinstallation : proxy retiré, fichiers supprimés")
        return nil
    }

    /// Dossier du relais de désinstallation (`UninstallRelay`) : celui du système, ou à côté du dossier de test.
    static var relayDir: URL {
        Ctx.isRoot ? UninstallRelay.systemDir
            : Ctx.dir.deletingLastPathComponent().appendingPathComponent(Ctx.dir.lastPathComponent + "-relais", isDirectory: true)
    }

    /// Désinstallation : Privoxy est remplacé, sur le même port, par un relais sans aucune règle, qui reste
    /// jusqu'au redémarrage du Mac. Si le relais ne peut pas être préparé, Privoxy est simplement arrêté.
    func leaveRelay() {
        let old = controller
        controller = nil
        let install = BundledPrivoxy.installDir(supportDir: Ctx.dir)
        guard let relay = try? UninstallRelay.prepare(binary: install.appendingPathComponent("bin/privoxy"),
                                                      templates: install.appendingPathComponent("templates"),
                                                      port: port, dir: Self.relayDir) else {
            old?.stop(timeout: 2)
            log("Relais non préparé, Privoxy arrêté")
            return
        }
        if Ctx.isRoot { relay.extraArguments = ["--user", YamoxyService.privoxyUser] }
        old?.stop(timeout: 2)
        log(relay.start(timeout: 4)
            ? "Relais sans filtre laissé sur le port \(port), jusqu'au redémarrage du Mac"
            : "Relais non démarré sur le port \(port)")
    }

    /// Arrête le relais resté d'une désinstallation. Renvoie son port une fois libre, pour que le service le
    /// reprenne : les programmes qui ont mémorisé cette adresse (ceux qui lisent le proxy à leur lancement)
    /// perdraient internet si le service s'installait ailleurs.
    func stopUninstallRelay() -> Int? {
        let dir = Self.relayDir
        guard let relayPort = UninstallRelay.leftoverPort(dir: dir) else { return nil }
        // On attend la fin des processus eux-mêmes, pas seulement la fermeture du port : sur un vrai Mac, une
        // sonde du port prise à cet instant a deux fois donné un résultat trompeur, et le service s'est installé
        // sur un autre port. Privoxy met parfois deux secondes à s'arrêter quand des connexions le traversent ;
        // le relais n'a rien à sauvegarder : arrêt forcé après une demi-seconde.
        let pattern = UninstallRelay.binary(in: dir).path + " "
        let relays = (Self.run("/usr/bin/pgrep", ["-f", pattern]) ?? "").split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 != getpid() }
        func alive() -> [pid_t] { relays.filter { kill($0, 0) == 0 || errno == EPERM } }
        for pid in relays { kill(pid, SIGTERM) }
        var forced = false
        var tenths = 0
        while !alive().isEmpty, tenths < 50 {
            if tenths == 5 { for pid in alive() { kill(pid, SIGKILL) }; forced = true }
            usleep(100_000); tenths += 1
        }
        // Processus disparus : le noyau a fermé leur port. Vérifié plusieurs fois, au cas où un autre programme
        // l'aurait pris entre-temps.
        var free = false
        for _ in 0..<30 {
            free = !PrivoxyController.isListening(host: "127.0.0.1", port: relayPort)
            if free { break }
            usleep(100_000)
        }
        try? FileManager.default.removeItem(at: dir)
        let gone = alive().isEmpty
        log("Relais de désinstallation arrêté (port \(relayPort), \(relays.count) processus\(forced ? ", arrêt forcé" : "")\(gone ? "" : ", encore en vie")\(free ? "" : ", port encore pris"))")
        return free ? relayPort : nil
    }

    /// Après une désinstallation : ferme les apps Yamoxy des autres sessions (voir `SessionCleanup.appsToQuit`).
    func quitOtherApps(requestedBy uid: UInt32) {
        guard Ctx.isRoot, let out = Self.run("/bin/ps", SessionCleanup.psArguments) else { return }
        let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(Brand.name)").path
        for p in SessionCleanup.appsToQuit(SessionCleanup.parse(out), appExecutable: exe, requestedBy: uid) {
            log("Désinstallation : app du compte \(p.uid) fermée (processus \(p.pid))")
            kill(p.pid, SIGTERM)
        }
    }

    /// Supprime le dossier du service (réglages, listes, Privoxy). Rappelé à la fin d'un travail encore en cours
    /// au moment de la désinstallation, qui a pu y réécrire des fichiers.
    func removeFiles() {
        try? FileManager.default.removeItem(at: Ctx.dir)
    }

    /// Tests seulement (dossier de test, hors root) : `pause 30`, `resume`, `block d`, `unblock d`, `refresh`,
    /// `lists a,b`, `restart`, `relaunch` (fin du service comme après une mise à jour : Privoxy reste en marche).
    func readTestCommands() {
        let me = ServiceClientInfo(uid: getuid(), isAdmin: true, account: NSUserName())
        var session = ServiceSession()
        // `as child` : les commandes suivantes viennent d'un compte standard (« enfant ») ; `as parent` : retour.
        let child = ServiceClientInfo(uid: 502, isAdmin: false, account: "enfant")
        var childSession = ServiceSession()
        var asChild = false
        while let line = readLine() {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let cmd = parts.first else { continue }
            let arg = parts.count > 1 ? parts[1] : ""
            queue.sync {
                var c = catalog
                var request: ServiceRequest?
                switch cmd {
                case "pause": c.filteringEnabled = false; c.pausedUntil = Date().addingTimeInterval(Double(arg) ?? 30); request = .setCatalog(c)
                case "resume": c.filteringEnabled = true; c.pausedUntil = nil; request = .setCatalog(c)
                case "block": if !c.blockedDomains.contains(arg) { c.blockedDomains.append(arg) }; request = .setCatalog(c)
                case "unblock": c.blockedDomains.removeAll { $0 == arg }; request = .setCatalog(c)
                case "refresh": request = .refreshLists
                case "restart": request = .restartPrivoxy
                case "lists":   // listes cochées, par identifiant : `lists ads,adult,security`
                    let ids = Set(arg.split(separator: ",").map(String.init))
                    for i in c.categories.indices { c.categories[i].enabled = ids.contains(c.categories[i].id) }
                    request = .setCatalog(c)
                case "recent":
                    let a = alertScreenUID().flatMap { BlockAlert.visible(recentBlock, to: $0, consoleUID: $0, now: Date()) }
                    log("Test : dernier blocage à montrer : \(a.map { "\($0.site) (\($0.reason))" } ?? "aucun")")
                case "relaunch": log("Test : fin du service, Privoxy reste en marche"); exit(0)
                case "activity":   // blocages comptés par compte, dans le journal du service
                    let a = ServiceActivity.make(entries: logFile.map(BlockLog.all) ?? [], timeline: timeline, background: backgroundBlocks)
                    let parts = a.accounts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.total)" }
                    log("Test : blocages : tout \(a.all.total) ; " + (parts.isEmpty ? "aucun compte" : parts.joined(separator: " ; ")))
                case "console":    // compte à l'écran pour la fenêtre « site bloqué » : `console 502`
                    testConsoleUID = UInt32(arg)
                case "names":      // noms des comptes d'essai : `names 501=camille,502=lou`
                    for pair in arg.split(separator: ",") {
                        let w = pair.split(separator: "=")
                        if w.count == 2, let uid = UInt32(w[0]) { testNames[uid] = String(w[1]) }
                    }
                case "sessions":   // sessions ouvertes : `sessions 501,502`
                    testSessions = Set(arg.split(separator: ",").compactMap { UInt32($0) })
                case "screen":   // compte à l'écran imposé : `screen lou`, `screen -` (fenêtre de connexion)
                    hasScreenOverride = true
                    screenOverride = arg == "-" || arg.isEmpty ? nil : arg
                    syncScreenAccount()
                case "account":   // `account lou off` : ne plus filtrer ce compte ; `account lou on`
                    let words = arg.split(separator: " ").map(String.init)
                    if words.count == 2 { request = .setAccountFiltered(account: words[0], filtered: words[1] != "off") }
                case "own", "ownblock", "ownallow", "ownlists":   // réglages propres d'un compte
                    let words = arg.split(separator: " ").map(String.init)
                    guard words.count == 2 else { break }
                    var own = store.catalog(forAccount: words[0])
                    switch cmd {
                    case "own": request = .setAccountCatalog(account: words[0], catalog: words[1] == "off" ? nil : own)   // `own lou on`
                    case "ownblock": own.blockedDomains.append(words[1]); request = .setAccountCatalog(account: words[0], catalog: own)
                    case "ownallow": own.allowlist.append(words[1]); request = .setAccountCatalog(account: words[0], catalog: own)
                    default:   // `ownlists lou ads,adult`
                        let ids = Set(words[1].split(separator: ",").map(String.init))
                        for i in own.categories.indices { own.categories[i].enabled = ids.contains(own.categories[i].id) }
                        request = .setAccountCatalog(account: words[0], catalog: own)
                    }
                case "uninstall": request = .uninstall
                case "as": asChild = arg == "child"
                case "password": request = .setPassword(arg.isEmpty ? nil : arg)   // `password` seul : le supprimer
                case "unlock": request = .unlock(password: arg)
                case "lock": request = .lock
                case "can": request = .status   // ce que ce compte peut faire : voir la ligne « Test : … peut modifier »
                default: log("Test : commande inconnue « \(cmd) »")
                }
                guard let request, let data = try? ServiceReply.encoder.encode(request) else { return }
                let answer = asChild ? handle(data, client: child, session: &childSession) : handle(data, client: me, session: &session)
                guard ["can", "password", "unlock", "lock"].contains(cmd) || asChild,
                      let r = try? ServiceReply.decoder.decode(ServiceReply.self, from: answer) else { return }
                // Jamais le mot de passe lui-même : seulement ce que le service a répondu.
                log("Test : \(asChild ? "enfant" : "parent"), \(cmd) : \(r.error.map { "refusé (\($0))" } ?? "accepté") ; "
                    + "mot de passe \(r.hasPassword ? "oui" : "non"), peut modifier \(r.canModify ? "oui" : "non")")
            }
        }
    }

    func shutdown() {
        log("Arrêt du service")
        // Le Mac s'éteint alors que l'app vient d'être supprimée, avant la mise en veille : macOS ne relancera
        // pas le service au démarrage suivant. Le proxy du Mac est retiré maintenant, sinon il pointerait sur un
        // filtre absent : plus d'internet dans les navigateurs.
        if Ctx.isRoot, !idle, !AppPresenceWatch.isPresent(Bundle.main.bundleURL) {
            // Pendant l'extinction du Mac, le proxy appliqué n'est plus lisible : on lit les réglages enregistrés.
            if SystemStatus.servicesUsingProxy(endpoint).isEmpty {
                log("Arrêt sans l'app : aucun réseau du Mac ne passe par le filtre")
            } else {
                let err = SystemStatus.setSystemProxy(endpoint, enable: false, prompt: nil)
                log(err.map { "Arrêt sans l'app : proxy du Mac non retiré (\($0))" } ?? "Arrêt sans l'app : proxy du Mac retiré, réglages gardés")
            }
        }
        controller?.stop(timeout: 2)
        // Désinstallé : un téléchargement de listes encore en cours a pu recréer le dossier juste après sa suppression.
        if uninstalled { removeFiles() }
        exit(0)
    }
}

// MARK: - XPC

/// Une connexion d'un client : son identité (donnée par macOS) et son déverrouillage.
final class Peer: NSObject, YamoxyServiceXPC, @unchecked Sendable {
    let service: Service
    let client: ServiceClientInfo
    var session = ServiceSession()

    init(service: Service, uid: uid_t) {
        self.service = service
        client = ServiceClientInfo(uid: uid, isAdmin: YamoxyService.isAdmin(uid: uid),
                                   account: getpwuid(uid).map { String(cString: $0.pointee.pw_name) })
    }

    func send(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        service.queue.async { [self] in reply(service.handle(request, client: client, session: &session)) }
    }
}

final class Listener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let service: Service
    init(service: Service) { self.service = service }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // macOS vérifie la signature du programme appelant : sans le Developer ID de Yamoxy, ses messages
        // n'arrivent jamais jusqu'ici.
        connection.setCodeSigningRequirement(YamoxyService.signingRequirement)
        connection.exportedInterface = NSXPCInterface(with: YamoxyServiceXPC.self)
        connection.exportedObject = Peer(service: service, uid: connection.effectiveUserIdentifier)
        connection.resume()
        return true
    }
}

/// Démarrage hors du fil principal isolé : les gestionnaires (signaux, minuterie, XPC) tournent sur `service.queue`.
func runService() -> Never {
    let service = Service()
    log("YamoxyService \(Ctx.version) démarre (root : \(Ctx.isRoot), dossier : \(Ctx.dir.path))")

    for sig in [SIGTERM, SIGINT] { signal(sig, SIG_IGN) }
    var signalSources: [DispatchSourceSignal] = []
    for sig in [SIGTERM, SIGINT] {
        let src = DispatchSource.makeSignalSource(signal: sig, queue: service.queue)
        src.setEventHandler { service.shutdown() }
        src.resume()
        signalSources.append(src)
    }

    service.queue.async {
        service.startPrivoxy()
        if service.standbyIfInTrash() { return }
        service.publish()
        // Proxy du Mac vérifié dès le démarrage, sans attendre la première minuterie.
        service.refreshProbe { service.syncProxy() }
        service.reapply()
        if Ctx.isRoot { service.noteSessionsWithoutApp() }
        service.watchScreenAccount()
    }
    let timer = DispatchSource.makeTimerSource(queue: service.queue)
    timer.schedule(deadline: .now() + 15, repeating: 15)
    timer.setEventHandler { service.tick() }
    timer.resume()
    let blockTimer = DispatchSource.makeTimerSource(queue: service.queue)
    blockTimer.schedule(deadline: .now() + 5, repeating: 2, leeway: .milliseconds(500))
    // Le même battement surveille la présence de l'app : supprimée, le proxy du Mac ne doit pas rester longtemps
    // dirigé vers un filtre que macOS ne relancera plus.
    blockTimer.setEventHandler { if !service.idle, !service.suspendIfAppGone() { service.pollBlocks() } }
    blockTimer.resume()

    // Dossier de test (hors root) : pas de XPC. Les mêmes demandes arrivent par l'entrée standard, une par ligne.
    if !Ctx.isRoot { Thread.detachNewThread { service.readTestCommands() } }

    // XPC : seulement pour le vrai service (le nom Mach est déclaré dans son fichier launchd).
    var xpc: (NSXPCListener, Listener)?
    if Ctx.isRoot {
        let delegate = Listener(service: service)
        let listener = NSXPCListener(machServiceName: YamoxyService.label)
        listener.delegate = delegate
        listener.resume()
        xpc = (listener, delegate)
    }
    withExtendedLifetime((signalSources, timer, blockTimer, xpc)) { keepMainThreadAlive() }
}

/// Garde le fil principal en vie, dans sa boucle d'événements, au lieu de `dispatchMain()` qui le termine.
/// Sous macOS 14, une fois le fil principal terminé, un fil de travail pouvait hériter de sa boucle d'événements
/// (CoreFoundation la retrouve par l'adresse du fil, réutilisée) : `Process.waitUntilExit()` y tournait alors à
/// vide sans fin. Vu dans le service après une mise à jour de l'app : un cœur à 100 % et plus aucun relevé.
func keepMainThreadAlive() -> Never {
    // Sans source, la boucle rendrait la main aussitôt.
    RunLoop.main.add(Port(), forMode: .default)
    while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
}

runService()
