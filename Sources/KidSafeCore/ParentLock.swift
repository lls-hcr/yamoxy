import Foundation

/// Verrou du mot de passe parent. Sans mot de passe, rien n'est verrouillé. Avec un mot de passe,
/// tout changement le demande ; une fois saisi, Yamoxy reste déverrouillé `unlockDuration` secondes.
public struct ParentLock: Equatable, Sendable {
    public static let unlockDuration: TimeInterval = 5 * 60
    /// Fin du déverrouillage en cours (nil = verrouillé).
    public private(set) var unlockedUntil: Date?

    public init(unlockedUntil: Date? = nil) { self.unlockedUntil = unlockedUntil }

    public func isLocked(password: PasswordHash?, at now: Date) -> Bool {
        password != nil && (unlockedUntil.map { $0 <= now } ?? true)
    }

    /// Vérifie une saisie. Juste : déverrouille pour `unlockDuration` et renvoie vrai.
    /// Fausse : ne change rien. Sans mot de passe parent, rien à vérifier.
    public mutating func unlock(password: PasswordHash?, attempt: String, at now: Date) -> Bool {
        guard let password else { return true }
        guard password.verify(attempt) else { return false }
        unlockedUntil = now.addingTimeInterval(Self.unlockDuration)
        return true
    }

    /// Déverrouillage sans saisie : le parent vient de choisir le mot de passe, ou un administrateur l'a remplacé.
    public mutating func unlockByParent(at now: Date) { unlockedUntil = now.addingTimeInterval(Self.unlockDuration) }

    /// « Verrouiller maintenant ».
    public mutating func lock() { unlockedUntil = nil }

    /// Appelé régulièrement : le délai passé, Yamoxy se reverrouille.
    public mutating func expire(at now: Date) { if let u = unlockedUntil, u <= now { unlockedUntil = nil } }
}

extension Catalog {
    /// Retour au fonctionnement sans mot de passe parent. « Couper internet quand Yamoxy est fermé »
    /// s'éteint aussi : sans mot de passe, n'importe qui pourrait quitter l'app.
    public mutating func removeParentPassword() {
        parentPassword = nil
        blockWhenClosed = false
    }
}
