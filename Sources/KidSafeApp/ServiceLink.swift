import AppKit
import KidSafeCore
import notify
import SwiftUI

/// Lien de l'app avec le service système : une connexion, l'état qu'il rapporte, et le déverrouillage par le
/// mot de passe parent (vérifié par le service, et propre à cette connexion).
/// Compte standard : l'app ne règle rien, elle affiche cet état et propose un « Mode parent ».
/// Compte administrateur : l'interface complète lit et modifie les réglages par ce lien.
@MainActor
final class ServiceLink: ObservableObject {
    /// Vrai quand l'app tourne avec l'interface minimale (compte standard).
    @Published var active = false
    @Published private(set) var reply: ServiceReply?
    @Published private(set) var reachable = true
    /// Lectures ratées d'affilée. Une réponse en retard (Mac chargé, changement de session) ne suffit pas à
    /// annoncer « le service ne répond pas » : il en faut trois, soit une trentaine de secondes.
    private var failures = 0
    private static let failuresBeforeUnreachable = 3
    /// Dernier message à montrer sous l'état (action refusée, mode parent expiré…).
    @Published var message: String?

    /// Une seule connexion : le déverrouillage du mode parent lui est attaché.
    private var client: ServiceClient?
    private var timer: Timer?
    private let queue = DispatchQueue(label: "yamoxy.child")
    /// États de démonstration (captures d'écran) : on n'interroge pas le vrai service.
    private var demo = false
    /// Appelé à chaque rafraîchissement (relance de l'app après une mise à jour).
    var onTick: () -> Void = {}
    /// Appelé quand la réponse du service ou sa disponibilité change.
    var onChange: () -> Void = {}
    /// Secondes entre deux lectures de l'état.
    var interval: TimeInterval = 10
    /// Appelé quand le service signale un site bloqué à montrer (fenêtre « site bloqué »).
    var onBlock: (BlockAlert) -> Void = { _ in }
    private var alertTimer: Timer?
    /// Abonnement au signal « un site vient d'être bloqué » du service (notify).
    private var blockSignal: Int32 = 0
    /// Rien d'antérieur au lancement de l'app, ni deux fois le même blocage.
    private var lastAlert = Date()
    private var alertPending = false

    /// Interface minimale seulement : à qui appartient le Privoxy du proxy du Mac quand ce n'est pas celui du
    /// service (un Yamoxy 0.9 d'un autre compte filtre encore). Lu en arrière-plan, jamais pendant l'affichage.
    @Published private(set) var legacy: ProxyOwner?
    /// Nom complet de ce compte, pour l'affichage.
    @Published private(set) var legacyName: String?

    /// État publié par le service dans son fichier, relu seulement quand il ne répond pas (mise à jour en cours).
    @Published private(set) var diskStatus: YamoxyService.Status?
    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    var protection: ServiceProtection {
        ServiceProtection.evaluate(reply, reachable: reachable, disk: diskStatus, appVersion: Self.appVersion,
                                   legacy: active ? legacy : nil)
    }
    var filteredByAccount: Bool { if case .protectedByAccount = protection { return true }; return false }
    var parentMode: Bool { reply?.canModify == true }
    var blockedServices: [SocialService] {
        let ids = Set(reply?.status?.blockedServices ?? [])
        return SocialService.all.filter { ids.contains($0.id) }
    }

    func start(minimalUI: Bool = true) {
        active = minimalUI
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(); self?.onTick() }
        }
        alertTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollBlockAlert() }
        }
        // Le service prévient dès qu'un site est bloqué : la fenêtre s'affiche sans attendre la minuterie, qui
        // reste là par sécurité.
        if !demo, blockSignal == 0 {
            notify_register_dispatch(YamoxyService.blockSignal, &blockSignal, .main) { [weak self] _ in
                Task { @MainActor in self?.pollBlockAlert() }
            }
        }
    }

    /// Le journal des blocages appartient au service : c'est lui qui dit s'il y a un site bloqué à montrer à ce
    /// compte. Une seule demande à la fois, et aucune tant que le service ne répond pas.
    private func pollBlockAlert() {
        guard !demo, reachable, reply != nil, !alertPending else { return }
        alertPending = true
        let client = connection()
        queue.async {
            let alert = (try? client.send(.recentBlock, timeout: 3).get())?.recentBlock
            Task { @MainActor in
                self.alertPending = false
                guard let alert, alert.at > self.lastAlert else { return }
                self.lastAlert = alert.at
                self.onBlock(alert)
            }
        }
    }

    /// Relit l'état, sans bloquer l'interface.
    func refresh() {
        guard !demo else { return }
        let client = connection()
        let minimal = active
        queue.async {
            let result = client.send(.status, timeout: 5)
            // Le service ne protège pas : le proxy du Mac passe peut-être par le Yamoxy d'un autre compte.
            var legacy: ProxyOwner?
            var name: String?
            let reply = try? result.get()
            if minimal, case .problem = ServiceProtection.evaluate(reply, reachable: reply != nil) {
                legacy = ProxyOwner.detect()
                if case .otherAccount(let account) = legacy?.owner { name = AppModel.fullName(of: account) }
            }
            Task { @MainActor in
                let changed = self.legacy != legacy
                self.legacy = legacy
                self.legacyName = name
                self.apply(result)
                if changed { self.onChange() }
            }
        }
    }

    private func connection() -> ServiceClient {
        if let client { return client }
        let c = ServiceClient()
        client = c
        return c
    }

    @discardableResult
    private func apply(_ result: Result<ServiceReply, ServiceClient.Failure>) -> ServiceReply? {
        switch result {
        case .success(let r):
            // On garde l'état, pas les charges utiles (journal, compteurs) ; l'heure de la réponse ne compte pas.
            var kept = r
            kept.blocks = nil
            kept.monitor = nil
            kept.recentBlock = nil
            let changed = !Self.same(reply, kept) || !reachable
            failures = 0
            reachable = true
            if diskStatus != nil { diskStatus = nil }
            reply = kept
            if changed { onChange() }
            return r
        case .failure:
            // Connexion perdue (service relancé, mise à jour) : la suivante repart de zéro, verrouillée.
            let before = protection
            client?.invalidate()
            client = nil
            failures += 1
            // Le service publie aussi son état dans un fichier : c'est lui qui dit si une mise à jour est en cours.
            let disk = YamoxyService.readStatus()
            if diskStatus != disk { diskStatus = disk }
            if reachable, failures >= Self.failuresBeforeUnreachable { reachable = false }
            if protection != before { onChange() }
            return nil
        }
    }

    private static func same(_ a: ServiceReply?, _ b: ServiceReply) -> Bool {
        guard var a else { return false }
        var b = b
        a.status?.updatedAt = .distantPast
        b.status?.updatedAt = .distantPast
        return a == b
    }

    private var burstTimer: Timer?
    private var burstUntil = Date.distantPast
    /// Lectures rapprochées pendant une action longue du service (mise à jour des listes, proxy).
    func burst(for seconds: TimeInterval = 30) {
        guard !demo else { return }
        burstUntil = Date().addingTimeInterval(seconds)
        guard burstTimer == nil else { return }
        burstTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refresh()
                if Date() > self.burstUntil { self.burstTimer?.invalidate(); self.burstTimer = nil }
            }
        }
    }

    /// Demande sans attente : la réponse revient sur le fil principal (moniteur, journal).
    func request(_ request: ServiceRequest, then: @escaping @MainActor (ServiceReply?) -> Void) {
        guard !demo else { then(nil); return }
        let client = connection()
        queue.async {
            let result = client.send(request, timeout: 8)
            Task { @MainActor in then(self.apply(result)) }
        }
    }

    /// Demande faite par un clic, sans message d'erreur : à l'appelant de lire `error`.
    func call(_ request: ServiceRequest, timeout: TimeInterval = 5) -> ServiceReply? {
        guard !demo else { return reply }
        return apply(connection().send(request, timeout: timeout))
    }

    /// Demande faite par un clic : courte, locale, on attend la réponse.
    @discardableResult
    func send(_ request: ServiceRequest) -> ServiceReply? {
        guard let r = apply(connection().send(request, timeout: 5)) else {
            message = L("child.failed")
            return nil
        }
        switch r.error {
        case nil: message = nil
        case .locked: message = L("child.expired")
        default: message = L("child.failed")
        }
        return r
    }

    // MARK: - États de démonstration (captures d'écran)

    func loadDemo(protection: ServiceProtection, parentMode: Bool = false, blocked: [String] = [], password: Bool = true,
                  minimalUI: Bool = true, catalog: Catalog? = nil, unfiltered: [String] = [], ownRules: [String: Catalog] = [:]) {
        var status = YamoxyService.Status(version: "0.10.0", pid: 1, startedAt: Date(), updatedAt: Date(), port: 8128,
                                          privoxyListening: true, privoxyRestarts: 0, profileName: "Ce Mac", filteringEnabled: true,
                                          listsAppliedAt: Date(), takesOverSystemProxy: true, systemProxyOK: true, lastError: nil)
        status.blockedServices = blocked
        switch protection {
        case .protected, .updating: break
        case .protectedByAccount: status.systemProxyOK = false; status.takesOverSystemProxy = false
        case .paused(let until): status.filteringEnabled = false; status.pausedUntil = until
        case .off: status.filteringEnabled = false
        case .accountUnfiltered: status.screenAccountUnfiltered = true
        case .problem(.privoxyDown): status.privoxyListening = false
        case .problem(.proxyNotSet): status.systemProxyOK = false
        case .problem(.proxyNotApplied): status.systemProxyOK = false; status.proxyNotApplied = true
        case .problem(.unreachable): break
        case .problem(.standby): status.standby = true; status.privoxyListening = false; status.systemProxyOK = false
        }
        if case .protectedByAccount(let account) = protection {
            legacy = ProxyOwner(owner: .otherAccount(account), endpoint: .init(host: "127.0.0.1", port: 8128), filtering: true)
            legacyName = "Camille Martin"
        } else {
            legacy = nil; legacyName = nil
        }
        reachable = protection != .problem(.unreachable) && protection != .updating
        // Mise à jour en cours : le service ne répond pas, mais son fichier d'état (autre version) est récent.
        var published = status
        published.version = "0.0.0"
        diskStatus = protection == .updating ? published : nil
        reply = ServiceReply(error: nil, hasPassword: password, canModify: parentMode, retryAfter: nil, profileName: "Ce Mac",
                             catalog: catalog ?? (parentMode ? .default : nil), status: status, blocks: nil, monitor: nil)
        reply?.unfilteredAccounts = unfiltered
        reply?.accountCatalogs = ownRules
        message = nil
        demo = true
        active = minimalUI
    }
}

