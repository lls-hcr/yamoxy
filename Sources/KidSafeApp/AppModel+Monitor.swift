import AppKit
import Foundation
import KidSafeCore

/// Moniteur : mini-fenêtre de statistiques et page détaillée. Rien ne tourne quand la fenêtre est fermée.
extension AppModel {

    func openMonitor() {
        // Le journal des sites bloqués alimente « dernier blocage » et la page détaillée.
        if !catalog.recordsBlocks,
           confirm(title: L("mon.enableLog.title"), message: L("mon.enableLog.message"), ok: L("mon.enableLog.ok"), style: .informational) {
            setLogBlocked(true)
        }
        openMonitorHandler?()
        refreshMonitor()
    }

    var domainsOnListsNow: Int { Monitor.domainsOnLists(status: status, catalog: catalog, at: now) }

    /// Appelé toutes les 5 s tant que la fenêtre du moniteur est ouverte.
    func refreshMonitor() {
        if viaService { serviceRefreshMonitor(); return }
        loadEvents()
        guard let e = endpoint else { return }
        let file = blockLogFile
        Task {
            let counters = await Monitor.counters(host: e.host, port: e.port)
            let last = file.flatMap { BlockLog.recent($0, limit: 1).first }
            self.monitorCounters = counters
            self.monitorLastBlock = last
        }
    }

    /// Guide d'utilisation (page locale, dans la langue de l'app).
    func openGuide() {
        let out = engine.paths.supportDir.appendingPathComponent("guide.html")
        guard let html = UserGuide.html(version: versionLabel),
              (try? FileManager.default.createDirectory(at: engine.paths.supportDir, withIntermediateDirectories: true)) != nil,
              (try? html.write(to: out, atomically: true, encoding: .utf8)) != nil else {
            if let url = URL(string: "https://github.com/lls-hcr/yamoxy#readme") { NSWorkspace.shared.open(url) }
            return
        }
        NSWorkspace.shared.open(out)
    }

    /// Génère la page détaillée (fichier HTML autonome) et l'ouvre dans le navigateur.
    /// `open` : ouvre la page dans le navigateur. Faux pour le bouton « Actualiser » de la page :
    /// le fichier est réécrit sur place et la page se recharge elle-même.
    /// `account` : compte dont la page montre d'abord les blocages (bouton « Par compte » du moniteur).
    func openDashboard(open: Bool = true, account: String? = nil) {
        guard !monitorBusy, let e = endpoint else { return }
        // « Actualiser » recrée la page sur place : elle garde le compte choisi à l'ouverture.
        if open { dashboardAccount = account }
        let wanted = dashboardAccount
        // Avec le service, le journal est tenu par lui : il envoie les blocages comptés, pour tout le Mac et par
        // compte. C'est l'activité de tous les comptes : le mot de passe parent est demandé s'il y en a un.
        var activity: ServiceActivity?
        if viaService, catalog.recordsBlocks, child.reply?.canModify == true || requireUnlock() {
            activity = child.call(.activity, timeout: 15)?.activity
        }
        let names = macAccounts.map { (short: $0.name, full: $0.fullName) }
        monitorBusy = true
        let file = blockLogFile, dir = confDir, domains = domainsOnListsNow, logOn = catalog.recordsBlocks
        let out = engine.paths.supportDir.appendingPathComponent("dashboard.html"), version = appVersion
        let events = EventLog.load(eventsFile).reversed().map { $0 }
        Task.detached {
            let counters = await Monitor.counters(host: e.host, port: e.port)
            let entries = file.map(BlockLog.all) ?? []
            let index = dir.map { Monitor.CategoryIndex(confDir: $0) }
            var summary = Monitor.summarize(entries, index: index)
            var accounts: [(name: String, summary: Monitor.Summary)] = []
            var selected = 0
            if let activity {
                summary = Monitor.summary(from: activity.all, index: index)
                // Tous les comptes du Mac, dans l'ordre des Réglages, même sans blocage : le choix est toujours là.
                // Puis ceux qui n'existent plus. Un Mac à un seul compte n'a pas de choix.
                let gone = activity.accounts.keys.filter { key in !names.contains { $0.short == key } }.sorted().map { (short: $0, full: $0) }
                let listed = (names.count > 1 ? names : []) + gone
                let none = Monitor.activity([])
                accounts = listed.map { ($0.full, Monitor.summary(from: activity.accounts[$0.short] ?? none, index: index)) }
                if let wanted, let i = listed.firstIndex(where: { $0.short == wanted }) { selected = i + 1 }
            }
            var input = Dashboard.Input(counters: counters, domainsOnLists: domains, summary: summary,
                                        logEnabled: logOn, version: version, events: events, accounts: accounts)
            input.selected = selected
            let html = Dashboard.html(input)
            let ok = (try? html.write(to: out, atomically: true, encoding: .utf8)) != nil
            await MainActor.run {
                self.monitorBusy = false
                if !ok { self.lastError = L("mon.error") } else if open { NSWorkspace.shared.open(out) }
            }
        }
    }
}
