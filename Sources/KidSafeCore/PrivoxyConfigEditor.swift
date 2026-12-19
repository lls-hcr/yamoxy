import Foundation

/// Modifie le fichier `config` de Privoxy de façon idempotente et réversible.
///
/// Tout ce qu'ajoute Yamoxy tient dans un bloc délimité ; les directives d'origine
/// qu'il remplace sont mises en commentaire avec un préfixe reconnaissable,
/// pour pouvoir être restaurées par `remove`.
public enum PrivoxyConfigEditor {

    public static let beginMarker = "# >>> Yamoxy : bloc géré automatiquement, ne pas modifier >>>"
    public static let endMarker = "# <<< Yamoxy <<<"
    static let disabledPrefix = "#Yamoxy-désactivé# "
    public static let pausedMarker = "Yamoxy : filtrage en pause"
    /// Repères écrits par KidSafe (ancien nom) : toujours reconnus, pour retirer ou reprendre son bloc.
    static let legacyBeginMarker = "# >>> KidSafe : bloc géré automatiquement, ne pas modifier >>>"
    static let legacyEndMarker = "# <<< KidSafe <<<"
    static let legacyDisabledPrefix = "#KidSafe-désactivé# "
    static let legacyPausedMarker = "KidSafe : filtrage en pause"

    static func isBegin(_ line: String) -> Bool { line == beginMarker || line == legacyBeginMarker }
    static func isEnd(_ line: String) -> Bool { line == endMarker || line == legacyEndMarker }

    /// Vrai si la config contient un bloc géré (de Yamoxy ou de KidSafe).
    public static func hasBlock(_ config: String) -> Bool {
        config.contains(beginMarker) || config.contains(legacyBeginMarker)
    }

    /// Directives qui empêchent de désactiver le filtrage depuis le navigateur
    /// (http://config.privoxy.org/toggle, éditeur d'actions en ligne).
    public static let hardening: [(String, String)] = [
        ("toggle", "1"),
        ("enable-remote-toggle", "0"),
        ("enable-remote-http-toggle", "0"),
        ("enable-edit-actions", "0"),
        // Sans cela, la page de blocage propose « Go there anyway » : contournement en un clic.
        ("enforce-blocks", "1"),
    ]

    public struct Options: Sendable {
        public var harden = true
        /// Retire les lignes ajoutées par l'ancien privoxy-blocklist.sh (`*.script.action|filter`).
        public var removeLegacyBlocklist = false
        /// Faux : les fichiers de Yamoxy restent sur le disque mais ne sont plus chargés (filtrage en pause).
        public var active = true
        /// Éditeur d'actions de Privoxy (http://p.p) : ouvert seulement à la demande du parent (onglet Avancé).
        public var editActions = false
        /// Journal des requêtes bloquées (`debug 1024`), lu par l'onglet Avancé.
        public var logBlocked = false
        /// Yamoxy est fermé : Privoxy reste allumé en simple relais (`toggle 0`), listes toujours déclarées.
        /// Les apps qui ont mémorisé l'adresse du proxy à leur lancement gardent internet ; au lancement
        /// suivant, Yamoxy remet `toggle 1` sans rien réinstaller.
        public var relay = false
        /// Passage au service système : ce Privoxy ne filtre plus et transmet tout au Privoxy du service, sur ce
        /// port local. Les programmes qui ont mémorisé son adresse gardent internet et restent filtrés.
        public var forwardTo: Int?
        public init(harden: Bool = true, removeLegacyBlocklist: Bool = false, active: Bool = true,
                    editActions: Bool = false, logBlocked: Bool = false, relay: Bool = false) {
            self.harden = harden
            self.removeLegacyBlocklist = removeLegacyBlocklist
            self.active = active
            self.editActions = editActions
            self.logBlocked = logBlocked
            self.relay = relay
        }

        /// Options issues des réglages du parent.
        public init(catalog: Catalog) {
            self.init(harden: catalog.hardenPrivoxy, active: catalog.filteringEnabled,
                      editActions: catalog.advanced.editorActive(), logBlocked: catalog.recordsBlocks)
        }
    }

    /// Directives imposées par Yamoxy pour ces options.
    /// En pause, `toggle 0` : Privoxy transmet tout sans rien bloquer ni modifier, y compris
    /// ses propres règles (default.action), et http://p.p affiche « disabled ».
    static func directives(_ options: Options) -> [(String, String)] {
        let filtering = options.active && !options.relay && options.forwardTo == nil
        guard options.harden else { return filtering ? [] : [("toggle", "0")] }
        return hardening.map {
            switch $0.0 {
            case "enable-edit-actions": return ($0.0, options.editActions ? "1" : "0")
            case "toggle": return ($0.0, filtering ? "1" : "0")
            default: return $0
            }
        }
    }

    /// Ajoute (ou remplace) le bloc géré (celui de KidSafe compris). `actionFiles` est dans l'ordre de chargement :
    /// Privoxy applique les fichiers dans l'ordre, le dernier qui correspond l'emporte.
    public static func apply(actionFiles: [String], to config: String, options: Options = Options()) -> String {
        var lines = splitLines(remove(from: config))
        if options.removeLegacyBlocklist {
            lines.removeAll { isLegacyBlocklistLine($0) }
        }

        var block = [beginMarker]
        if options.active {
            block += actionFiles.map { "actionsfile \($0)" }
        } else {
            block.append("# " + pausedMarker)
        }
        let imposed = directives(options)
        var names = Set(imposed.map(\.0))
        if options.forwardTo != nil { names.insert("forward") }   // un seul chemin : vers le filtre du service
        for i in lines.indices {
            if let name = directiveName(lines[i]), names.contains(name) {
                lines[i] = disabledPrefix + lines[i]
            }
        }
        block += imposed.map { "\($0.0) \($0.1)" }
        if options.logBlocked { block.append("debug 1024   # Yamoxy : journal des requêtes bloquées") }
        if let port = options.forwardTo { block.append("forward / 127.0.0.1:\(port)") }
        block.append(endMarker)

        // Avant `actionsfile user.action` pour que l'utilisateur garde le dernier mot ;
        // sinon après le dernier `actionsfile` ; sinon en fin de fichier.
        let insertAt: Int
        if let i = lines.firstIndex(where: { isActionsFile($0, named: "user.action") }) {
            insertAt = i
        } else if let i = lines.lastIndex(where: { directiveName($0) == "actionsfile" }) {
            insertAt = i + 1
        } else {
            insertAt = lines.count
        }
        lines.insert(contentsOf: block, at: insertAt)
        return joinLines(lines)
    }

    /// Retire le bloc géré (de Yamoxy ou de KidSafe) et restaure les directives mises en commentaire.
    public static func remove(from config: String) -> String {
        var out: [String] = []
        var inBlock = false
        for line in splitLines(config) {
            if isBegin(line) { inBlock = true; continue }
            if inBlock { if isEnd(line) { inBlock = false }; continue }
            if line.hasPrefix(disabledPrefix) {
                out.append(String(line.dropFirst(disabledPrefix.count)))
            } else if line.hasPrefix(legacyDisabledPrefix) {
                out.append(String(line.dropFirst(legacyDisabledPrefix.count)))
            } else {
                out.append(line)
            }
        }
        return joinLines(out)
    }

    /// Vrai si le bloc géré est présent et en pause.
    public static func isPaused(_ config: String) -> Bool {
        config.contains("# " + pausedMarker) || config.contains("# " + legacyPausedMarker)
    }

    /// Port du filtre du service vers lequel le bloc géré renvoie tout (`forwardTo`), sinon nil.
    public static func forwardPort(in config: String) -> Int? {
        var inBlock = false
        for line in splitLines(config) {
            if isBegin(line) { inBlock = true; continue }
            if isEnd(line) { break }
            guard inBlock, directiveName(line) == "forward" else { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 3, parts[1] == "/", parts[2].hasPrefix("127.0.0.1:") else { continue }
            return Int(parts[2].dropFirst("127.0.0.1:".count))
        }
        return nil
    }

    /// Fichiers `actionsfile` actuellement déclarés dans le bloc géré.
    public static func managedActionFiles(in config: String) -> [String] {
        var inBlock = false, files: [String] = []
        for line in splitLines(config) {
            if isBegin(line) { inBlock = true; continue }
            if isEnd(line) { break }
            if inBlock, directiveName(line) == "actionsfile" {
                files.append(line.split(whereSeparator: \.isWhitespace).dropFirst().joined(separator: " "))
            }
        }
        return files
    }

    // MARK: -

    /// Nom de la directive d'une ligne active (`toggle 1` → `toggle`), `nil` pour un commentaire.
    static func directiveName(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.hasPrefix("#") else { return nil }
        return t.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() }
    }

    private static func isActionsFile(_ line: String, named name: String) -> Bool {
        guard directiveName(line) == "actionsfile" else { return false }
        let parts = line.split(whereSeparator: \.isWhitespace)
        return parts.count >= 2 && parts[1] == name
    }

    private static func isLegacyBlocklistLine(_ line: String) -> Bool {
        let parts = line.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace)
        guard parts.count == 2 else { return false }
        return (parts[0] == "actionsfile" && parts[1].hasSuffix(".script.action"))
            || (parts[0] == "filterfile" && parts[1].hasSuffix(".script.filter"))
    }

    private static func splitLines(_ s: String) -> [String] {
        var lines = s.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private static func joinLines(_ lines: [String]) -> String {
        lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }
}
