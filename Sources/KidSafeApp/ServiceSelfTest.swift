import AppKit
import Foundation
import KidSafeCore

/// Diagnostic (KIDSAFE_SERVICE_SELFTEST) : l'interface complète, branchée sur le vrai service, fait par ses
/// propres fonctions ce qu'un parent ferait par des clics (bloquer un domaine, pause, listes, moniteur,
/// journal), vérifie le résultat dans Privoxy, remet tout comme avant, écrit un rapport et quitte.
/// À lancer avec KIDSAFE_SUPPORT_DIR (l'app déjà ouverte n'est pas fermée) et KIDSAFE_NO_ADOPT (le service
/// ne prend pas le proxy du Mac). Sans mot de passe parent dans le service : aucune fenêtre ne s'ouvre.
@MainActor
enum ServiceSelfTest {
    static let domain = "yamoxy-selftest.example"

    static func run(_ model: AppModel, report path: String?) async {
        var lines: [String] = []
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failures += 1 }
            lines.append("\(ok ? "[OK]    " : "[ÉCHEC] ") \(name)\(detail.isEmpty ? "" : " : \(detail)")")
        }
        func wait(_ seconds: Double, until done: @MainActor () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if done() { return true }
                try? await Task.sleep(for: .milliseconds(300))
            }
            return done()
        }
        func http(_ host: String) -> String {
            guard let port = model.endpoint?.port else { return "pas de port" }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "8", "-x", "http://127.0.0.1:\(port)", "http://\(host)/"]
            let pipe = Pipe()
            p.standardOutput = pipe
            guard (try? p.run()) != nil else { return "curl" }
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return out
        }
        /// Ce que le service dit vraiment, par une connexion neuve (pas ce que l'app croit).
        func truth() -> ServiceReply? { try? ServiceClient().send(.status, timeout: 5).get() }

        check("interface complète branchée sur le service", model.viaService)
        _ = await wait(8) { model.child.reply != nil }
        guard let first = model.child.reply, let status = first.status else {
            check("le service répond", false)
            finish(lines, failures, path)
            return
        }
        check("le service répond", true, "version \(status.version), port \(status.port), Privoxy \(status.privoxyListening ? "en marche" : "arrêté")")
        check("réglages lus depuis le service", first.catalog != nil && model.catalog == first.catalog)
        check("état des listes lu depuis le service", first.lists != nil && model.status == first.lists,
              "\(model.status.domainCounts.values.reduce(0, +)) domaines")
        check("ce compte peut modifier sans fenêtre", first.canModify && !model.isLocked, "mot de passe parent : \(first.hasPassword)")
        guard first.canModify else { finish(lines, failures, path); return }
        let before = first.catalog
        let proxyBefore = status.takesOverSystemProxy

        // Bloquer puis débloquer un domaine, comme dans Réglages → Domaines.
        check("domaine de test libre avant", http(domain) != "403", "réponse \(http(domain))")
        check("ajout d'un domaine bloqué", model.addBlocked(domain) && model.catalog.blockedDomains.contains(domain))
        check("le service a enregistré le domaine", truth()?.catalog?.blockedDomains.contains(domain) == true)
        let blocked = await wait(60) { http(domain) == "403" }
        check("Privoxy du service bloque le domaine", blocked, "réponse \(http(domain))")
        model.removeBlocked(domain)
        check("le service a retiré le domaine", truth()?.catalog?.blockedDomains.contains(domain) == false)
        let freed = await wait(60) { http(domain) != "403" }
        check("Privoxy du service ne le bloque plus", freed, "réponse \(http(domain))")

        // Pause temporaire puis reprise, comme dans le menu. Pas si le service filtre vraiment le Mac en ce moment.
        if proxyBefore {
            lines.append("[SAUTÉ]  pause et reprise : le service filtre le Mac en ce moment")
        } else {
            model.pause(for: 30)
            let paused = truth()?.status
            check("pause enregistrée par le service", paused?.filteringEnabled == false && paused?.pausedUntil != nil && !model.catalog.filteringEnabled)
            check("l'app n'annonce plus « Protection active » en pause", !model.isProtected)
            model.setFiltering(true)
            check("reprise du filtrage", truth()?.status?.filteringEnabled == true && model.catalog.filteringEnabled)
        }

        // Horaire d'un réseau social, comme dans Réglages → Réseaux sociaux : bloqué pendant une plage qui
        // contient maintenant, puis une plage qui ne le contient pas. Pas si le service filtre vraiment le Mac.
        if proxyBefore {
            lines.append("[SAUTÉ]  horaire d'un réseau social : le service filtre le Mac en ce moment")
        } else if let network = SocialService.all.first(where: { model.catalog.policy(for: $0.id).mode == .allowed }),
                  let host = network.domains.first {
            let saved = model.catalog.services
            check("\(network.name) libre avant", http(host) != "403", "réponse \(http(host))")
            model.setServiceMode(network.id, .blockedDuring)
            model.updateWindows(network.id) { $0 = [TimeWindow(days: TimeWindow.allDays, start: 0, end: 0)] }
            let on = await wait(40) { truth()?.status?.blockedServices.contains(network.id) == true }
            check("le service applique l'horaire (plage en cours)", on)
            let cut = await wait(60) { http(host) == "403" }
            check("Privoxy du service bloque \(network.name)", cut, "réponse \(http(host))")
            let parts = Calendar.current.dateComponents([.hour, .minute], from: Date())
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            model.updateWindows(network.id) { $0 = [TimeWindow(days: TimeWindow.allDays, start: (minute + 120) % 1440, end: (minute + 180) % 1440)] }
            let off = await wait(40) { truth()?.status?.blockedServices.contains(network.id) == false }
            check("hors de la plage, le service ne bloque plus", off)
            let open = await wait(60) { http(host) != "403" }
            check("Privoxy du service laisse passer \(network.name)", open, "réponse \(http(host))")
            _ = model.mutate(fast: true) { $0.services = saved }
        } else {
            lines.append("[SAUTÉ]  horaire d'un réseau social : aucun réseau en mode « autorisé »")
        }

        // Mise à jour des listes.
        model.refreshListsManually()
        check("mise à jour des listes demandée", model.lastError == nil || model.lastError == L("service.tooSoon", 0)
              || (model.lastError ?? "").contains(L("service.tooSoon", 1).prefix(20)), model.lastError ?? "acceptée")
        _ = await wait(90) { !model.isApplying }
        check("listes appliquées", !model.isApplying && model.status.lastApplied != nil)

        // Moniteur et journal.
        model.refreshMonitor()
        let counted = await wait(8) { model.monitorCounters != nil }
        check("compteurs du moniteur", counted, model.monitorCounters.map { "\($0.requests) requêtes, \($0.blocked) bloquées" } ?? "")
        let logging = model.catalog.advanced.logBlocked
        if !logging { model.setLogBlocked(true) }
        model.reloadBlockLog()
        try? await Task.sleep(for: .seconds(2))
        check("journal des blocages demandé au service", model.lastError == nil, "\(model.blockEntries.count) entrées")
        if !logging { model.setLogBlocked(false) }

        // Bouton « Vérifier ».
        model.checkSystemProxy()
        _ = await wait(5) { model.proxyActionStatus != nil && !model.proxyBusy }
        check("bouton Vérifier", model.proxyActionStatus != nil, model.proxyActionStatus?.text ?? "")

        // Rien n'a changé pour de bon.
        let after = truth()
        check("réglages du service remis comme avant", after?.catalog == before)
        check("le proxy du Mac n'a pas été pris", after?.status?.takesOverSystemProxy == proxyBefore)
        finish(lines, failures, path)
    }

    private static func finish(_ lines: [String], _ failures: Int, _ path: String?) {
        let text = (lines + ["", failures == 0 ? "RÉSULTAT : tout est passé" : "RÉSULTAT : \(failures) échec(s)"]).joined(separator: "\n") + "\n"
        if let path { try? text.write(toFile: path, atomically: true, encoding: .utf8) }
        print(text)
        exit(failures == 0 ? 0 : 1)
    }
}
