import Foundation

/// Qui était à l'écran, et quand : la suite des changements de compte affiché, tenue par le service.
/// Le journal de Privoxy ne dit pas pour quel compte une requête a été bloquée ; comme le filtrage suit le
/// compte à l'écran, un blocage est rattaché au compte qui y était à ce moment-là.
public struct ScreenTimeline: Codable, Sendable, Equatable {
    public struct Change: Codable, Sendable, Equatable {
        public var date: Date
        /// Nom court du compte ; nil : fenêtre d'ouverture de session.
        public var account: String?
        public init(date: Date, account: String?) { self.date = date; self.account = account }
    }

    public static let maxChanges = 5000
    public private(set) var changes: [Change] = []

    public init() {}

    /// Note le compte à l'écran. Sans effet s'il n'a pas changé. Vrai si la suite a été complétée.
    @discardableResult
    public mutating func record(_ account: String?, at date: Date) -> Bool {
        if let last = changes.last, last.account == account { return false }
        changes.append(Change(date: date, account: account))
        if changes.count > Self.maxChanges { changes.removeFirst(changes.count - Self.maxChanges) }
        return true
    }

    /// Repart de zéro (le journal des blocages vient d'être vidé).
    public mutating func reset(to account: String?, at date: Date) {
        changes = [Change(date: date, account: account)]
    }

    /// Compte à l'écran à cette date ; nil avant le premier relevé, ou à la fenêtre d'ouverture de session.
    public func account(at date: Date) -> String? {
        var low = 0, high = changes.count   // premier changement postérieur à `date`
        while low < high {
            let mid = (low + high) / 2
            if changes[mid].date <= date { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? changes[low - 1].account : nil
    }

    /// Comptes passés à l'écran, triés.
    public var accounts: [String] { Array(Set(changes.compactMap(\.account))).sorted() }

    public static func load(from url: URL) -> ScreenTimeline {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return (try? dec.decode(ScreenTimeline.self, from: Data(contentsOf: url))) ?? ScreenTimeline()
    }

    /// Lisible seulement par son propriétaire (root pour le service) : c'est un historique d'usage du Mac.
    public func save(to url: URL) throws {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        try enc.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Blocages comptés, sans leur détail : ce que le service envoie pour la page du moniteur.
public struct BlockActivity: Codable, Sendable, Equatable {
    /// Instant du calcul : fin de la dernière heure et du dernier jour comptés.
    public var at: Date
    public var total: Int
    /// 24 dernières heures, la plus ancienne d'abord.
    public var perHour: [Int]
    /// 7 derniers jours, le plus ancien d'abord.
    public var perDay: [Int]
    /// Nombre de blocages par nom d'hôte, pour les plus fréquents (au plus `maxHosts`).
    public var hosts: [String: Int]
    /// Blocages des hôtes qui ne sont pas dans `hosts`.
    public var otherHits: Int
    /// Les plus récents d'abord.
    public var recent: [BlockLog.Entry]

    public static let maxHosts = 3000
}

/// Blocages de tout le Mac, et de chaque compte passé à l'écran.
public struct ServiceActivity: Codable, Sendable, Equatable {
    public var all: BlockActivity
    /// Nom court du compte → ses blocages : ceux survenus pendant qu'il était à l'écran, et les relances de son
    /// navigateur resté ouvert en arrière-plan pendant qu'un autre compte y était (`BackgroundBlocks`).
    public var accounts: [String: BlockActivity]

    public init(all: BlockActivity, accounts: [String: BlockActivity]) { self.all = all; self.accounts = accounts }

    public static func make(entries: [BlockLog.Entry], timeline: ScreenTimeline, background: BackgroundBlocks = .init(),
                            now: Date = Date(), calendar: Calendar = .current) -> ServiceActivity {
        var byAccount: [String: [BlockLog.Entry]] = [:]
        for name in timeline.accounts { byAccount[name] = [] }
        let inBackground = background.lookup()
        for e in entries {
            if let name = inBackground(e) ?? timeline.account(at: e.date) { byAccount[name, default: []].append(e) }
        }
        return ServiceActivity(all: Monitor.activity(entries, now: now, calendar: calendar),
                               accounts: byAccount.mapValues { Monitor.activity($0, now: now, calendar: calendar) })
    }
}

public extension Monitor {
    /// Compte les blocages par heure, par jour et par hôte. Les requêtes répétées d'un navigateur vers un même
    /// site comptent pour une tentative (voir `BlockLog.attempts`).
    static func activity(_ requests: [BlockLog.Entry], now: Date = Date(), calendar: Calendar = .current) -> BlockActivity {
        let entries = BlockLog.attempts(requests)
        let hourStart = calendar.dateInterval(of: .hour, for: now)!.start
        let dayStart = calendar.startOfDay(for: now)
        var hours = [Int](repeating: 0, count: 24), days = [Int](repeating: 0, count: 7)
        var byHost: [String: Int] = [:]
        for e in entries {
            let h = Int(floor(hourStart.timeIntervalSince(calendar.dateInterval(of: .hour, for: e.date)!.start) / 3600))
            if (0..<24).contains(h) { hours[23 - h] += 1 }
            if let d = calendar.dateComponents([.day], from: calendar.startOfDay(for: e.date), to: dayStart).day, (0..<7).contains(d) {
                days[6 - d] += 1
            }
            byHost[e.host, default: 0] += 1
        }
        var other = 0
        if byHost.count > BlockActivity.maxHosts {
            let ranked = byHost.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            for (host, n) in ranked.dropFirst(BlockActivity.maxHosts) { other += n; byHost[host] = nil }
        }
        return BlockActivity(at: now, total: entries.count, perHour: hours, perDay: days, hosts: byHost, otherHits: other,
                             recent: Array(entries.sorted { $0.date > $1.date }.prefix(30)))
    }

    /// Ce que la page du moniteur affiche, à partir des blocages comptés. `index` : pour les ranger par liste.
    static func summary(from a: BlockActivity, index: CategoryIndex?, calendar: Calendar = .current) -> Summary {
        let hourStart = calendar.dateInterval(of: .hour, for: a.at)!.start
        let dayStart = calendar.startOfDay(for: a.at)
        var byCat: [String: Int] = [:]
        for (host, n) in a.hosts { byCat[index?.category(of: host) ?? L("mon.cat.other"), default: 0] += n }
        if a.otherHits > 0 { byCat[L("mon.cat.other"), default: 0] += a.otherHits }
        return Summary(
            total: a.total,
            perHour: (0..<24).map { (calendar.date(byAdding: .hour, value: $0 - 23, to: hourStart)!, a.perHour.indices.contains($0) ? a.perHour[$0] : 0) },
            perDay: (0..<7).map { (calendar.date(byAdding: .day, value: $0 - 6, to: dayStart)!, a.perDay.indices.contains($0) ? a.perDay[$0] : 0) },
            topDomains: a.hosts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(15).map { ($0.key, $0.value) },
            perCategory: byCat.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) },
            recent: a.recent)
    }
}
