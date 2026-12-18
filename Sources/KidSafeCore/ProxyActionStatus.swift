import Foundation

/// Ligne affichée sous les boutons « Configurer », « Retirer le proxy » et « Vérifier » (Réglages → Général) :
/// l'étape en cours, puis le résultat avec l'heure, pour que chaque clic ait un effet visible.
public struct ProxyActionStatus: Equatable, Sendable {
    public enum Action: Sendable { case configure, remove, check }
    public enum Step: String, Sendable { case startingPrivoxy, settingProxy, removingProxy, checking }
    public enum Kind: Sendable { case progress, success, warning, failure, cancelled }

    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }

    public var isProgress: Bool { kind == .progress }

    public static func progress(_ step: Step) -> ProxyActionStatus {
        ProxyActionStatus(kind: .progress, text: L("proxy.step.\(step.rawValue)"))
    }

    /// Résultat d'une action, d'après l'état du Mac relu juste après.
    /// - Parameters:
    ///   - error: retour de `SystemStatus.setSystemProxy` (nil : réussi) ; un refus de mot de passe vaut « annulé ».
    ///   - privoxyFailed: Privoxy n'a pas démarré (le proxy n'a alors pas été touché).
    public static func result(_ action: Action, at date: Date, privoxyRunning: Bool, systemProxyOK: Bool,
                              error: String? = nil, privoxyFailed: Bool = false) -> ProxyActionStatus {
        let time = formatDate(date, date: .omitted, time: .shortened)
        if let error, AdminShell.isCancel(error) { return .init(kind: .cancelled, text: L("proxy.result.cancelled")) }
        switch action {
        case .configure:
            if privoxyFailed { return .init(kind: .failure, text: L("proxy.result.privoxyFailed")) }
            if let error { return .init(kind: .failure, text: L("app.error.proxy", error)) }
            if privoxyRunning && systemProxyOK { return .init(kind: .success, text: L("proxy.result.configured", time)) }
            return .init(kind: .warning, text: L("proxy.result.configuredProblem", time, problem(privoxyRunning, systemProxyOK)))
        case .remove:
            if let error { return .init(kind: .failure, text: L("app.error.proxy", error)) }
            if !systemProxyOK { return .init(kind: .success, text: L("proxy.result.removed", time)) }
            return .init(kind: .warning, text: L("proxy.result.removedProblem", time))
        case .check:
            if privoxyRunning && systemProxyOK { return .init(kind: .success, text: L("proxy.result.checked", time)) }
            return .init(kind: .warning, text: L("proxy.result.checkedProblem", time, problem(privoxyRunning, systemProxyOK)))
        }
    }

    static func problem(_ privoxyRunning: Bool, _ systemProxyOK: Bool) -> String {
        switch (privoxyRunning, systemProxyOK) {
        case (false, false): L("proxy.problem.both")
        case (false, true): L("proxy.problem.notRunning")
        default: L("proxy.problem.noProxy")
        }
    }

    /// Durée minimale d'affichage de l'étape en cours : une vérification instantanée doit quand même se voir.
    public static let minimumProgress: TimeInterval = 0.6
}
