import AppKit
import Foundation
import KidSafeCore
import ServiceManagement

/// Compte administrateur sur un Mac où le service système est installé (`viaService`) : l'interface complète
/// reste la même, mais elle lit et modifie les réglages du Mac par le service. L'app ne lance aucun Privoxy,
/// ne touche pas au proxy, et le mot de passe parent est vérifié par le service.
extension AppModel {

    /// Fichiers de Privoxy du service (à root : lisibles, pas modifiables par les comptes).
    var serviceConfDir: URL { BundledPrivoxy.installDir(supportDir: YamoxyService.systemDir) }

    func startServiceMode() {
        viaService = true
        child.interval = 5
        child.onChange = { [weak self] in self?.absorbService() }
        child.onTick = { [weak self] in self?.repairServiceIfStranded() }
        child.onBlock = { BlockSplash.shared.show(.init(site: $0.site, reason: $0.reason, key: $0.key)) }
        child.start(minimalUI: false)
    }

    /// Reporte dans l'interface l'état rapporté par le service.
    func absorbService() {
        objectWillChange.send()   // mot de passe, verrou et « protégé » se lisent directement dans le lien
        let reply = child.reply, s = reply?.status
        let running = child.reachable && s?.privoxyListening == true
        let pointing = child.reachable && s?.systemProxyOK == true
        if privoxyRunning != running { privoxyRunning = running }
        if systemProxyOK != pointing { systemProxyOK = pointing }
        // Service injoignable : plus rien ne tourne, la roue « Mettre à jour les listes » ne doit pas rester figée.
        let applying = child.reachable && s?.applyingLists == true
        if isApplying != applying { isApplying = applying }
        if let s {
            if firefoxLocked != s.firefoxLocked { firefoxLocked = s.firefoxLocked }
        }
        // Dans les Réglages, le parent peut regarder les réglages propres d'un compte au lieu de ceux du Mac.
        if let name = editingAccount, !macAccounts.isEmpty, !macAccounts.contains(where: { $0.name == name }) { editingAccount = nil }
        if let c = editingAccount.flatMap({ reply?.accountCatalogs?[$0] }) ?? reply?.catalog, c != catalog { catalog = c }
        if let l = reply?.lists, l != status { status = l }
    }

    /// Après le lancement de l'app : reprise éventuelle des réglages de la 0.9, comptes du Mac, note de version.
    func serviceStartUp() {
        Task.detached {
            let accounts = MacAccount.all()
            let others = accounts.filter { !$0.isCurrent }.map(\.name)
            await MainActor.run {
                if self.otherAccounts != others { self.otherAccounts = others }
                if self.macAccounts != accounts { self.macAccounts = accounts }
            }
        }
        // « Installer » cliqué dans ce compte, accord donné pendant que l'app était fermée : même suite que
        // si elle avait été ouverte.
        if Self.prefs.bool(forKey: Self.installRequestedKey) {
            Self.prefs.removeObject(forKey: Self.installRequestedKey)
            Self.prefs.set(true, forKey: Self.adoptPendingKey)
        }
        // Passage au service en cours : la fenêtre reprend là où l'app s'était relancée.
        if Self.prefs.bool(forKey: Self.adoptPendingKey), Self.env["KIDSAFE_NO_ADOPT"] == nil {
            setupStep = .settings
            showServiceSetup()
        }
        // La première réponse du service dit s'il gère déjà le proxy du Mac.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.adoptServiceIfNeeded() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.announceUpdateIfNeeded() }
    }

    /// Captures (KIDSAFE_SHOTS_ALERTS) : interface complète branchée sur le service. `on` faux : retour à la 0.9.
    func loadDemoService(_ on: Bool = true, protection: ServiceProtection = .protected, locked: Bool = false,
                         unfiltered: [String] = [], ownRules: [String: Catalog] = [:]) {
        viaService = on
        guard on else { child.active = false; privoxyRunning = true; systemProxyOK = true; return }
        child.loadDemo(protection: protection, parentMode: !locked, minimalUI: false, catalog: catalog, unfiltered: unfiltered,
                       ownRules: ownRules)
        absorbService()
    }

    // MARK: - Mot de passe parent

    /// Demande le mot de passe parent et le fait vérifier par le service. Vrai si l'action peut continuer.
    /// `fresh` : redemandé même déverrouillé, le service l'exige pour changer ou supprimer le mot de passe.
    func serviceUnlock(fresh: Bool = false, reason: String? = nil) -> Bool {
        if child.reply?.canModify == true, !(fresh && hasPassword) { return true }
        // Changer ou supprimer le mot de passe : saisi à l'instant pour déverrouiller, il n'est pas redemandé.
        // La marge laisse au service, qui vérifie de son côté, le temps de recevoir la demande.
        if fresh, child.reply?.canModify == true, ParentLock.isFresh(lastPasswordProof, at: Date(), margin: 10) { return true }
        guard child.reachable else { lastError = L("service.unreachable"); objectWillChange.send(); return false }
        guard hasPassword else { lastError = L("service.refused"); objectWillChange.send(); return false }
        while true {
            let answer = askSecret(title: L("app.lock.title"), message: L(reason ?? (fresh ? "app.lock.confirm" : "app.lock.message")),
                                   ok: L(fresh ? "app.lock.confirmButton" : "app.lock.unlock"), extra: L("app.lock.forgot"))
            if answer.extra {
                if resetForgottenPassword() { return true }
                continue
            }
            guard let pw = answer.value else { objectWillChange.send(); return false }
            guard let r = child.call(.unlock(password: pw)) else {
                lastError = L("service.unreachable"); objectWillChange.send(); return false
            }
            switch r.error {
            case nil:
                now = Date()
                lastPasswordProof = now
                return true
            case .throttled:
                notice(L("child.throttled", max(1, Int((r.retryAfter ?? Date()).timeIntervalSinceNow.rounded(.up)))))
                return false
            default:
                NSSound.beep()
            }
        }
    }

    // MARK: - Réglages propres à un compte

    /// Comptes qui ont leurs propres listes, domaines et horaires (noms courts).
    var ownRulesAccounts: Set<String> { Set(viaService ? (child.reply?.accountCatalogs).map { Array($0.keys) } ?? [] : []) }

    /// Le compte affiché dans les Réglages, s'il a ses propres réglages.
    var editingOwnRules: String? { editingAccount.flatMap { ownRulesAccounts.contains($0) ? $0 : nil } }


    /// Les Réglages peuvent-ils montrer le choix du compte ? Avec le service, et plusieurs comptes.
    var canScopeSettings: Bool { viaService && !scopedAccounts.isEmpty }

    /// Comptes qui ont leur onglet dans les Réglages : ceux des enfants (voir `AccountTabs`).
    var scopedAccounts: [MacAccount] {
        let names = Set(AccountTabs.names(accounts: macAccounts.map { ($0.name, $0.isAdmin) }, ownRules: ownRulesAccounts))
        return macAccounts.filter { names.contains($0.name) }
    }

    func fullName(ofAccount name: String) -> String { macAccounts.first { $0.name == name }?.fullName ?? name }

    /// Choix du compte dont les Réglages montrent les listes, les réseaux sociaux et les domaines.
    func selectEditingAccount(_ name: String?) {
        guard name != editingAccount else { return }
        editingAccount = name
        lastError = nil
        absorbService()
    }

    /// Le compte reprend les réglages du Mac ; les siens sont effacés.
    func removeOwnRules(_ name: String) {
        guard viaService, ownRulesAccounts.contains(name) else { return }
        guard requireUnlock() else { return }
        guard confirm(title: L("scope.remove.title", fullName(ofAccount: name)), message: L("scope.remove.message"),
                      ok: L("scope.remove.ok"), style: .warning) else { return }
        guard servicePush(.setAccountCatalog(account: name, catalog: nil)) else { return }
        child.burst()
    }

    /// Le compte à l'écran n'est pas filtré : choix du parent (« Filtrer ce compte » décoché).
    var accountUnfiltered: Bool { viaService && child.protection == .accountUnfiltered }

    /// Comptes que le parent a choisi de ne pas filtrer (noms courts).
    var unfilteredAccounts: Set<String> { Set(viaService ? child.reply?.unfilteredAccounts ?? [] : []) }

    /// Case « Filtré » d'un compte, dans Réglages → Général. Le mot de passe parent est demandé s'il y en a un.
    func setAccountFiltered(_ name: String, _ filtered: Bool) {
        guard viaService, filtered == unfilteredAccounts.contains(name) else { return }
        guard requireUnlock() else { objectWillChange.send(); return }
        servicePush(.setAccountFiltered(account: name, filtered: filtered))
        child.burst()
        objectWillChange.send()
    }

    /// Les comptes administrateur du Mac sont dispensés du mot de passe parent (choix du parent, service seulement).
    var adminsUnlocked: Bool { viaService && child.reply?.adminsUnlocked == true }

    /// Cocher la dispense demande le mot de passe parent, même déverrouillé ; la décocher, non.
    func setAdminsUnlocked(_ on: Bool) {
        guard viaService, hasPassword, on != adminsUnlocked else { return }
        if on {
            didResetPassword = false
            guard serviceUnlock(fresh: true, reason: "app.lock.confirm.admins") else { objectWillChange.send(); return }
            // « Mot de passe oublié ? » a remplacé ou supprimé le mot de passe : la case reste telle quelle.
            if didResetPassword { didResetPassword = false; objectWillChange.send(); return }
        }
        servicePush(.setAdminsUnlocked(on))
        objectWillChange.send()
    }

    /// « Mot de passe oublié ? » : macOS authentifie un administrateur, puis l'outil du service, lancé en root,
    /// supprime le mot de passe parent. Le parent en choisit ensuite un nouveau, ou s'en passe.
    func serviceResetForgottenPassword() -> Bool {
        guard let tool = Bundle.main.url(forAuxiliaryExecutable: "YamoxyService")?.path else { return false }
        if let err = AdminShell.run([[tool, "reset-password"]], prompt: L("app.lock.forgotPrompt")) {
            if !AdminShell.isCancel(err) { notice(L("app.lock.forgotFailed")) }
            return false
        }
        _ = child.call(.status)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("app.lock.resetTitle")
        a.informativeText = L("service.reset.message")
        a.addButton(withTitle: L("app.lock.resetNew"))
        a.addButton(withTitle: L("service.reset.none"))
        if a.runModal() == .alertFirstButtonReturn { chooseNewPassword() }
        return child.reply?.canModify == true
    }

    // MARK: - Modifications

    func serviceMutate(_ change: (inout Catalog) throws -> Void) -> Bool {
        var copy = catalog
        do { try change(&copy) } catch {
            lastError = "\(error)"
            objectWillChange.send()
            return false
        }
        guard copy != catalog else { return true }
        // Vue d'un compte : une règle modifiée (liste, horaire, domaine, mode strict) est pour lui, et lui donne
        // ses propres réglages s'il suivait encore ceux du Mac. Le reste vaut pour le Mac.
        let rulesChanged = !catalog.hasSameRules(as: copy)
        let request: ServiceRequest
        if let account = editingAccount, editingOwnRules != nil || rulesChanged {
            request = .setAccountCatalog(account: account, catalog: copy)
        } else {
            request = .setCatalog(copy)
        }
        guard servicePush(request) else { return false }
        if copy.filteringEnabled { child.burst() }   // le service télécharge et réapplique les listes
        return true
    }

    /// Envoie une modification au service. Si le déverrouillage a expiré entre-temps, redemande le mot de passe.
    @discardableResult
    func servicePush(_ request: ServiceRequest) -> Bool {
        // Retirer le proxy de chaque réseau du Mac prend plusieurs secondes : la désinstallation répond plus tard.
        var timeout: TimeInterval = 5
        if case .uninstall = request { timeout = 30 }
        for attempt in 0..<2 {
            guard let r = child.call(request, timeout: timeout) else {
                lastError = L("service.unreachable")
                objectWillChange.send()
                return false
            }
            switch r.error {
            case nil:
                lastError = nil
                absorbService()
                return true
            case .locked where attempt == 0:
                // Mot de passe à changer ou à supprimer : la saisie a pu dater (fenêtres restées ouvertes), il est redemandé.
                var fresh = false
                var reason: String?
                if case .setPassword = request { fresh = hasPassword }
                if case .setAdminsUnlocked(true) = request { fresh = true; reason = "app.lock.confirm.admins" }
                guard serviceUnlock(fresh: fresh, reason: reason) else { objectWillChange.send(); return false }
            case .tooSoon:
                lastError = L("service.tooSoon", max(1, Int((r.retryAfter ?? Date()).timeIntervalSinceNow.rounded(.up))))
                return false
            case .failed:
                lastError = r.status?.lastError ?? L("service.refused")
                absorbService()
                return false
            default:
                lastError = L("service.refused")
                objectWillChange.send()
                return false
            }
        }
        return false
    }

    func serviceSetFirefoxLock(_ on: Bool) {
        // Le service pose la règle lui-même : pas de mot de passe administrateur.
        if servicePush(.setFirefoxLock(on)) {
            if on, firefoxLocked { notice(L("firefox.done")) }
            else if !on, !firefoxLocked, firefoxRunning { notice(L("firefox.removed")) }
        } else if let err = lastError {
            lastError = L("firefox.error", err)
        }
    }

    func serviceRefreshLists() {
        guard servicePush(.refreshLists) else { return }
        isApplying = true
        child.burst()
    }

    // MARK: - Proxy du Mac

    /// « Configurer » : le service prend en charge le proxy du Mac. « Retirer le proxy » : il le rend.
    func serviceConfigureProxy(_ enable: Bool) {
        guard !proxyBusy, requireUnlock() else { return }
        if !enable {
            guard confirm(title: L("app.alert.proxyOff.title"), message: L("app.alert.proxyOff.message"),
                          ok: L("app.alert.proxyOff.ok"), style: .warning) else { return }
        }
        proxyActionStatus = .progress(enable ? .settingProxy : .removingProxy)
        let begin = Date()
        let pushed = servicePush(.setTakeover(enable))
        let s = child.reply?.status, failure = pushed ? nil : (lastError ?? L("service.refused"))
        Task {
            await Self.waitMinimumProgress(since: begin)
            let running = s?.privoxyListening == true, pointing = s?.systemProxyOK == true
            self.proxyActionStatus = .result(enable ? .configure : .remove, at: Date(), privoxyRunning: running,
                                             systemProxyOK: pointing, error: failure, privoxyFailed: pushed && enable && !running)
            self.child.burst(for: 20)
        }
    }

    func serviceCheckProxy() {
        guard !proxyBusy else { return }
        proxyActionStatus = .progress(.checking)
        let begin = Date()
        let s = child.call(.status)?.status
        Task {
            await Self.waitMinimumProgress(since: begin)
            self.proxyActionStatus = .result(.check, at: Date(), privoxyRunning: s?.privoxyListening == true,
                                             systemProxyOK: s?.systemProxyOK == true)
        }
    }

    // MARK: - Moniteur et journal

    func serviceRefreshMonitor() {
        child.request(.monitor) { [weak self] r in
            guard let self, let m = r?.monitor else { return }
            self.monitorCounters = m.counters
            if m.lists != self.status { self.status = m.lists }
        }
        // Le dernier blocage vient du journal, réservé au parent déverrouillé.
        guard catalog.recordsBlocks, child.reply?.canModify == true else { return }
        child.request(.blockLog(limit: 1)) { [weak self] r in
            if let blocks = r?.blocks { self?.monitorLastBlock = blocks.first }
        }
    }

    func serviceReloadBlockLog() {
        guard child.reply?.canModify == true else { blockEntries = []; return }
        child.request(.blockLog(limit: 200)) { [weak self] r in self?.blockEntries = r?.blocks ?? [] }
    }

    // MARK: - Passage de la 0.9 au service

    /// Réglages de la 0.9 de ce compte, s'il y en a.
    private var legacyCatalog: Catalog? {
        guard FileManager.default.fileExists(atPath: engine.paths.catalogFile.path) else { return nil }
        return try? engine.loadCatalog()
    }

    /// Le service vient d'être installé et ne gère pas encore le proxy du Mac : il reprend les réglages de
    /// la 0.9 de ce compte (une seule fois), puis prend en charge le proxy. Chaque étape est affichée dans la
    /// fenêtre « Protéger tous les comptes » (`setupStep`).
    func adoptServiceIfNeeded() {
        guard viaService, Self.env["KIDSAFE_NO_ADOPT"] == nil else { return }
        // Seulement juste après l'accord donné dans « Protéger tous les comptes… » : jamais parce qu'un service
        // est déjà installé (sinon ouvrir l'app suffirait à déplacer le proxy du Mac, ou à annuler un
        // « Retirer le proxy » voulu par le parent).
        guard Self.prefs.bool(forKey: Self.adoptPendingKey) else { return }
        setupError = nil
        setupStep = .settings
        guard let r = child.call(.status), let s = r.status else { setupError = L("service.unreachable"); return }
        guard !s.takesOverSystemProxy else { finishServiceSetup(); return }
        // Un mot de passe existe déjà dans le service : rien n'est repris sans lui (bouton « Configurer »).
        guard r.canModify else { setupError = L("service.refused"); return }
        applySetupChoice()
        let legacy = legacyCatalog
        if !Self.prefs.bool(forKey: "serviceAdopted"), let legacy {
            guard child.call(.importLegacy(legacy))?.error == nil else { setupError = L("service.refused"); return }
        }
        Self.prefs.set(true, forKey: "serviceAdopted")
        // Dans l'ordre, pour que le Mac reste filtré tout du long, sans coupure :
        // 1. le service finit d'appliquer les listes reprises (le Privoxy de ce compte filtre pendant ce temps) ;
        // 2. le Privoxy de ce compte devient un relais vers le filtre du service, pour les programmes qui ont
        //    mémorisé son adresse (apps ouvertes avant, terminaux avec HTTPS_PROXY). Il n'est pas arrêté : un autre
        //    compte (`nobody`) ne peut pas reprendre son port tant que d'anciennes connexions traînent ;
        // 3. le proxy du Mac passe sur le filtre du service. Le relais existe déjà : le service, qui arrête les
        //    anciens filtres une fois le proxy repris, le laisse en place.
        let old = legacyPrivoxy
        let servicePort = s.port
        setupStep = .lists
        Task.detached {
            let probe = ServiceClient()
            defer { probe.invalidate() }
            try? await Task.sleep(for: .seconds(1))
            var end = Date().addingTimeInterval(180)
            while Date() < end, (try? probe.send(.status, timeout: 5).get())?.status?.applyingLists == true {
                try? await Task.sleep(for: .seconds(1))
            }
            await MainActor.run { self.setupStep = .handover }
            if let old {
                let options = legacy.map { PrivoxyConfigEditor.Options(catalog: $0) } ?? PrivoxyConfigEditor.Options()
                do {
                    try PrivoxyInstaller(confDir: old.config.deletingLastPathComponent(), configFile: old.config, privoxyBinary: old.binary)
                        .relay(to: servicePort, options: options)
                } catch {
                    // L'ancien filtre reste tel quel : il filtre encore, avec ses listes du moment.
                    NSLog("Yamoxy : ancien filtre non transformé en relais (%@)", error.localizedDescription)
                }
            }
            let failure: String? = await MainActor.run {
                guard let r = self.child.call(.setTakeover(true), timeout: 20) else { return L("service.unreachable") }
                return r.error == nil ? nil : L("service.refused")
            }
            if let failure { await MainActor.run { self.setupError = failure }; return }
            // Le service règle le proxy sur chaque réseau du Mac : jusqu'à une trentaine de secondes.
            end = Date().addingTimeInterval(90)
            var set = false
            while Date() < end, !set {
                set = (try? probe.send(.status, timeout: 5).get())?.status?.systemProxyOK == true
                if !set { try? await Task.sleep(for: .seconds(1)) }
            }
            let ok = set
            await MainActor.run {
                if ok { self.finishServiceSetup() } else { self.setupError = L("setup.error.proxy") }
            }
        }
    }

    /// Comptes décochés dans la fenêtre « Protéger tous les comptes », gardés jusqu'à ce que le service réponde
    /// (l'app peut être relancée entre-temps).
    static let setupUnfilteredKey = "setupUnfilteredAccounts"

    func setSetupFiltered(_ name: String, _ filtered: Bool) {
        if filtered { setupUnfiltered.remove(name) } else { setupUnfiltered.insert(name) }
    }

    /// Transmet au service les comptes à ne pas filtrer, choisis avant l'installation. Une seule fois.
    private func applySetupChoice() {
        let names = Set(Self.prefs.stringArray(forKey: Self.setupUnfilteredKey) ?? []).union(setupUnfiltered)
        NSLog("Yamoxy : choix de l'installation transmis au filtre, %d compte(s) sans filtre", names.count)
        for name in names.sorted() where macAccounts.isEmpty || macAccounts.contains(where: { $0.name == name }) {
            _ = child.call(.setAccountFiltered(account: name, filtered: false))
        }
        setupUnfiltered = []
        Self.prefs.removeObject(forKey: Self.setupUnfilteredKey)
    }

    /// Bouton « Régler les comptes… » en fin d'installation : les Réglages, sur le premier compte d'enfant.
    func openAccountSettings() {
        selectEditingAccount(scopedAccounts.first?.name)
        openSettings()
    }

    private func finishServiceSetup() {
        Self.prefs.removeObject(forKey: Self.adoptPendingKey)
        Self.prefs.removeObject(forKey: Self.installRequestedKey)
        setupError = nil
        setupStep = .done
        lastError = nil
        absorbService()
        child.burst()
    }

    /// Bouton « Réessayer » de la fenêtre, après une étape en échec.
    func retryServiceSetup() {
        if viaService { adoptServiceIfNeeded() } else { setupStep = nil; setupError = nil; startServiceInstall() }
    }

    /// Ouvre la fenêtre « Protéger tous les comptes de ce Mac ».
    func showServiceSetup() {
        Task.detached {
            let accounts = MacAccount.all()
            await MainActor.run { if self.macAccounts != accounts { self.macAccounts = accounts } }
        }
        openServiceSetupHandler?()
    }

    /// Présente la fenêtre d'office, une seule fois par compte : au premier lancement après le message de
    /// bienvenue, ou au lancement qui suit une mise à jour depuis la 0.9. Ensuite, l'offre reste en tête du menu.
    func offerServiceOnce() {
        guard canOfferService, ProcessInfo.processInfo.environment["KIDSAFE_SUPPORT_DIR"] == nil,
              !Self.prefs.bool(forKey: Self.offerSeenKey) else { return }
        // Noté seulement une fois la fenêtre affichée : une app quittée dans ses premières secondes la représentera.
        Self.prefs.set(true, forKey: Self.offerSeenKey)
        showServiceSetup()
    }

    /// Posé quand le parent accepte l'installation du service ; la reprise se fait au lancement suivant.
    static let adoptPendingKey = "serviceAdoptPending"
    /// Posé au clic sur « Installer », jusqu'à ce que le service réponde : l'accord peut venir bien plus tard,
    /// app ouverte ou non.
    static let installRequestedKey = "serviceInstallRequested"
    /// La fenêtre a déjà été présentée d'office une fois dans ce compte.
    static let offerSeenKey = "serviceOfferSeen"

    /// Le Privoxy que la 0.9 fait tourner dans ce compte, s'il écoute encore.
    private var legacyPrivoxy: (binary: URL, config: URL, host: String, port: Int)? {
        let dir = BundledPrivoxy.installDir(supportDir: engine.paths.supportDir)
        let config = dir.appendingPathComponent("config")
        guard FileManager.default.fileExists(atPath: config.path) else { return nil }
        let e = SystemStatus.listenAddress(configFile: config)
        guard PrivoxyController.listenerCommand(port: e.port)?.hasSuffix(" " + config.path) == true else { return nil }
        return (dir.appendingPathComponent("bin/privoxy"), config, e.host, e.port)
    }

    /// Le service est-il proposé dans ce compte ? (compte administrateur en 0.9, service pas encore installé)
    var canOfferService: Bool {
        if demoOfferService { return true }
        return !viaService && !Self.childMode && !Self.isToolMode && !YamoxyService.isInstalled && YamoxyService.isAdmin(uid: getuid())
            && Bundle.main.url(forAuxiliaryExecutable: "YamoxyService") != nil
    }

    /// Bouton « Installer » de la fenêtre « Protéger tous les comptes » : installe le service système. macOS
    /// demande une approbation dans Réglages Système ; le filtrage de ce compte continue pendant l'attente, puis
    /// l'app se relance et pilote le service.
    func startServiceInstall() {
        guard canOfferService, !serviceInstallBusy, requireUnlock() else { return }
        setupError = nil
        if setupUnfiltered.isEmpty { Self.prefs.removeObject(forKey: Self.setupUnfilteredKey) }
        else { Self.prefs.set(setupUnfiltered.sorted(), forKey: Self.setupUnfilteredKey) }
        // Trace sans nom de compte, pour vérifier après coup que le choix de la fenêtre a bien été gardé.
        NSLog("Yamoxy : installation demandée, %d compte(s) sur %d laissé(s) sans filtre", setupUnfiltered.count, macAccounts.count)
        let daemon = ServiceControl.daemon
        do { try daemon.register() } catch {
            // « Operation not permitted » : l'approbation manque encore, c'est le cas normal.
            if daemon.status != .requiresApproval && daemon.status != .enabled {
                setupError = L("service.offer.failed", error.localizedDescription)
                return
            }
        }
        if daemon.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        Self.prefs.set(true, forKey: Self.installRequestedKey)
        waitForServiceInstall()
    }

    /// Attend que le service réponde, sans limite de temps : tant que macOS garde la demande, un accord donné
    /// tard (mot de passe administrateur à retrouver, pause) est suivi comme un accord immédiat. Tant que le
    /// service n'a rien publié, chaque passage ne coûte qu'un test d'existence de fichier.
    private func waitForServiceInstall() {
        setupStep = .approval
        serviceInstallBusy = true
        serviceInstallNote = L("setup.card.waiting")
        serviceInstallTimer?.invalidate()
        serviceInstallTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.relaunching else { return }
                let installed = YamoxyService.isInstalled
                let answers = installed && ServiceClient().send(.status, timeout: 2).isSuccess
                guard YamoxyService.installWait(requested: true, installed: installed, answers: answers, pending: true) == .follow else { return }
                self.serviceInstallTimer?.invalidate()
                self.switchToService()
            }
        }
    }

    /// Au lancement, sans service : « Installer » avait été cliqué dans ce compte et macOS attend toujours
    /// l'accord. L'app reprend son attente, sans rouvrir de fenêtre. Si macOS n'a plus la demande, elle oublie.
    func resumeServiceInstallIfPending() {
        guard Self.prefs.bool(forKey: Self.installRequestedKey), canOfferService, !serviceInstallBusy,
              ProcessInfo.processInfo.environment["KIDSAFE_SUPPORT_DIR"] == nil else { return }
        let status = ServiceControl.daemon.status
        switch YamoxyService.installWait(requested: true, installed: YamoxyService.isInstalled, answers: false,
                                         pending: status == .requiresApproval || status == .enabled) {
        case .forget: Self.prefs.removeObject(forKey: Self.installRequestedKey)
        case .wait, .follow: waitForServiceInstall()
        }
    }

    /// Le service répond : l'app se relance sans rien retirer. À son lancement, elle pilote le service,
    /// qui reprend les réglages et le proxy (`adoptServiceIfNeeded`).
    private func switchToService() {
        serviceInstallNote = L("service.offer.done")
        Self.prefs.removeObject(forKey: Self.installRequestedKey)
        Self.prefs.set(true, forKey: Self.adoptPendingKey)
        relaunching = true
        do {
            try AppVersionWatch.scheduleRelaunch(app: Bundle.main.bundleURL, pid: ProcessInfo.processInfo.processIdentifier)
            NSApp.terminate(nil)
        } catch {
            relaunching = false
            serviceInstallBusy = false
            serviceInstallNote = nil
            setupError = L("service.offer.restart")
        }
    }

    // MARK: - Service qui n'est pas celui de l'app installée

    /// Cette app est-elle bien l'app installée ? Pas une copie ouverte depuis l'image disque ou la corbeille.
    static var isInstalledCopy: Bool {
        let path = Bundle.main.bundlePath
        return AppPresenceWatch.isInstalled(Bundle.main.bundleURL) && !path.hasPrefix("/Volumes/") && !path.contains("/AppTranslocation/")
    }

    /// Toutes les 5 s. Le service est en veille, arrêté alors que macOS le dit activé, ou c'est celui d'une
    /// version plus ancienne qui ne se met pas à jour : macOS le lance depuis une app qui n'est plus celle-ci
    /// (voir `ServiceRepair`). L'app d'un administrateur refait l'inscription, une fois par lancement : macOS
    /// lance alors le service de cette app, qui reprend avec ses réglages.
    func repairServiceIfStranded() {
        guard viaService, !Self.childMode, !Self.isToolMode, !serviceRepairTried, !relaunching, !serviceInstallBusy,
              !isInstallingUpdate, Self.isInstalledCopy,
              ProcessInfo.processInfo.environment["KIDSAFE_SUPPORT_DIR"] == nil else { return }
        let protection = child.protection
        let reason = ServiceRepair.suspicion(standby: child.reachable && protection == .problem(.standby),
                                             unreachable: !child.reachable && protection == .problem(.unreachable),
                                             serviceVersion: child.reachable ? child.reply?.status?.version : nil, appVersion: appVersion)
        guard let reason else {
            stranded = nil
            if serviceAwaitsApproval { serviceAwaitsApproval = false }
            return
        }
        if stranded?.reason != reason { stranded = (reason, Date()) }
        let lasting = Date().timeIntervalSince(stranded?.since ?? Date())
        guard lasting >= ServiceRepair.patience(for: reason) else { return }
        serviceRepairTried = true
        Task.detached {
            let daemon = ServiceControl.daemon
            let awaits = daemon.status == .requiresApproval
            if ServiceRepair.needed(reason, lasting: lasting, awaitsApproval: awaits, serviceRunning: Self.serviceProcessRunning(),
                                    isAdmin: YamoxyService.isAdmin(uid: getuid()), alreadyTried: false) {
                NSLog("Yamoxy : le service n'est pas celui de cette app (%@, %@), réinscription auprès de macOS",
                      "\(reason)", ServiceControl.describe(daemon.status))
                try? await daemon.unregister()
                try? await Task.sleep(nanoseconds: 500_000_000)
                do { try daemon.register() } catch { NSLog("Yamoxy : réinscription : %@", error.localizedDescription) }
                NSLog("Yamoxy : service réinscrit, état %@", ServiceControl.describe(daemon.status))
            }
            // macOS attend l'accord du parent (app mise à la corbeille puis Mac redémarré : l'inscription était
            // perdue) : le menu le dit, avec le bouton qui ouvre le bon réglage. Aucune fenêtre ne s'ouvre seule.
            let approval = daemon.status == .requiresApproval
            await MainActor.run { if self.serviceAwaitsApproval != approval { self.serviceAwaitsApproval = approval } }
        }
    }

    /// Un service Yamoxy tourne-t-il sur ce Mac ?
    nonisolated static func serviceProcessRunning() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", "YamoxyService"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return true }   // dans le doute, on ne touche à rien
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    // MARK: - Désinstallation

    /// Remet le Mac dans son état d'origine : le service retire le proxy, la règle de Firefox et ses fichiers,
    /// puis il est désinscrit de macOS ; l'app et les réglages de ce compte vont à la corbeille.
    func serviceUninstall() {
        guard requireUnlock() else { return }
        guard confirm(title: L("app.uninstall.title"), message: L("app.uninstall.message"),
                      ok: L("app.uninstall.ok"), style: .critical) else { return }
        guard servicePush(.uninstall) else {
            notice(L("service.uninstall.failed", lastError ?? ""))
            return
        }
        try? ServiceControl.daemon.unregister()
        _ = KidSafeUninstaller.perform(paths: engine.paths, endpoints: [], adminPrompt: nil)
        try? SMAppService.mainApp.unregister()
        let app = Bundle.main.bundleURL
        if app.pathExtension == "app" { NSWorkspace.shared.recycle([app]) { _, _ in } }
        notice(L("app.uninstall.done"))
        NSApp.terminate(nil)
    }
}

private extension Result {
    var isSuccess: Bool { if case .success = self { return true } else { return false } }
}
