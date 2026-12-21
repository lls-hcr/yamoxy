import Foundation

/// Page HTML autonome du « mode détaillé » (aucun accès internet, aucune bibliothèque externe) :
/// tuiles, histogrammes en SVG, tableaux. Générée seulement au moment du clic.
public enum Dashboard {
    public struct Input: Sendable {
        public var counters: Monitor.Counters?
        public var domainsOnLists: Int
        public var summary: Monitor.Summary
        public var logEnabled: Bool
        public var version: String
        /// Événements de KidSafe, du plus récent au plus ancien.
        public var events: [EventLog.Event]
        public var generatedAt = Date()
        /// Blocages de chaque compte (nom affiché), en plus de ceux de tout le Mac (`summary`). Vide : pas de choix.
        public var accounts: [(name: String, summary: Monitor.Summary)]
        public init(counters: Monitor.Counters?, domainsOnLists: Int, summary: Monitor.Summary, logEnabled: Bool, version: String,
                    events: [EventLog.Event] = [], accounts: [(name: String, summary: Monitor.Summary)] = []) {
            self.counters = counters; self.domainsOnLists = domainsOnLists; self.summary = summary
            self.logEnabled = logEnabled; self.version = version; self.events = events; self.accounts = accounts
        }
    }

    public static func html(_ d: Input) -> String {
        let lang = Localization.currentLanguage
        let loc = Locale(identifier: lang)
        func time(_ date: Date, _ f: Date.FormatStyle) -> String { date.formatted(f.locale(loc)) }
        let c = d.counters
        let pct = c.map { String(format: "%.1f %%", locale: loc, $0.blockedPercent) } ?? "—"
        let since = c?.since.map { L("mon.since", time($0, .dateTime.day().month(.abbreviated).hour().minute())) } ?? ""

        var tiles = ""
        tiles += tile(L("mon.requests"), c.map { formatCount($0.requests) } ?? "—", since, "")
        tiles += tile(L("mon.blocked"), c.map { formatCount($0.blocked) } ?? "—", since, "hl")
        tiles += tile(L("mon.percent"), pct, since, "hl")
        tiles += tile(L("mon.domains"), formatCount(d.domainsOnLists), L("mon.domains.sub"), "")
        let logged = d.summary.perDay.map(\.count).reduce(0, +)
        tiles += tile(L("mon.logged7"), d.logEnabled ? formatCount(logged) : "—", L("mon.logged7.sub"), "")

        let s = d.summary
        /// Graphiques et tableaux tirés du journal, pour tout le Mac ou pour un compte.
        func charts(_ s: Monitor.Summary) -> String {
            let hourBars = s.perHour.map { (label: time($0.hour, .dateTime.hour()), value: $0.count) }
            let dayBars = s.perDay.map { (label: time($0.day, .dateTime.weekday(.abbreviated).day()), value: $0.count) }
            return """
            <div class="grid2">
              <section><h2>\(esc(L("mon.perHour")))</h2>\(bars(hourBars, every: 3))</section>
              <section><h2>\(esc(L("mon.perDay")))</h2>\(bars(dayBars, every: 1))</section>
            </div>
            <div class="grid2">
              <section><h2>\(esc(L("mon.top")))</h2>\(table(s.topDomains.map { ($0.host, $0.count) }, emptyText: L("mon.none")))</section>
              <section><h2>\(esc(L("mon.perCategory")))</h2>\(hbars(s.perCategory, emptyText: L("mon.none")))</section>
            </div>
            """
        }
        func latest(_ s: Monitor.Summary) -> String {
            "<section><h2>\(esc(L("mon.recent")))</h2>\(recent(s.recent, time: { time($0, .dateTime.day().month(.abbreviated).hour().minute().second()) }))</section>"
        }

        let stamp = time(d.generatedAt, .dateTime.day().month(.abbreviated).hour().minute())
        // Bouton « Actualiser » : demande à Yamoxy de réécrire ce fichier (lien yamoxy://), puis recharge la page.
        let refresh = """
        <a class="btn" href="yamoxy://dashboard/refresh" title="\(esc(L("mon.refresh.help")))"
           onclick="this.textContent='\(esc(L("mon.refreshing")))';setTimeout(function(){location.reload()},2500)">↻ \(esc(L("mon.refresh")))</a>
        """
        let logOff = d.logEnabled ? "" : "<p class=\"note\">\(esc(L("mon.logOff")))</p>"
        var body = ""
        if d.accounts.isEmpty {
            body += """
            <div class="snap"><span>\(esc(L("mon.snapshot", stamp)))</span>\(refresh)</div>
            <div class="tiles">\(tiles)</div>
            \(logOff)
            \(charts(s))
            <p class="src">\(esc(L("mon.fromLog")))</p>
            <section><h2>\(esc(L("mon.events")))</h2>\(events(d.events, locale: loc))</section>
            \(latest(s))
            """
        } else {
            // Plusieurs comptes : le choix est en tête de page, dans la barre d'« Actualiser », et tout ce qui
            // suit vaut pour le compte choisi. Il reste affiché après « Actualiser » (ancre de l'adresse).
            /// Tuiles d'un compte, tirées du journal : les compteurs de Privoxy ne se répartissent pas par compte.
            func accountTiles(_ name: String, _ s: Monitor.Summary) -> String {
                let sub = L("mon.acc.sub", name)
                func count(_ n: Int) -> String { d.logEnabled ? formatCount(n) : "—" }
                let top = s.topDomains.first
                let last = s.recent.max { $0.date < $1.date }
                return tile(L("mon.acc.day"), count(s.perHour.map(\.count).reduce(0, +)), sub, "hl")
                    + tile(L("mon.acc.week"), count(s.perDay.map(\.count).reduce(0, +)), sub, "hl")
                    + tile(L("mon.acc.top"), top?.host ?? "—", top.map { L("mon.acc.top.sub", formatCount($0.count)) } ?? "", "txt")
                    + tile(L("mon.last"), last?.host ?? "—",
                           last.map { time($0.date, .dateTime.day().month(.abbreviated).hour().minute()) } ?? "", "txt")
            }
            let scopes = [(name: L("mon.scope.all"), tiles: tiles, summary: s)]
                + d.accounts.map { (name: $0.name, tiles: accountTiles($0.name, $0.summary), summary: $0.summary) }
            body += "<div class=\"snap\"><div class=\"scopes\">"
            for (i, scope) in scopes.enumerated() {
                body += "<a class=\"sc\(i == 0 ? " on" : "")\" href=\"#s\(i)\">\(esc(scope.name))</a>"
            }
            body += "</div><span class=\"snapr\"><span title=\"\(esc(L("mon.snapshot", stamp)))\">\(esc(L("mon.snapshot.short", stamp)))</span>\(refresh)</span></div>"
            for (i, scope) in scopes.enumerated() {
                body += "<div class=\"scope\" id=\"s\(i)\"\(i == 0 ? "" : " hidden")>"
                body += "<div class=\"tiles\">\(scope.tiles)</div>\(logOff)"
                body += charts(scope.summary) + latest(scope.summary) + "</div>"
            }
            body += """
            <p class="src">\(esc(L("mon.fromLog")))</p>
            <section><h2>\(esc(L("mon.events")))</h2>\(events(d.events, locale: loc))</section>
            <script>(function(){var t=document.querySelectorAll('.sc'),p=document.querySelectorAll('.scope');
            function show(i){p.forEach(function(e,k){e.hidden=k!==i});t.forEach(function(e,k){e.classList.toggle('on',k===i)})}
            var m=/^#s(\\d+)$/.exec(location.hash);if(m&&+m[1]<p.length)show(+m[1]);
            t.forEach(function(e,k){e.addEventListener('click',function(v){v.preventDefault();history.replaceState(null,'','#s'+k);show(k)})})})();</script>
            """
        }

        return """
        <!doctype html><html lang="\(lang)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Yamoxy — \(esc(L("mon.title")))</title>
        <style>\(PageStyle.css)</style></head><body>
        \(PageStyle.header(title: esc(L("mon.title")),
                           meta: esc(L("mon.generated", time(d.generatedAt, .dateTime.day().month().year().hour().minute()))) + " · Yamoxy " + esc(d.version)))
        <main>\(body)</main>
        <footer>\(esc(L("mon.footer")))</footer>
        </body></html>
        """
    }

    // MARK: - Éléments

    private static func tile(_ title: String, _ value: String, _ sub: String, _ cls: String) -> String {
        "<div class=\"tile \(cls)\"><div class=\"tt\">\(esc(title))</div><div class=\"tv\">\(esc(value))</div><div class=\"ts\">\(esc(sub))</div></div>"
    }

    /// Histogramme vertical en SVG ; la valeur s'affiche au survol et au-dessus des barres non nulles.
    private static func bars(_ data: [(label: String, value: Int)], every: Int) -> String {
        let w = 720.0, h = 200.0, top = 22.0, bottom = 26.0
        let maxV = max(1, data.map(\.value).max() ?? 1)
        let slot = w / Double(max(1, data.count)), bw = slot * 0.62
        var svg = "<svg viewBox=\"0 0 \(Int(w)) \(Int(h))\" class=\"chart\" role=\"img\">"
        svg += "<line x1=\"0\" y1=\"\(h - bottom)\" x2=\"\(w)\" y2=\"\(h - bottom)\" class=\"axis\"/>"
        for (i, d) in data.enumerated() {
            let bh = (h - top - bottom) * Double(d.value) / Double(maxV)
            let x = Double(i) * slot + (slot - bw) / 2, y = h - bottom - bh
            svg += "<rect x=\"\(f(x))\" y=\"\(f(y))\" width=\"\(f(bw))\" height=\"\(f(max(bh, d.value > 0 ? 2 : 0)))\" rx=\"3\" class=\"bar\"><title>\(esc(d.label)) : \(d.value)</title></rect>"
            if d.value > 0, data.count <= 12 || bh > 14 {
                svg += "<text x=\"\(f(x + bw / 2))\" y=\"\(f(y - 5))\" class=\"val\">\(formatCount(d.value))</text>"
            }
            if i % every == 0 {
                svg += "<text x=\"\(f(x + bw / 2))\" y=\"\(f(h - 8))\" class=\"lbl\">\(esc(d.label))</text>"
            }
        }
        return svg + "</svg>"
    }

    private static func hbars(_ data: [(name: String, count: Int)], emptyText: String) -> String {
        guard let maxV = data.map(\.count).max(), maxV > 0 else { return "<p class=\"empty\">\(esc(emptyText))</p>" }
        return "<div class=\"hb\">" + data.map { d in
            "<div class=\"hbr\"><span class=\"hbn\">\(esc(d.name))</span><span class=\"hbt\"><span class=\"hbf\" style=\"width:\(f(Double(d.count) * 100 / Double(maxV)))%\"></span></span><span class=\"hbv\">\(formatCount(d.count))</span></div>"
        }.joined() + "</div>"
    }

    private static func table(_ rows: [(String, Int)], emptyText: String) -> String {
        guard let maxV = rows.map(\.1).max(), maxV > 0 else { return "<p class=\"empty\">\(esc(emptyText))</p>" }
        var t = "<table><thead><tr><th>\(esc(L("mon.col.domain")))</th><th class=\"n\">\(esc(L("mon.col.hits")))</th><th>\(esc(L("mon.col.freq")))</th></tr></thead><tbody>"
        for (host, n) in rows {
            t += "<tr><td class=\"dom\">\(esc(host))</td><td class=\"n\">\(formatCount(n))</td><td><span class=\"freq\"><span style=\"width:\(f(Double(n) * 100 / Double(maxV)))%\"></span></span></td></tr>"
        }
        return t + "</tbody></table>"
    }

    private static func recent(_ entries: [BlockLog.Entry], time: (Date) -> String) -> String {
        guard !entries.isEmpty else { return "<p class=\"empty\">\(esc(L("mon.none")))</p>" }
        var t = "<table><thead><tr><th>\(esc(L("mon.col.time")))</th><th>\(esc(L("mon.col.domain")))</th></tr></thead><tbody>"
        for e in entries {
            // Requêtes répétées du navigateur vers le même site : une ligne, avec leur nombre.
            let times = e.requests > 1 ? " <span class=\"times\" title=\"\(esc(L("mon.recent.times", e.requests)))\">×\u{202F}\(e.requests)</span>" : ""
            t += "<tr><td class=\"time\">\(esc(time(e.date)))</td><td class=\"dom\">\(esc(e.host))\(times)</td></tr>"
        }
        return t + "</tbody></table><p class=\"hint\">\(esc(L("mon.recent.note")))</p>"
    }

    private static func events(_ list: [EventLog.Event], locale: Locale) -> String {
        guard !list.isEmpty else { return "<p class=\"empty\">\(esc(L("mon.events.none")))</p>" }
        return "<ul class=\"events\">" + list.map { "<li>\(esc(EventLog.describe($0, locale: locale)))</li>" }.joined() + "</ul>"
    }

    private static func f(_ v: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), v) }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

}
