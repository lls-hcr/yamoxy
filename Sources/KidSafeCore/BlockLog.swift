import Foundation

/// Journal des requêtes bloquées par Privoxy (`debug 1024`) : lignes « Crunch: Blocked: … ».
///
/// Un navigateur à qui l'on refuse un site réessaie aussitôt, plusieurs fois : une seule visite laisse souvent
/// une dizaine de lignes dans la même seconde. Pour le parent c'est une tentative, pas dix : les requêtes
/// rapprochées vers un même hôte sont regroupées (`attempts`), et le moniteur compte des tentatives.
public enum BlockLog {
    public struct Entry: Sendable, Equatable, Identifiable, Codable {
        public var id: String { "\(date.timeIntervalSince1970)-\(target)" }
        public var date: Date
        public var target: String
        /// Nom d'hôte seul (sans schéma, port ni chemin).
        public var host: String
        /// Requêtes regroupées dans cette tentative ; nil : une seule.
        public var hits: Int?
        public init(date: Date, target: String, host: String, hits: Int? = nil) {
            self.date = date; self.target = target; self.host = host; self.hits = hits
        }
        /// Nombre de requêtes de la tentative.
        public var requests: Int { hits ?? 1 }
    }

    /// Écart en dessous duquel deux requêtes vers un même hôte font partie de la même tentative.
    public static let burstGap: TimeInterval = 5

    /// Regroupe les requêtes rapprochées vers un même hôte : une entrée par tentative, datée de sa dernière
    /// requête, avec le nombre de requêtes dans `hits`. Résultat du plus ancien au plus récent.
    public static func attempts(_ entries: [Entry], gap: TimeInterval = burstGap) -> [Entry] {
        var out: [Entry] = []
        var open: [String: Int] = [:]   // hôte → sa tentative en cours
        for e in entries.sorted(by: { $0.date < $1.date }) {
            if let i = open[e.host], e.date.timeIntervalSince(out[i].date) <= gap {
                let hits = out[i].requests + 1
                out[i] = e
                out[i].hits = hits
            } else {
                open[e.host] = out.count
                out.append(e)
            }
        }
        return out.sorted { $0.date < $1.date }
    }

    public static func logFile(confDir: URL) -> URL {
        confDir.appendingPathComponent("log/logfile")
    }

    /// Dernières tentatives (les plus récentes d'abord), lues dans la fin du fichier.
    public static func recent(_ file: URL, limit: Int = 200) -> [Entry] {
        guard let h = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 512_000 ? size - 512_000 : 0)
        let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
        return recentAttempts(text.split(separator: "\n").reversed().lazy.compactMap { parse(String($0)) }, limit: limit)
    }

    /// Les `limit` dernières tentatives, à partir des lignes lues de la plus récente à la plus ancienne. On
    /// s'arrête dès qu'elles sont complètes, sans lire tout le journal. Même regroupement que `attempts`.
    static func recentAttempts<S: Sequence>(_ newestFirst: S, limit: Int, gap: TimeInterval = burstGap) -> [Entry]
    where S.Element == Entry {
        var out: [Entry] = []
        var open: [String: (index: Int, first: Date)] = [:]   // hôte → sa tentative la plus ancienne lue
        var oldest: Date?
        for e in newestFirst {
            if let o = open[e.host], o.first.timeIntervalSince(e.date) <= gap {
                // Requête plus ancienne de la même tentative, qui reste datée de sa dernière requête.
                out[o.index].hits = out[o.index].requests + 1
                open[e.host] = (o.index, e.date)
            } else if out.count < limit {
                open[e.host] = (out.count, e.date)
                out.append(e)
            } else if let oldest, oldest.timeIntervalSince(e.date) > gap {
                break   // plus rien ne peut compléter les tentatives gardées
            } else {
                open[e.host] = nil   // tentative plus ancienne que celles gardées : elle ferme celle de cet hôte
                continue
            }
            oldest = min(oldest ?? e.date, e.date)
        }
        return out
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// « 2026-11-21 02:30:12.345 0000700001 Crunch: Blocked: example.com:443 »
    static func parse(_ line: String) -> Entry? {
        guard let r = line.range(of: "Crunch: Blocked: ") else { return nil }
        let target = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
        let stamp = String(line.prefix(23))
        guard let date = formatter.date(from: stamp) else { return nil }
        var host = target
        if let s = host.range(of: "://") { host = String(host[s.upperBound...]) }
        host = String(host.split(separator: "/").first ?? "")
        if let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isNumber) { host = String(host[..<colon]) }
        return Entry(date: date, target: target, host: host)
    }

    /// Vide le journal (Privoxy continue d'écrire dans le même fichier).
    public static func clear(_ file: URL) {
        if let h = try? FileHandle(forWritingTo: file) { try? h.truncate(atOffset: 0); try? h.close() }
    }

    /// Limite la taille du journal (appelé au lancement).
    public static func trim(_ file: URL, maxBytes: UInt64 = 5_000_000) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attrs[.size] as? UInt64, size > maxBytes else { return }
        clear(file)
    }
}
