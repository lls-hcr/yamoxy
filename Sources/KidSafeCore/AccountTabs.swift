import Foundation

/// Comptes qui ont leur propre onglet dans les Réglages, à côté de « Ce Mac ».
public enum AccountTabs {
    /// Les réglages du Mac sont ceux du parent : un compte administrateur n'a pas d'onglet, il suit « Ce Mac ».
    /// Seuls les comptes standard (ceux des enfants) en ont un. Exception : un compte administrateur qui a
    /// déjà ses propres réglages garde le sien, pour qu'on puisse les voir et les retirer.
    public static func names(accounts: [(name: String, isAdmin: Bool)], ownRules: Set<String>) -> [String] {
        accounts.filter { !$0.isAdmin || ownRules.contains($0.name) }.map(\.name)
    }
}
