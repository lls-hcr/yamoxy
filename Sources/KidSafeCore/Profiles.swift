import Foundation

/// Réglages de tout le Mac, tenus par le service système à partir de la 0.10
/// (`/Library/Application Support/Yamoxy/profiles.json`, propriété de root).
///
/// Un **profil** est un jeu de réglages de filtrage (listes, domaines, horaires, pause…). En 0.10 il n'y
/// en a qu'un, « Ce Mac », appliqué à tous les comptes. La 0.11 permettra d'en créer plusieurs et d'en
/// attribuer un à chaque compte macOS (`assignments`).
///
/// Le mot de passe parent appartient au Mac, pas à un profil : il est rangé ici, et retiré des catalogues
/// des profils.
public struct ProfileStore: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    /// Identifiant du profil unique de la 0.10.
    public static let thisMacID = "ce-mac"

    public var version: Int
    public var profiles: [Profile]
    /// Compte macOS (nom court) → identifiant de profil. Vide en 0.10.
    public var assignments: [String: String]
    /// Profil des comptes sans profil attribué et de l'écran de connexion.
    public var defaultProfileID: String
    public var parentPassword: PasswordHash?
    /// Vrai quand le service règle lui-même le proxy du Mac. Faux tant que la reprise depuis la 0.9 n'est
    /// pas faite : le service tourne alors sans toucher au proxy (premiers tests de la 0.10).
    public var takesOverSystemProxy: Bool
    /// Choix du parent : les comptes administrateur du Mac modifient Yamoxy sans le mot de passe parent
    /// (les comptes standard le demandent toujours). Faux par défaut : sur un Mac à un seul compte, partagé
    /// avec l'enfant, le mot de passe ne protégerait plus rien.
    public var adminsUnlocked: Bool = false
    /// Comptes macOS (nom court) que le parent a choisi de ne pas filtrer, triés. Vide par défaut : tous les
    /// comptes sont filtrés. Le filtrage suit le compte affiché à l'écran (voir `isFiltered`).
    public private(set) var unfilteredAccounts: [String] = []

    /// Ce compte est-il filtré quand il est à l'écran ? Sans compte (fenêtre de connexion) : oui.
    public func isFiltered(account: String?) -> Bool {
        guard let account else { return true }
        return !unfilteredAccounts.contains(account)
    }

    /// Renvoie vrai si le choix a changé.
    @discardableResult
    public mutating func setFiltered(_ filtered: Bool, account: String) -> Bool {
        let had = unfilteredAccounts.contains(account)
        guard had == filtered else { return false }
        if filtered { unfilteredAccounts.removeAll { $0 == account } }
        else { unfilteredAccounts = (unfilteredAccounts + [account]).sorted() }
        return true
    }

    public struct Profile: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        /// Réglages de filtrage ; `parentPassword` y est toujours nil.
        public var catalog: Catalog

        public init(id: String, name: String, catalog: Catalog) {
            self.id = id; self.name = name
            var c = catalog
            c.parentPassword = nil
            self.catalog = c
        }
    }

    public init(profiles: [Profile], assignments: [String: String] = [:], defaultProfileID: String,
                parentPassword: PasswordHash? = nil, takesOverSystemProxy: Bool = false,
                version: Int = ProfileStore.currentVersion) {
        self.version = version
        self.profiles = profiles
        self.assignments = assignments
        self.defaultProfileID = defaultProfileID
        self.parentPassword = parentPassword
        self.takesOverSystemProxy = takesOverSystemProxy
    }

    /// Réglages d'un Mac neuf : un seul profil « Ce Mac » avec le catalogue par défaut, sans mot de passe.
    public static func fresh(catalog: Catalog, name: String) -> ProfileStore {
        ProfileStore(profiles: [Profile(id: thisMacID, name: name, catalog: catalog)], defaultProfileID: thisMacID)
    }

    /// Reprise des réglages d'un compte en 0.9 (`catalog.json`) : ils deviennent le profil « Ce Mac »,
    /// et leur mot de passe parent devient celui du Mac.
    public static func importing(legacy catalog: Catalog, name: String) -> ProfileStore {
        var store = fresh(catalog: catalog, name: name)
        store.parentPassword = catalog.parentPassword
        return store
    }

    public func profile(id: String) -> Profile? { profiles.first { $0.id == id } }

    /// Profil qui s'applique à un compte (nil = écran de connexion ou aucun compte au premier plan).
    /// Un compte sans profil attribué, ou attribué à un profil disparu, reçoit le profil par défaut.
    public func profile(forAccount account: String?) -> Profile {
        if let account, let id = assignments[account], let p = profile(id: id) { return p }
        return profile(id: defaultProfileID) ?? profiles[0]
    }

    /// Remplace le catalogue d'un profil (le mot de passe éventuel du catalogue est ignoré).
    @discardableResult
    public mutating func update(profileID: String, _ change: (inout Catalog) -> Void) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == profileID }) else { return false }
        change(&profiles[i].catalog)
        profiles[i].catalog.parentPassword = nil
        return true
    }

    /// Vrai si le fichier est utilisable : au moins un profil, identifiants uniques, profil par défaut présent.
    public var isValid: Bool {
        !profiles.isEmpty && Set(profiles.map(\.id)).count == profiles.count && profile(id: defaultProfileID) != nil
    }

    // MARK: Fichier

    public enum LoadError: Error, Equatable {
        /// Fichier d'une version plus récente de Yamoxy : ne pas l'écraser.
        case newerVersion(Int)
        case invalid
    }

    public static func load(from url: URL) throws -> ProfileStore {
        let store = try JSONDecoder().decode(ProfileStore.self, from: Data(contentsOf: url))
        if store.version > currentVersion { throw LoadError.newerVersion(store.version) }
        guard store.isValid else { throw LoadError.invalid }
        return store
    }

    /// Écrit le fichier de façon atomique, lisible seulement par son propriétaire (root pour le service) :
    /// il contient l'empreinte du mot de passe parent.
    public func save(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private enum CodingKeys: String, CodingKey {
        case version, profiles, assignments, defaultProfileID, parentPassword, takesOverSystemProxy, adminsUnlocked
        case unfilteredAccounts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(profiles: try c.decode([Profile].self, forKey: .profiles),
                  assignments: try c.decodeIfPresent([String: String].self, forKey: .assignments) ?? [:],
                  defaultProfileID: try c.decode(String.self, forKey: .defaultProfileID),
                  parentPassword: try c.decodeIfPresent(PasswordHash.self, forKey: .parentPassword),
                  takesOverSystemProxy: try c.decodeIfPresent(Bool.self, forKey: .takesOverSystemProxy) ?? false,
                  version: try c.decodeIfPresent(Int.self, forKey: .version) ?? 1)
        adminsUnlocked = try c.decodeIfPresent(Bool.self, forKey: .adminsUnlocked) ?? false
        unfilteredAccounts = Array(Set(try c.decodeIfPresent([String].self, forKey: .unfilteredAccounts) ?? [])).sorted()
    }
}
