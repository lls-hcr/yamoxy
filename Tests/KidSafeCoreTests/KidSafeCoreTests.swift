import Foundation
import Testing
@testable import KidSafeCore

@Suite struct DomainNameTests {
    @Test(arguments: [
        ("Example.COM", "example.com"), ("*.example.com", "example.com"), (".example.com.", "example.com"),
        ("sub_domain.example.com", "sub_domain.example.com"), ("1.2.3.4", "1.2.3.4"), ("xn--bcher-kva.ch", "xn--bcher-kva.ch"),
    ])
    func valid(_ input: String, _ expected: String) {
        #expect(DomainName.normalize(input) == expected)
    }

    @Test(arguments: ["localhost", "com", "-bad.com", "bad-.com", "a..b.com", "exa mple.com", "bücher.ch",
                      "example.com/path", "1.2.3.999", "1.2.3", "", String(repeating: "a", count: 64) + ".com"])
    func invalid(_ input: String) {
        #expect(DomainName.normalize(input) == nil)
    }

    @Test func compactRemovesCoveredSubdomains() {
        let out = DomainName.compact(["example.com", "www.example.com", "a.b.example.com", "other.org", "cdn.other.net", "5.6.7.8"])
        #expect(out == ["example.com", "cdn.other.net", "other.org", "5.6.7.8"])   // tri par labels inversés : com < net < org
    }

    @Test func compactKeepsSiblingsAndLookalikes() {
        // `notexample.com` n'est pas un sous-domaine de `example.com`.
        let out = Set(DomainName.compact(["example.com", "notexample.com", "example.com.evil.org"]))
        #expect(out == ["example.com", "notexample.com", "example.com.evil.org"])
    }
}

@Suite struct ParserTests {
    @Test func adblockDomainRules() {
        let list = BlocklistParser.parse("""
        [Adblock Plus 2.0]
        ! Title: test
        ||ads.example.com^
        ||tracker.net^$important
        ||popup.org^$popup,document
        ||third.party.com^$third-party
        ||cdn.site.com/ads/*
        |http://legacy.com/banner
        /banner/*/img^
        example.com##.ad-banner
        ##.global-ad
        @@||ads.example.com^
        @@||safe.org^$document
        """)
        #expect(list.blocked == ["ads.example.com", "tracker.net", "popup.org"])
        #expect(list.allowed == ["ads.example.com", "safe.org"])
        #expect(list.stats.comments == 2)
        #expect(list.stats.unsupported == 6)
    }

    @Test func hostsFile() {
        let list = BlocklistParser.parse("""
        # StevenBlack-style
        127.0.0.1 localhost
        ::1 localhost ip6-localhost
        0.0.0.0 0.0.0.0
        0.0.0.0 porn.example.com
        0.0.0.0\tbad.example.org  # commentaire
        127.0.0.1 one.com two.com\r
        0.0.0.0 not valid!
        """)
        #expect(list.blocked == ["porn.example.com", "bad.example.org", "one.com", "two.com"])
        #expect(list.stats.invalid == 2)   // `not`, `valid!`
    }

    @Test func plainDomainsUT1Style() {
        let list = BlocklistParser.parse("\u{FEFF}0-12kids.com\nWWW.Example.COM\n*.wild.net\n10.0.0.1\nhttp://url.com/x\n\n# fin\n")
        #expect(list.blocked == ["0-12kids.com", "www.example.com", "wild.net", "10.0.0.1"])
        #expect(list.stats.unsupported == 1)
        #expect(list.stats.comments == 1)
    }

    @Test func mixedFormatsMerge() {
        var a = BlocklistParser.parse("||a.com^\n")
        a.merge(BlocklistParser.parse("0.0.0.0 b.com\nc.com\n"))
        #expect(a.blocked == ["a.com", "b.com", "c.com"])
        #expect(a.stats.lines == 3)
    }
}

@Suite(.serialized) struct ActionsTests {
    init() { Localization.forcedLanguage = "fr" }

    @Test func categoryFileFormat() {
        var list = BlocklistParser.parse("||bad.com^\n||www.bad.com^\n||evil.org^\n9.9.9.9\n@@||ok.bad.com^\n@@||unrelated.net^\n")
        list.stats = .init()
        let text = PrivoxyActions.categoryFile(id: "Adult!", title: "Adulte {test}", sources: ["s"], list: list,
                                               date: Date(timeIntervalSince1970: 0))
        let body = text.split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(body == ["{ +block{Yamoxy : Adulte (test)} }", ".bad.com", ".evil.org", "9.9.9.9",
                         "{ -block }", ".ok.bad.com"])
        #expect(PrivoxyActions.fileName(forCategory: "Adult!") == "yamoxy-cat-adult-.action")
    }

    @Test func strictAndAllow() {
        #expect(PrivoxyActions.strictFile().hasSuffix("{ +block{Yamoxy : mode strict, site non autorisé} }\n/\n"))
        let allow = PrivoxyActions.allowFile(domains: ["Wikipedia.org", "fr.wikipedia.org", "pas valide", "khanacademy.org"])
        let body = allow.split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(body == ["{ -block }", ".khanacademy.org", ".wikipedia.org"])
    }
}

@Suite struct ConfigEditorTests {
    static let config = """
    confdir /usr/local/etc/privoxy
    actionsfile match-all.action
    actionsfile default.action
    actionsfile user.action
    filterfile default.filter
    actionsfile easylist.script.action
    filterfile easylist.script.filter
    toggle  1
    enable-remote-toggle 1
    #enable-edit-actions 0

    """

    @Test func insertsBeforeUserActionAndHardens() {
        let out = PrivoxyConfigEditor.apply(actionFiles: ["yamoxy-cat-adult.action", "yamoxy-allow.action"], to: Self.config)
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let begin = lines.firstIndex(of: PrivoxyConfigEditor.beginMarker)!
        #expect(lines[begin - 1] == "actionsfile default.action")
        #expect(lines[begin + 1] == "actionsfile yamoxy-cat-adult.action")
        #expect(lines[begin + 2] == "actionsfile yamoxy-allow.action")
        #expect(lines.contains("enable-remote-toggle 0"))
        #expect(lines.contains("enforce-blocks 1"))
        #expect(lines.contains("#Yamoxy-désactivé# enable-remote-toggle 1"))
        #expect(lines.contains("#Yamoxy-désactivé# toggle  1"))
        #expect(lines.contains("#enable-edit-actions 0"))   // commentaire d'origine intact
        let user = lines.firstIndex(of: "actionsfile user.action")!
        #expect(user > begin)
        #expect(PrivoxyConfigEditor.managedActionFiles(in: out) == ["yamoxy-cat-adult.action", "yamoxy-allow.action"])
    }

    @Test func idempotentAndReversible() {
        let once = PrivoxyConfigEditor.apply(actionFiles: ["a.action"], to: Self.config)
        let twice = PrivoxyConfigEditor.apply(actionFiles: ["a.action"], to: once)
        #expect(once == twice)
        let changed = PrivoxyConfigEditor.apply(actionFiles: ["b.action"], to: once)
        #expect(PrivoxyConfigEditor.managedActionFiles(in: changed) == ["b.action"])
        #expect(PrivoxyConfigEditor.remove(from: changed) == Self.config)
    }

    @Test func removesLegacyBlocklistLines() {
        let out = PrivoxyConfigEditor.apply(actionFiles: ["a.action"], to: Self.config,
                                            options: .init(harden: false, removeLegacyBlocklist: true))
        #expect(!out.contains(".script."))
        #expect(out.contains("enable-remote-toggle 1"))
    }

    @Test func noUserActionFallsBackToLastActionsfileThenEnd() {
        let a = PrivoxyConfigEditor.apply(actionFiles: ["x.action"], to: "actionsfile default.action\nlogdir /var\n",
                                          options: .init(harden: false))
        #expect(a == "actionsfile default.action\n\(PrivoxyConfigEditor.beginMarker)\nactionsfile x.action\n\(PrivoxyConfigEditor.endMarker)\nlogdir /var\n")
        let b = PrivoxyConfigEditor.apply(actionFiles: ["x.action"], to: "logdir /var\n", options: .init(harden: false))
        #expect(b.hasPrefix("logdir /var\n\(PrivoxyConfigEditor.beginMarker)"))
    }
}

@Suite struct InstallerTests {
    func tempConfDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try ConfigEditorTests.config.write(to: dir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        return dir
    }

    @Test func installReplaceAndUninstall() throws {
        let dir = try tempConfDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let inst = PrivoxyInstaller(confDir: dir)

        let r1 = try inst.install(.init(files: [("yamoxy-cat-a.action", "A"), ("yamoxy-cat-b.action", "B")], options: .init()))
        #expect(r1.written == ["yamoxy-cat-a.action", "yamoxy-cat-b.action"])
        let perms = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("yamoxy-cat-a.action").path)[.posixPermissions] as? Int
        #expect(perms == 0o644)

        // Catégorie b décochée : son fichier disparaît.
        let r2 = try inst.install(.init(files: [("yamoxy-cat-a.action", "A2")], options: .init()))
        #expect(r2.removed == ["yamoxy-cat-b.action"])
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("yamoxy-cat-b.action").path))

        _ = try inst.uninstall()
        let config = try String(contentsOf: dir.appendingPathComponent("config"), encoding: .utf8)
        #expect(config == ConfigEditorTests.config)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("yamoxy") || $0.hasPrefix(".yamoxy") || $0.hasPrefix("kidsafe") }
        #expect(left.isEmpty)
    }

    @Test func rollbackWhenConfigTestFails() throws {
        let dir = try tempConfDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "ancien".write(to: dir.appendingPathComponent("yamoxy-cat-a.action"), atomically: true, encoding: .utf8)
        // Faux binaire Privoxy qui refuse toute configuration.
        let fake = dir.appendingPathComponent("fake-privoxy")
        try "#!/bin/sh\necho 'Fatal error: bad action'\nexit 1\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let inst = PrivoxyInstaller(confDir: dir, privoxyBinary: fake)
        #expect(throws: KidSafeError.self) {
            try inst.install(.init(files: [("yamoxy-cat-a.action", "nouveau"), ("yamoxy-cat-c.action", "C")], options: .init()))
        }
        #expect(try String(contentsOf: dir.appendingPathComponent("config"), encoding: .utf8) == ConfigEditorTests.config)
        #expect(try String(contentsOf: dir.appendingPathComponent("yamoxy-cat-a.action"), encoding: .utf8) == "ancien")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("yamoxy-cat-c.action").path))
    }
}

@Suite struct UpdaterTests {
    @Test func offlineSourcesWithCacheAndFailure() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-upd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("list.txt")
        try "||bad.com^\n0.0.0.0 worse.org\n".write(to: src, atomically: true, encoding: .utf8)

        let catalog = Catalog(categories: [
            .init(id: "a", name: "A", enabled: true, sources: [.init(url: src.absoluteString)]),
            .init(id: "off", name: "Off", enabled: false, sources: [.init(url: src.absoluteString)]),
            .init(id: "broken", name: "Broken", enabled: true, sources: [.init(url: "http://insecure.example/list.txt")]),
        ], allowlist: ["good.org"])
        let updater = BlocklistUpdater(fetcher: SourceFetcher(cacheDir: dir.appendingPathComponent("cache")))

        let r = await updater.prepare(catalog, existingConfDir: nil)
        #expect(r.plan.files.map(\.name) == ["yamoxy-cat-a.action", "yamoxy-block.action", "yamoxy-services.action", "yamoxy-allow.action"])
        #expect(r.categories.first?.blockedCount == 2)
        #expect(r.failed.map(\.id) == ["broken"])

        // Source supprimée : la copie en cache prend le relais.
        try FileManager.default.removeItem(at: src)
        let r2 = await updater.prepare(catalog, existingConfDir: nil)
        #expect(r2.categories.first?.blockedCount == 2)
        #expect(r2.categories.first?.warnings.isEmpty == false)
    }

    @Test func strictModeIgnoresCategories() async {
        let catalog = Catalog(categories: Catalog.default.categories, allowlist: ["wikipedia.org"], strictMode: true)
        let r = await BlocklistUpdater(fetcher: SourceFetcher(cacheDir: FileManager.default.temporaryDirectory))
            .prepare(catalog, existingConfDir: nil)
        #expect(r.plan.files.map(\.name) == ["yamoxy-strict.action", "yamoxy-block.action", "yamoxy-services.action", "yamoxy-allow.action"])
    }
}

@Suite struct CatalogTests {
    @Test func onlyAdultEnabledByDefault() {
        #expect(Catalog.default.categories.filter(\.enabled).map(\.id) == ["adult"])
        #expect(Catalog.default.categories.first { $0.id == "adult-ut1" }?.warning != nil)
        #expect(Set(Catalog.library.map(\.id)).isDisjoint(with: Catalog.default.categories.map(\.id)))
    }

    @Test func addEnableRemoveCustomList() throws {
        var c = Catalog.default
        try c.addCustomList(id: "EasyList", name: "EasyList", sources: [.init(url: "https://easylist.to/easylist/easylist.txt")])
        #expect(c.categories.last?.id == "easylist")
        #expect(c.categories.last?.enabled == true && c.categories.last?.custom == true)
        #expect(throws: Catalog.EditError.self) { try c.addCustomList(id: "easylist", name: "x", sources: []) }
        #expect(throws: Catalog.EditError.self) { try c.removeCustomList("adult") }
        try c.setEnabled("easylist", false)
        #expect(c.categories.last?.enabled == false)
        try c.removeCustomList("easylist")
        #expect(c == Catalog.default)
    }

    @Test func defaultListsAreGroupedWithLevels() {
        let c = Catalog.default
        #expect(c.version == Catalog.currentVersion)
        #expect(c.categories.map(\.id) == ["adult", "adult-oisd", "adult-ut1", "ads", "ads-oisd", "security", "bypass"])
        #expect(c.categories.allSatisfy { $0.group != nil && $0.custom != true })
        #expect(c.categories.filter { $0.level != nil }.map(\.id) == ["ads", "security"])
        #expect(c.categories.first { $0.id == "ads" }?.sources.first?.url.hasSuffix("/pro.mini-onlydomains.txt") == true)
        // Les thèmes (jeux d'argent, violence…) ne sont plus dans la fenêtre par défaut : on les ajoute depuis le menu.
        #expect(Catalog.themeLibrary.map(\.id).contains("gambling") && Catalog.library.allSatisfy { $0.custom == true })
        #expect(!Catalog.library.contains { $0.id.hasPrefix("blp-") })
    }

    @Test func levelChangesSourcesAndWarning() throws {
        var c = Catalog.default
        try c.setLevel("security", .strong)
        var sec = try #require(c.categories.first { $0.id == "security" })
        #expect(sec.level == .strong && sec.sources.map(\.url) == [
            "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/tif-onlydomains.txt"])
        #expect(sec.warning == Catalog.heavyTIFWarning)
        try c.setLevel("security", .normal)
        sec = try #require(c.categories.first { $0.id == "security" })
        #expect(sec.sources.first?.url.hasSuffix("/tif.medium-onlydomains.txt") == true && sec.warning == nil)
        try c.setLevel("ads", .strong)
        #expect(c.categories.first { $0.id == "ads" }?.sources.first?.url.hasSuffix("/pro.plus-onlydomains.txt") == true)
        #expect(throws: Catalog.EditError.self) { try c.setLevel("adult", .strong) }
        #expect(throws: Catalog.EditError.self) { try c.setLevel("inconnue", .light) }
    }

    /// Catalogue enregistré par la 0.7.3 : rien ne se décoche, les thèmes cochés deviennent des listes ajoutées.
    @Test func migratesCatalogFrom073() throws {
        let hz = "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/"
        let ut1 = "https://dsi.ut-capitole.fr/blacklists/download/"
        func cat(_ id: String, _ on: Bool, _ url: String, custom: Bool? = nil) -> Catalog.Category {
            .init(id: id, name: id, enabled: on, sources: [.init(url: url)], custom: custom)
        }
        var old = Catalog(categories: [
            cat("adult", true, hz + "nsfw-onlydomains.txt"), cat("adult-ut1", false, ut1 + "adult.tar.gz"),
            cat("bypass", false, hz + "doh-vpn-proxy-bypass-onlydomains.txt"), cat("security", true, hz + "tif.mini-onlydomains.txt"),
            cat("gambling", true, ut1 + "gambling.tar.gz"), cat("violence", false, ut1 + "agressif.tar.gz"),
            cat("ads", true, hz + "pro.mini-onlydomains.txt"),
            cat("easylist", true, "https://easylist.to/easylist/easylist.txt", custom: true),
            cat("blp-scam", false, "https://blocklistproject.github.io/Lists/alt-version/scam-nl.txt", custom: true),
        ], allowlist: ["wikipedia.org"])
        let data = try JSONEncoder().encode(old)
        old = try JSONDecoder().decode(Catalog.self, from: data)
        #expect(old.version == nil)

        var c = old
        let changed = c.migrate()
        #expect(changed)
        #expect(c.version == Catalog.currentVersion && c.allowlist == ["wikipedia.org"])
        #expect(c.categories.map(\.id) == ["adult", "adult-oisd", "adult-ut1", "ads", "ads-oisd", "security", "bypass",
                                           "gambling", "easylist", "blp-scam"])
        #expect(c.categories.filter(\.enabled).map(\.id) == ["adult", "ads", "security", "gambling", "easylist"])
        let gambling = try #require(c.categories.first { $0.id == "gambling" })
        #expect(gambling.custom == true && gambling.sources.first?.archiveMember == "gambling/domains")
        #expect(c.categories.first { $0.id == "ads" }?.level == .light && c.categories.first { $0.id == "security" }?.level == .light)
        #expect(c.categories.first { $0.id == "bypass" }?.sources.count == 3)
        let again = c.migrate()
        #expect(!again)

        // Ancien niveau retrouvé d'après l'adresse.
        var medium = old
        medium.categories[3].sources = [.init(url: hz + "tif.medium-onlydomains.txt")]
        medium.migrate()
        #expect(medium.categories.first { $0.id == "security" }?.level == .normal)
    }

    /// Catalogue de la 0.7.7 (version 3) : AdGuard DNS filter était une liste principale.
    /// Cochée, elle devient une liste ajoutée (toujours cochée) ; décochée, elle disparaît de la fenêtre.
    @Test func adGuardLeavesMainListsAfter077() throws {
        func v3(_ on: Bool) -> Catalog {
            var c = Catalog.default
            c.version = 3
            let i = try! #require(c.categories.firstIndex { $0.id == "ads-oisd" }) + 1
            c.categories.insert(.init(id: "adguard-dns", name: "Publicité et pistage (AdGuard)", enabled: on,
                                      sources: [], group: .ads), at: i)
            return c
        }
        var off = v3(false)
        let changed = off.migrate()
        #expect(changed && off.version == Catalog.currentVersion && off == Catalog.default)

        var on = v3(true)
        on.migrate()
        let ag = try #require(on.categories.last)
        #expect(ag.id == "adguard-dns" && ag.enabled && ag.custom == true && ag.group == nil)
        #expect(ag.sources.first?.url.hasSuffix("/AdGuardSDNSFilter/Filters/filter.txt") == true)
        #expect(Array(on.categories.dropLast()) == Catalog.default.categories)
        let again = on.migrate()
        #expect(!again)
        #expect(Catalog.otherLibrary.contains { $0.id == "adguard-dns" })
    }

    /// Catalogue de la 0.7.4 à 0.7.6 (version 2) : rien ne change, les listes ajoutées restent à la fin, dans l'ordre.
    @Test func migratesCatalogFrom074() throws {
        var c = Catalog.default
        c.version = 2
        try c.setEnabled("ads", true)
        try c.setLevel("security", .normal)
        try c.addCustomList(id: "ma-liste", name: "Ma liste", sources: [.init(url: "https://example.com/liste.txt")])
        var easylist = try #require(Catalog.otherLibrary.first { $0.id == "easylist" })
        easylist.enabled = false
        c.categories.append(easylist)
        let before = c.categories

        let changed = c.migrate()
        #expect(changed && c.version == Catalog.currentVersion && c.categories == before)
        let again = c.migrate()
        #expect(!again)
    }

    /// Nouvelle liste principale qu'un parent avait déjà ajoutée depuis le menu : elle devient principale,
    /// à sa place dans son thème, avec son état, et n'apparaît pas deux fois.
    @Test func customListBecomesMainList() throws {
        var c = Catalog.default
        c.version = 2
        let i = try #require(c.categories.firstIndex { $0.id == "ads-oisd" })
        var oisd = c.categories.remove(at: i)
        oisd.custom = true; oisd.group = nil; oisd.enabled = true
        c.categories.append(oisd)

        c.migrate()
        #expect(c.categories.map(\.id) == Catalog.default.categories.map(\.id))
        let main = try #require(c.categories.first { $0.id == "ads-oisd" })
        #expect(main.enabled && main.custom == nil && main.group == .ads)
    }

    /// Liste principale retirée par une version future, cochée : jamais perdue, même absente du menu,
    /// et jamais en double si le parent l'avait aussi ajoutée.
    @Test func retiredMainListIsNeverLost() throws {
        var c = Catalog.default
        c.version = 3
        c.categories.append(.init(id: "ancienne", name: "Ancienne liste", enabled: true,
                                  sources: [.init(url: "https://example.com/ancienne.txt")], group: .ads, level: .light))
        c.migrate()
        let kept = try #require(c.categories.last)
        #expect(kept.id == "ancienne" && kept.enabled && kept.custom == true && kept.group == nil && kept.level == nil)
        #expect(kept.name == "Ancienne liste" && kept.sources.first?.url == "https://example.com/ancienne.txt")

        // AdGuard cochée comme liste principale (0.7.7) et aussi présente, décochée, comme liste ajoutée.
        var d = Catalog.default
        d.version = 3
        d.categories.append(.init(id: "adguard-dns", name: "AdGuard", enabled: true, sources: [], group: .ads))
        var added = try #require(Catalog.otherLibrary.first { $0.id == "adguard-dns" })
        added.enabled = false
        d.categories.append(added)
        d.migrate()
        let ag = d.categories.filter { $0.id == "adguard-dns" }
        #expect(ag.count == 1 && ag.first?.enabled == true && ag.first?.custom == true)
    }

    /// Les téléchargements de KidSafe ne passent par aucun proxy (sinon le Privoxy de KidSafe peut les bloquer).
    /// Dictionnaire vide et non nil : nil voudrait dire « réglages du système ».
    @Test func ownDownloadsBypassProxy() {
        let proxies = KidSafeHTTP.session.configuration.connectionProxyDictionary
        #expect(proxies != nil && proxies?.isEmpty == true)
    }

    @Test func engineMigratesSavedCatalog() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-mig-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = KidSafeEngine(paths: KidSafePaths(supportDir: dir))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = #"{"categories":[{"id":"adult","name":"A","enabled":false,"sources":[]},{"id":"drugs","name":"D","enabled":true,"sources":[]}],"allowlist":[],"strictMode":false,"hardenPrivoxy":true}"#
        try Data(json.utf8).write(to: engine.paths.catalogFile)
        let c = try engine.loadCatalog()
        #expect(c.categories.first?.enabled == false && c.categories.last?.id == "drugs" && c.categories.last?.custom == true)
        #expect(try Catalog.load(from: engine.paths.catalogFile).version == Catalog.currentVersion)
    }

    @Test func restoreDefaultsTabByTab() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-reset-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = KidSafeEngine(paths: KidSafePaths(supportDir: dir))
        var c = Catalog.default
        try c.setEnabled("adult", false)
        try c.setEnabled("ads", true)
        try c.setLevel("security", .strong)
        let gambling = try #require(Catalog.library.first { $0.id == "gambling" })
        try c.addCustomList(id: gambling.id, name: gambling.name, sources: gambling.sources, warning: gambling.warning)
        c.services["tiktok"] = ServicePolicy(mode: .blocked)
        c.blockedDomains = ["roblox.com"]; c.allowlist = ["wikipedia.org"]
        c.strictMode = true; c.notifyBlocked = false; c.refreshHours = 0; c.blockWhenClosed = true
        let edited = c

        try engine.resetLists(&c)
        #expect(c.categories == Catalog.default.categories)
        #expect(c.blockedDomains == ["roblox.com"] && c.services == edited.services)   // les autres onglets ne bougent pas
        c.resetSocial()
        #expect(c.services.isEmpty && c.allowlist == ["wikipedia.org"])
        c.resetDomains()
        #expect(c.blockedDomains.isEmpty && c.allowlist.isEmpty && c.strictMode)
        c.resetGeneral()
        #expect(!c.strictMode && c.notifyBlocked && c.refreshHours == 24)
        #expect(c.blockWhenClosed)   // les protections contre les contournements restent
    }

    @Test func oldCatalogFilesStillDecode() throws {
        let json = #"{"categories":[{"id":"a","name":"A","enabled":true,"sources":[]}],"allowlist":[],"strictMode":false,"hardenPrivoxy":true}"#
        let c = try JSONDecoder().decode(Catalog.self, from: Data(json.utf8))
        #expect(c.categories.first?.warning == nil)
    }
}

@Suite(.serialized) struct LocalizationTests {
    @Test func frenchAndEnglish() {
        defer { Localization.forcedLanguage = "fr" }
        Localization.forcedLanguage = "fr"
        #expect(L("category.adult") == "Contenus pour adultes")
        #expect(L("error.unknownID", "x") == "Liste inconnue : x")
        Localization.forcedLanguage = "en"
        #expect(L("category.adult") == "Adult content")
        #expect(Catalog.default.categories[0].displayName == "Adult content")
        #expect(Catalog.default.categories.first { $0.id == "adult-ut1" }?.displayWarning?.hasPrefix("Very large list") == true)
        #expect(Catalog.library.first?.name == "Gambling (UT1)")
        #expect(Catalog.default.categories[0].listName == "HaGeZi NSFW")
        #expect(ListGroup.security.title == "Scams, phishing, malware" && ListLevel.strong.title == "Strong")
    }

    /// Chaque liste proposée a sa fiche ⓘ, traduite dans les deux langues.
    @Test func everyKnownListHasAnInfoSheet() {
        defer { Localization.forcedLanguage = "fr" }
        for lang in ["fr", "en"] {
            Localization.forcedLanguage = lang
            for c in Catalog.default.categories + Catalog.library {
                let info = c.info
                #expect(info != nil, "fiche manquante : \(c.id)")
                guard let info else { continue }
                #expect(info.description != info.descriptionKey, "description manquante (\(lang)) : \(c.id)")
                #expect(!info.updates.text.hasPrefix("info.") && !info.risk.text.hasPrefix("info."))
                #expect(L("library." + c.id) != "library." + c.id || c.custom != true)
                if let g = c.group { #expect(g.title != "group." + g.rawValue && c.listName != c.displayName) }
            }
            #expect(ListInfo.Updates.stale("month.2026-07").text.contains("2026"))
            #expect(Catalog.info(for: "ma-liste") == nil)
        }
    }

    @Test func customNamesAreNotTranslated() {
        let c = Catalog.Category(id: "adult", name: "Ma liste", enabled: true, sources: [], custom: true)
        #expect(c.displayName == "Ma liste")
    }
}

@Suite struct LocalImportTests {
    @Test func importCopiesAndValidates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-imp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("Ma liste.txt")
        try "0.0.0.0 bad.com\n||worse.org^\n".write(to: src, atomically: true, encoding: .utf8)
        let empty = dir.appendingPathComponent("vide.txt")
        try "# rien\n".write(to: empty, atomically: true, encoding: .utf8)
        let listsDir = dir.appendingPathComponent("lists")

        var c = Catalog.default
        let id = c.uniqueID(for: "Ma liste à moi")
        #expect(id == "ma-liste-a-moi")
        let n = try c.addLocalList(file: src, id: id, name: "Ma liste à moi", listsDir: listsDir)
        #expect(n == 2)
        let source = try #require(c.categories.last?.sources.first)
        #expect(source.url.hasPrefix("file://") && source.url.hasSuffix("/lists/ma-liste-a-moi.txt"))
        try FileManager.default.removeItem(at: src)   // la copie survit à l'original
        #expect(FileManager.default.fileExists(atPath: listsDir.appendingPathComponent("ma-liste-a-moi.txt").path))
        #expect(throws: LocalListImporter.ImportError.self) {
            try c.addLocalList(file: empty, id: "vide", name: "Vide", listsDir: listsDir)
        }

        let engine = KidSafeEngine(paths: KidSafePaths(supportDir: dir))
        try engine.removeCustomList(id, from: &c)
        #expect(!FileManager.default.fileExists(atPath: listsDir.appendingPathComponent("ma-liste-a-moi.txt").path))
    }
}

/// Calendrier fixe pour des tests indépendants du fuseau de la machine.
private let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
/// 2026-11-16 est un lundi.
private func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
    utc.date(from: DateComponents(year: 2026, month: 11, day: 15 + day, hour: h, minute: m))!
}

@Suite struct ScheduleTests {
    @Test func dayWindow() {
        let w = TimeWindow(days: [3], start: 14 * 60, end: 18 * 60)   // mercredi 14 h–18 h
        #expect(w.contains(at(3, 14), calendar: utc))
        #expect(w.contains(at(3, 17, 59), calendar: utc))
        #expect(!w.contains(at(3, 18), calendar: utc))
        #expect(!w.contains(at(2, 15), calendar: utc))
    }

    @Test func overnightWindowSpillsIntoNextDay() {
        let w = TimeWindow(days: [5], start: 21 * 60, end: 7 * 60)    // vendredi 21 h → samedi 7 h
        #expect(w.contains(at(5, 22), calendar: utc))
        #expect(w.contains(at(6, 6, 30), calendar: utc))
        #expect(!w.contains(at(6, 7), calendar: utc))
        #expect(!w.contains(at(5, 6), calendar: utc))                  // vendredi matin : la nuit de jeudi n'est pas cochée
        #expect(TimeWindow(days: [7], start: 0, end: 0).contains(at(7, 12), calendar: utc))   // dimanche toute la journée
    }

    @Test func policies() {
        let night = TimeWindow(days: TimeWindow.allDays, start: 21 * 60, end: 7 * 60)
        #expect(!ServicePolicy().isBlocked(at: at(1, 12), calendar: utc))
        #expect(ServicePolicy(mode: .blocked).isBlocked(at: at(1, 12), calendar: utc))
        #expect(ServicePolicy(mode: .blockedDuring, windows: [night]).isBlocked(at: at(1, 23), calendar: utc))
        #expect(!ServicePolicy(mode: .blockedDuring, windows: [night]).isBlocked(at: at(1, 12), calendar: utc))
        let wed = TimeWindow(days: [3], start: 14 * 60, end: 18 * 60)
        #expect(!ServicePolicy(mode: .allowedOnlyDuring, windows: [wed]).isBlocked(at: at(3, 15), calendar: utc))
        #expect(ServicePolicy(mode: .allowedOnlyDuring, windows: [wed]).isBlocked(at: at(4, 15), calendar: utc))
        #expect(ServicePolicy(mode: .allowedOnlyDuring, windows: []).isBlocked(at: at(4, 15), calendar: utc))
    }

    @Test func servicesFileListsBlockedServicesOnly() {
        var c = Catalog.default
        c.services["tiktok"] = ServicePolicy(mode: .blocked)
        c.services["youtube"] = ServicePolicy(mode: .blockedDuring, windows: [TimeWindow(days: [1], start: 8 * 60, end: 12 * 60)])
        #expect(c.blockedServices(at: at(1, 9), calendar: utc).map(\.id) == ["tiktok", "youtube"])
        #expect(c.blockedServices(at: at(1, 13), calendar: utc).map(\.id) == ["tiktok"])
        let text = PrivoxyActions.servicesFile(blocked: c.blockedServices(at: at(1, 13), calendar: utc))
        #expect(text.contains("{ +block{Yamoxy : TikTok} }"))
        #expect(text.contains("\n.tiktok.com\n"))
        #expect(!text.contains("youtube"))
        #expect(SocialService.all.allSatisfy { s in s.domains.allSatisfy { DomainName.normalize($0) == $0 } })
    }
}

@Suite struct PasswordAndDomainTests {
    @Test func passwordHash() {
        let h = PasswordHash.make("Licorne-42", iterations: 1000)
        #expect(h.verify("Licorne-42"))
        #expect(!h.verify("licorne-42"))
        #expect(PasswordHash.make("Licorne-42", iterations: 1000).salt != h.salt)
    }

    @Test(arguments: [("https://www.TikTok.com/@user?x=1", "www.tiktok.com"), ("roblox.com", "roblox.com"),
                      ("http://user@site.org:8080/path", "site.org"), ("  exemple.fr/ ", "exemple.fr")])
    func normalizeUserInput(_ raw: String, _ expected: String) {
        #expect(Catalog.normalizeUserDomain(raw) == expected)
    }

    @Test func blockAndAllowAreExclusive() throws {
        var c = Catalog.default
        try c.addBlockedDomain("roblox.com")
        try c.addAllowedDomain("https://roblox.com/")
        #expect(c.blockedDomains.isEmpty && c.allowlist == ["roblox.com"])
        try c.addBlockedDomain("roblox.com")
        #expect(c.blockedDomains == ["roblox.com"] && c.allowlist.isEmpty)
        #expect(throws: Catalog.DomainError.self) { try c.addBlockedDomain("pas un domaine") }
    }

    @Test func newFieldsRoundTripAndDefaults() throws {
        var c = Catalog.default
        c.services["x"] = ServicePolicy(mode: .blocked)
        c.refreshHours = 6
        c.filteringEnabled = false
        c.parentPassword = PasswordHash.make("a", iterations: 1000)
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(Catalog.self, from: data) == c)
        #expect(Catalog.default.refreshHours == 24 && Catalog.default.filteringEnabled && Catalog.default.parentPassword == nil)
    }
}

@Suite struct PauseTests {
    @Test func pauseKeepsFilesAndResumeRestores() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-pause-\(UUID().uuidString)")
        let conf = dir.appendingPathComponent("conf")
        try FileManager.default.createDirectory(at: conf, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try ConfigEditorTests.config.write(to: conf.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let src = dir.appendingPathComponent("l.txt")
        try "bad.com\n".write(to: src, atomically: true, encoding: .utf8)

        let engine = KidSafeEngine(paths: KidSafePaths(supportDir: dir.appendingPathComponent("support")))
        let inst = PrivoxyInstaller(confDir: conf)
        var c = Catalog(categories: [.init(id: "a", name: "A", enabled: true, sources: [.init(url: src.absoluteString)])])
        c.services["tiktok"] = ServicePolicy(mode: .blocked)
        _ = try await engine.apply(c, installer: inst)
        let cfg = { try String(contentsOf: conf.appendingPathComponent("config"), encoding: .utf8) }
        #expect(PrivoxyConfigEditor.managedActionFiles(in: try cfg()).contains("yamoxy-services.action"))

        // Changement de plage : seul le fichier des réseaux change.
        c.services["tiktok"] = ServicePolicy(mode: .allowed)
        #expect(try engine.refreshServices(c, installer: inst))
        #expect(try !engine.refreshServices(c, installer: inst))
        #expect(!(try String(contentsOf: conf.appendingPathComponent("yamoxy-services.action"), encoding: .utf8)).contains("tiktok"))

        c.filteringEnabled = false
        try engine.pause(c, installer: inst)
        #expect(inst.isPaused())
        #expect(PrivoxyConfigEditor.managedActionFiles(in: try cfg()).isEmpty)
        #expect(try cfg().contains("\ntoggle 0\n"))   // Privoxy entièrement désactivé
        #expect(FileManager.default.fileExists(atPath: conf.appendingPathComponent("yamoxy-cat-a.action").path))
        #expect(try !engine.refreshServices(c, installer: inst))

        c.filteringEnabled = true
        _ = try await engine.apply(c, installer: inst)
        #expect(!inst.isPaused())
        #expect(PrivoxyConfigEditor.managedActionFiles(in: try cfg()).first == "yamoxy-cat-a.action")
        #expect(try cfg().contains("\ntoggle 1\n") && !(try cfg()).contains("\ntoggle 0\n"))
    }
}

@Suite struct BundledPrivoxyTests {
    @Test func adaptsTemplate() {
        let dir = URL(fileURLWithPath: "/Users/x/Library/Application Support/KidSafe/privoxy")
        let out = BundledPrivoxy.adapt("confdir .\nlogdir .\n#listen-address [::1]:8118\nlisten-address  127.0.0.1:8118\ntoggle 1\nelliptic-curve-keys 1", dir: dir)
        #expect(out.hasPrefix("confdir \(dir.path)\nlogdir \(dir.path)/log\n#listen-address [::1]:8118\nlisten-address  127.0.0.1:\(BundledPrivoxy.port)\ntoggle 1\n#elliptic-curve-keys 1"))
    }

    @Test func prepareCopiesAndKeepsKidSafeBlock() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-bundle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        // Faux KidSafe.app : Helpers/privoxy + Resources/privoxy-conf
        let app = root.appendingPathComponent("KidSafe.app/Contents")
        let conf = app.appendingPathComponent("Resources/privoxy-conf")
        try FileManager.default.createDirectory(at: conf.appendingPathComponent("templates"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: app.appendingPathComponent("Helpers/privoxy"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.appendingPathComponent("Helpers/privoxy").path)
        try "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleVersion</key><string>1</string></dict></plist>"
            .write(to: app.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        for f in ["match-all.action", "default.action", "default.filter", "trust", "user.action", "user.filter", "VERSION", "templates/blocked"] {
            try f.write(to: conf.appendingPathComponent(f), atomically: true, encoding: .utf8)
        }
        try "confdir .\nlogdir .\nactionsfile user.action\nlisten-address 127.0.0.1:8118\n".write(to: conf.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let bundle = try #require(Bundle(url: root.appendingPathComponent("KidSafe.app")))
        let support = root.appendingPathComponent("support")

        let inst = try #require(try BundledPrivoxy.prepare(bundle: bundle, supportDir: support))
        #expect(FileManager.default.isExecutableFile(atPath: inst.privoxyBinary!.path))
        var cfg = try String(contentsOf: inst.configFile, encoding: .utf8)
        #expect(cfg.contains("listen-address  127.0.0.1:\(BundledPrivoxy.port)"))

        // KidSafe installe ses listes, puis une nouvelle version de l'app réinstalle Privoxy.
        cfg = PrivoxyConfigEditor.apply(actionFiles: ["yamoxy-cat-adult.action"], to: cfg)
        try cfg.write(to: inst.configFile, atomically: true, encoding: .utf8)
        try "2".write(to: support.appendingPathComponent("privoxy/.yamoxy-bundle"), atomically: true, encoding: .utf8)
        let again = try #require(try BundledPrivoxy.prepare(bundle: bundle, supportDir: support))
        #expect(PrivoxyConfigEditor.managedActionFiles(in: try String(contentsOf: again.configFile, encoding: .utf8)) == ["yamoxy-cat-adult.action"])
    }
}

@Suite struct UpdateCheckerTests {
    @Test(arguments: [("0.3.2", "0.3.1", true), ("0.10.0", "0.9.9", true), ("1.0", "0.9.9", true),
                      ("0.3.1", "0.3.1", false), ("0.3.0", "0.3.1", false), ("0.3.1", "0.3", true), ("0.3", "0.3.0", false)])
    func compare(_ a: String, _ b: String, _ newer: Bool) {
        #expect(UpdateChecker.isNewer(a, than: b) == newer)
    }

    @Test func parseGitHubRelease() throws {
        let json = #"{"tag_name":"v0.3.2","html_url":"https://github.com/lls-hcr/kidsafe/releases/tag/v0.3.2","draft":false,"prerelease":false,"assets":[{"name":"privoxy-4.2.0.tar.gz","browser_download_url":"https://x/p.tar.gz"},{"name":"KidSafe.dmg","browser_download_url":"https://x/KidSafe.dmg"}]}"#
        let r = try UpdateChecker.parse(Data(json.utf8))
        #expect(r.version == "0.3.2")
        #expect(r.downloadURL?.absoluteString == "https://x/KidSafe.dmg")
        #expect(r.dmgSHA256 == nil)   // ni « digest » ni empreinte dans les notes
        #expect(throws: UpdateChecker.CheckError.self) { try UpdateChecker.parse(Data("{}".utf8)) }
    }
}

@Suite struct AutoUpdateTests {
    @Test func checksumFromGitHubDigestOrReleaseNotes() throws {
        let h = String(repeating: "ab", count: 32)
        let withDigest = #"{"tag_name":"v0.4.0","html_url":"https://g/r","assets":[{"name":"KidSafe.dmg","browser_download_url":"https://g/KidSafe.dmg","digest":"sha256:"# + h + #""}]}"#
        #expect(try UpdateChecker.parse(Data(withDigest.utf8)).dmgSHA256 == h)
        let inNotes = #"{"tag_name":"v0.4.0","html_url":"https://g/r","body":"Notes\nSHA-256 `KidSafe.dmg`: `"# + h.uppercased() + #"`","assets":[{"name":"KidSafe.dmg","browser_download_url":"https://g/KidSafe.dmg"}]}"#
        #expect(try UpdateChecker.parse(Data(inNotes.utf8)).dmgSHA256 == h)
    }

    @Test func refusesWithoutChecksumOrWithWrongOne() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-upd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("KidSafe.dmg")
        try "pas un vrai dmg".write(to: fake, atomically: true, encoding: .utf8)
        let page = URL(string: "https://g/r")!
        await #expect(throws: AppUpdater.UpdateError.self) {
            try await AppUpdater.prepare(.init(version: "9.9", pageURL: page, downloadURL: fake), currentVersion: "0.1",
                                         bundleID: "app.kidsafe.KidSafe", stagingDir: dir.appendingPathComponent("s1"))
        }
        await #expect(throws: AppUpdater.UpdateError.self) {
            try await AppUpdater.prepare(.init(version: "9.9", pageURL: page, downloadURL: fake, dmgSHA256: String(repeating: "0", count: 64)),
                                         currentVersion: "0.1", bundleID: "app.kidsafe.KidSafe", stagingDir: dir.appendingPathComponent("s2"))
        }
        #expect(!AppUpdater.canReplace(URL(fileURLWithPath: "/Volumes/KidSafe/KidSafe.app")))
    }

    @Test func teamIDOfSignedAndUnsignedCode() throws {
        // Signature ad hoc ou absente : pas de Team ID, donc aucune exigence pour la mise à jour.
        let tool = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-adhoc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tool) }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: tool)
        try AppUpdater.run("/usr/bin/codesign", ["--force", "--sign", "-", tool.path])
        #expect(AppUpdater.teamID(of: tool) == nil)
        #expect(AppUpdater.teamID(of: FileManager.default.temporaryDirectory) == nil)
    }

    // MARK: KidSafe devient Yamoxy

    @Test func checksumInNotesForRenamedDmg() throws {
        let h = String(repeating: "cd", count: 32)
        let json = #"{"tag_name":"v0.9.0","html_url":"https://g/r","body":"SHA-256 `Yamoxy.dmg` : `"# + h + #"`","assets":[{"name":"Yamoxy.dmg","browser_download_url":"https://g/Yamoxy.dmg"}]}"#
        let r = try UpdateChecker.parse(Data(json.utf8))
        #expect(r.dmgSHA256 == h && r.downloadURL?.lastPathComponent == "Yamoxy.dmg")
    }

    /// Fausse app signée ad hoc (un exécutable, un Info.plist) ; `marker` permet de la reconnaître après une copie.
    private func fakeApp(_ url: URL, bundleID: String = "app.kidsafe.KidSafe", version: String = "9.9", marker: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: url.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version,
                                  "CFBundleExecutable": "app", "CFBundlePackageType": "APPL"]
        try info.write(to: url.appendingPathComponent("Contents/Info.plist"))
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: url.appendingPathComponent("Contents/MacOS/app"))
        try marker.write(to: url.appendingPathComponent("Contents/Resources/marker.txt"), atomically: true, encoding: .utf8)
        try AppUpdater.run("/usr/bin/codesign", ["--force", "--sign", "-", url.path])
    }

    /// Installation à la main : seule une KidSafe.app plus ancienne, du même identifiant, est à mettre à la corbeille.
    @Test func findsLeftoverKidSafeApp() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("yamoxy-leftover-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications"), home = root.appendingPathComponent("home")
        try fakeApp(apps.appendingPathComponent("Yamoxy.app"), version: "0.9.0", marker: "nouvelle")
        try fakeApp(apps.appendingPathComponent("KidSafe.app"), version: "0.8.0", marker: "ancienne")
        try fakeApp(home.appendingPathComponent("KidSafe.app"), bundleID: "autre.app", version: "0.1", marker: "autre")
        let me = apps.appendingPathComponent("Yamoxy.app")
        let found = AppUpdater.leftoverOldApps(current: me, bundleID: "app.kidsafe.KidSafe", version: "0.9.0", in: [apps, home, apps])
        #expect(found.map(\.path) == [apps.appendingPathComponent("KidSafe.app").path])
        // Version égale ou plus récente : on n'y touche pas.
        #expect(AppUpdater.leftoverOldApps(current: me, bundleID: "app.kidsafe.KidSafe", version: "0.8.0", in: [apps]).isEmpty)
        // L'app en cours s'appelle encore KidSafe.app : jamais elle-même.
        #expect(AppUpdater.leftoverOldApps(current: apps.appendingPathComponent("KidSafe.app"), bundleID: "app.kidsafe.KidSafe",
                                           version: "0.9.0", in: [apps]).isEmpty)
    }

    private func marker(_ app: URL) -> String? { try? String(contentsOf: app.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8) }

    /// Un .dmg qui contient `Yamoxy.app` (même identifiant) est accepté et préparé sous ce nom ;
    /// une app d'un autre identifiant est refusée.
    @Test func acceptsRenamedAppInDmg() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("kidsafe-yamoxy-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        func dmg(_ name: String, bundleID: String) throws -> (URL, String) {
            let src = dir.appendingPathComponent("src-\(name)-\(bundleID)")
            try fakeApp(src.appendingPathComponent(name), bundleID: bundleID, marker: "nouvelle")
            let out = dir.appendingPathComponent("\(UUID().uuidString).dmg")
            try AppUpdater.run("/usr/bin/hdiutil", ["create", "-quiet", "-fs", "HFS+", "-srcfolder", src.path, "-format", "UDZO", out.path])
            let sha = SHA256Hex(try Data(contentsOf: out))
            return (out, sha)
        }
        let page = URL(string: "https://g/r")!

        let (good, sha) = try dmg("Yamoxy.app", bundleID: "app.kidsafe.KidSafe")
        let staged = try await AppUpdater.prepare(.init(version: "9.9", pageURL: page, downloadURL: good, dmgSHA256: sha),
                                                  currentVersion: "0.8.0", bundleID: "app.kidsafe.KidSafe",
                                                  stagingDir: dir.appendingPathComponent("s1"))
        #expect(staged.lastPathComponent == "Yamoxy.app" && marker(staged) == "nouvelle")

        let (other, sha2) = try dmg("Yamoxy.app", bundleID: "com.example.autre")
        await #expect(throws: AppUpdater.UpdateError.self) {
            try await AppUpdater.prepare(.init(version: "9.9", pageURL: page, downloadURL: other, dmgSHA256: sha2),
                                         currentVersion: "0.8.0", bundleID: "app.kidsafe.KidSafe",
                                         stagingDir: dir.appendingPathComponent("s2"))
        }
    }

    private func SHA256Hex(_ data: Data) -> String {
        // Même calcul que l'app (CryptoKit), via shasum pour ne pas dépendre d'un import de plus.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-sha-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try? data.write(to: file)
        let out = (try? AppUpdater.run("/usr/bin/shasum", ["-a", "256", file.path])) ?? ""
        return String(out.prefix(64))
    }

    /// Le vrai script de remplacement, sans relance, dans un dossier temporaire.
    /// Renvoie le dossier « Applications » une fois le script terminé (il supprime le dossier de préparation en dernier).
    private func runReplace(current: String, staged: String?, existing: [String: String] = [:]) throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("kidsafe-replace-\(UUID().uuidString)")
        let apps = root.appendingPathComponent("Applications"), staging = root.appendingPathComponent("staging")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fakeApp(apps.appendingPathComponent(current), version: "0.8.0", marker: "ancienne")
        for (name, mark) in existing { try fakeApp(apps.appendingPathComponent(name), marker: mark) }
        let stagedURL = staging.appendingPathComponent(staged ?? "Yamoxy.app")
        if staged != nil { try fakeApp(stagedURL, marker: "nouvelle") }   // nil : copie impossible (échec simulé)
        try AppUpdater.scheduleReplace(current: apps.appendingPathComponent(current), staged: stagedURL, stagingDir: staging,
                                       pid: Int32.max, relaunch: false)
        let end = Date().addingTimeInterval(20)
        while fm.fileExists(atPath: staging.path) && Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        #expect(!fm.fileExists(atPath: staging.path))
        return apps
    }

    private func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    @Test func replaceInstallsUnderNewName() throws {
        let apps = try runReplace(current: "KidSafe.app", staged: "Yamoxy.app")
        defer { try? FileManager.default.removeItem(at: apps.deletingLastPathComponent()) }
        #expect(names(apps) == ["Yamoxy.app"])
        #expect(marker(apps.appendingPathComponent("Yamoxy.app")) == "nouvelle")
    }

    @Test func replaceKeepsSameNameAsBefore() throws {
        let apps = try runReplace(current: "KidSafe.app", staged: "KidSafe.app")
        defer { try? FileManager.default.removeItem(at: apps.deletingLastPathComponent()) }
        #expect(names(apps) == ["KidSafe.app"])
        #expect(marker(apps.appendingPathComponent("KidSafe.app")) == "nouvelle")
    }

    /// Une app porte déjà le nouveau nom : on n'y touche pas, la mise à jour se fait sous l'ancien nom.
    @Test func replaceNeverOverwritesAnotherApp() throws {
        let apps = try runReplace(current: "KidSafe.app", staged: "Yamoxy.app", existing: ["Yamoxy.app": "autre"])
        defer { try? FileManager.default.removeItem(at: apps.deletingLastPathComponent()) }
        #expect(names(apps) == ["KidSafe.app", "Yamoxy.app"])
        #expect(marker(apps.appendingPathComponent("KidSafe.app")) == "nouvelle")
        #expect(marker(apps.appendingPathComponent("Yamoxy.app")) == "autre")
    }

    /// Copie impossible : l'ancienne app est remise en place, à son nom, intacte.
    @Test func replaceRestoresOldAppOnFailure() throws {
        let apps = try runReplace(current: "KidSafe.app", staged: nil)
        defer { try? FileManager.default.removeItem(at: apps.deletingLastPathComponent()) }
        #expect(names(apps) == ["KidSafe.app"])
        #expect(marker(apps.appendingPathComponent("KidSafe.app")) == "ancienne")
    }
}

@Suite struct AdvancedTests {
    @Test func editorAndLogOptionsInConfig() {
        let base = ConfigEditorTests.config
        let off = PrivoxyConfigEditor.apply(actionFiles: ["a.action"], to: base)
        #expect(off.contains("enable-edit-actions 0") && !off.contains("debug 1024"))
        let on = PrivoxyConfigEditor.apply(actionFiles: ["a.action"], to: base, options: .init(editActions: true, logBlocked: true))
        #expect(on.contains("enable-edit-actions 1") && on.contains("debug 1024"))
        #expect(on.contains("enforce-blocks 1") && on.contains("enable-remote-toggle 0"))   // protections maintenues
        #expect(PrivoxyConfigEditor.remove(from: on) == base)
    }

    @Test func temporaryPause() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var c = Catalog.default
        #expect(!c.pauseExpired(at: now))
        c.filteringEnabled = false
        #expect(!c.pauseExpired(at: now))                      // pause sans limite : jamais de reprise automatique
        c.pausedUntil = now.addingTimeInterval(30)
        #expect(!c.pauseExpired(at: now.addingTimeInterval(29)))
        #expect(c.pauseExpired(at: now.addingTimeInterval(30)))
        c.filteringEnabled = true
        #expect(!c.pauseExpired(at: now.addingTimeInterval(60)))  // déjà repris
        #expect(Catalog.pauseChoices.allSatisfy { L("app.pause.\(Int($0))") != "app.pause.\(Int($0))" })

        // Enregistrée avec le catalogue ; absente des anciens fichiers.
        c.filteringEnabled = false
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-pause-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try c.save(to: url)
        #expect(try Catalog.load(from: url).pausedUntil == c.pausedUntil)
        let old = try JSONDecoder().decode(Catalog.self, from: Data(#"{"categories": []}"#.utf8))
        #expect(old.pausedUntil == nil && old.filteringEnabled)
    }

    @Test func pauseDisablesPrivoxyEntirely() {
        let base = ConfigEditorTests.config
        for harden in [true, false] {
            let paused = PrivoxyConfigEditor.apply(actionFiles: [], to: base, options: .init(harden: harden, active: false))
            let active = paused.split(separator: "\n").filter { PrivoxyConfigEditor.directiveName(String($0)) == "toggle" }
            #expect(active == ["toggle 0"])
            #expect(PrivoxyConfigEditor.remove(from: paused) == base)
        }
        let unhardened = PrivoxyConfigEditor.apply(actionFiles: ["a.action"], to: base, options: .init(harden: false))
        #expect(unhardened.contains("\ntoggle  1\n") && !unhardened.contains("toggle 0"))
    }

    @Test func relayKeepsListsButFiltersNothing() {
        let base = ConfigEditorTests.config
        for harden in [true, false] {
            let relay = PrivoxyConfigEditor.apply(actionFiles: ["a.action"], to: base, options: .init(harden: harden, relay: true))
            let toggles = relay.split(separator: "\n").filter { PrivoxyConfigEditor.directiveName(String($0)) == "toggle" }
            #expect(toggles == ["toggle 0"])
            // Pas une pause : les listes restent déclarées, et KidSafe les réactive sans rien réinstaller.
            #expect(!PrivoxyConfigEditor.isPaused(relay))
            #expect(PrivoxyConfigEditor.managedActionFiles(in: relay) == ["a.action"])
            #expect(PrivoxyConfigEditor.remove(from: relay) == base)
        }
    }

    @Test func editorClosesAfterDelay() {
        let now = Date()
        #expect(AdvancedSettings(editorUntil: now.addingTimeInterval(60)).editorActive(at: now))
        #expect(!AdvancedSettings(editorUntil: now.addingTimeInterval(-1)).editorActive(at: now))
        #expect(!AdvancedSettings().editorActive(at: now))
    }

    @Test func bypassEntries() {
        #expect(AdvancedSettings.normalizeBypass("*.Exemple.org") == "*.exemple.org")
        #expect(AdvancedSettings.normalizeBypass("https://intranet.corp.example/x") == "intranet.corp.example")
        #expect(AdvancedSettings.normalizeBypass("192.168.1.10") == "192.168.1.10")
        #expect(AdvancedSettings.normalizeBypass("pas valide") == nil)
        let a = AdvancedSettings(proxyBypass: ["localhost", "corp.example"])
        #expect(a.bypassDomains == AdvancedSettings.systemBypass + ["corp.example"])
    }

    /// Règle fixe : ce Mac et le réseau local ne passent jamais par le proxy, quels que soient les réglages enregistrés.
    @Test func localAddressesNeverGoThroughTheProxy() throws {
        let must = ["localhost", "127.0.0.1", "127.0.0.0/8", "*.local", "169.254.0.0/16", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]
        #expect(AdvancedSettings.systemBypass == must)
        #expect(AdvancedSettings().bypassDomains == must)
        // Les ajouts du parent viennent après, sans doublon.
        let fresh = AdvancedSettings(proxyBypass: ["192.168.1.1", "192.168.0.0/16", "corp.example"])
        #expect(fresh.bypassDomains == must + ["192.168.1.1", "corp.example"])
        // Réglages d'avant la 0.9.6 (sans la case), et réglages 0.9.6 où la case avait été décochée : même règle.
        for json in [#"{"logBlocked":false,"proxyBypass":["corp.example"]}"#,
                     #"{"logBlocked":false,"proxyBypass":["corp.example"],"localNetworkDirect":false}"#] {
            let old = try JSONDecoder().decode(AdvancedSettings.self, from: Data(json.utf8))
            #expect(old.bypassDomains == must + ["corp.example"])
            let saved = try JSONDecoder().decode(AdvancedSettings.self, from: JSONEncoder().encode(old))
            #expect(saved == old)
        }
    }

    @Test func olderCatalogsGetDefaultAdvancedSettings() throws {
        let json = #"{"categories":[]}"#
        let c = try JSONDecoder().decode(Catalog.self, from: Data(json.utf8))
        #expect(c.advanced == AdvancedSettings())
    }

    @Test func blockLogLines() {
        let e = BlockLog.parse("2026-11-21 02:30:12.345 0000700001 Crunch: Blocked: www.tiktok.com:443")
        #expect(e?.host == "www.tiktok.com" && e?.target == "www.tiktok.com:443")
        #expect(BlockLog.parse("2026-11-21 02:30:12.345 0000700001 Crunch: Blocked: http://bad.example/page")?.host == "bad.example")
        #expect(BlockLog.parse("2026-11-21 02:30:12.345 0000700001 Request: example.com/") == nil)
    }

    @Test func changePortInConfig() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-port-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        try "confdir /x\nlisten-address  127.0.0.1:8128\n#listen-address [::1]:8118\n".write(to: f, atomically: true, encoding: .utf8)
        try BundledPrivoxy.setPort(8130, configFile: f)
        #expect(SystemStatus.listenAddress(configFile: f).port == 8130)
        #expect(try String(contentsOf: f, encoding: .utf8).contains("#listen-address [::1]:8118"))
    }
}

/// Test d'intégration avec le vrai Privoxy compilé (build/privoxy) : ignoré s'il n'est pas construit.
@Suite(.serialized) struct RealPrivoxyAdvancedTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let privoxy = root.appendingPathComponent("build/privoxy")

    func curl(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "--max-time", "5"] + args
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try? p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    /// KidSafe fermé : Privoxy reste allumé en simple relais (rien n'est bloqué), puis filtre de nouveau au relancement.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: privoxy.appendingPathComponent("privoxy").path)))
    func relayAfterQuit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-relay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("KidSafe.app/Contents")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.privoxy.appendingPathComponent("privoxy"), to: app.appendingPathComponent("Helpers/privoxy"))
        try FileManager.default.copyItem(at: Self.privoxy.appendingPathComponent("conf"), to: app.appendingPathComponent("Resources/privoxy-conf"))
        try FileManager.default.copyItem(at: Self.privoxy.appendingPathComponent("VERSION"), to: app.appendingPathComponent("Resources/privoxy-conf/VERSION"))
        try "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleVersion</key><string>1</string></dict></plist>"
            .write(to: app.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        let bundle = try #require(Bundle(url: root.appendingPathComponent("KidSafe.app")))
        let inst = try #require(try BundledPrivoxy.prepare(bundle: bundle, supportDir: root.appendingPathComponent("support"), port: 8143))
        _ = try inst.install(.init(files: [("yamoxy-cat-t.action", "{ +block{test} }\n.bad.example\n")], options: .init()))
        let ctl = PrivoxyController(binary: inst.privoxyBinary, configFile: inst.configFile, host: "127.0.0.1", port: 8143, useLaunchAgent: false)
        #expect(ctl.start())
        defer { ctl.stop() }
        let status = { self.curl(["-x", "http://127.0.0.1:8143", "-o", "/dev/null", "-w", "%{http_code}", "http://bad.example/"]) }
        #expect(status() == "403")   // bloqué

        // Fermeture de KidSafe : relais. Privoxy répond toujours, mais ne bloque plus rien.
        try inst.updateOptions(.init(relay: true))
        try await Task.sleep(for: .seconds(1))
        #expect(ctl.isListening)
        #expect(status() != "403")
        #expect(!inst.isPaused())

        // Relancement : options normales, le filtrage reprend sans réinstaller les listes.
        try inst.updateOptions(.init())
        try await Task.sleep(for: .seconds(1))
        #expect(status() == "403")
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: privoxy.appendingPathComponent("privoxy").path)))
    func editorLogPortAndReset() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-adv-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        // Faux KidSafe.app contenant le vrai Privoxy compilé.
        let app = root.appendingPathComponent("KidSafe.app/Contents")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.privoxy.appendingPathComponent("privoxy"), to: app.appendingPathComponent("Helpers/privoxy"))
        try FileManager.default.copyItem(at: Self.privoxy.appendingPathComponent("conf"), to: app.appendingPathComponent("Resources/privoxy-conf"))
        try FileManager.default.copyItem(at: Self.privoxy.appendingPathComponent("VERSION"), to: app.appendingPathComponent("Resources/privoxy-conf/VERSION"))
        try "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleVersion</key><string>1</string></dict></plist>"
            .write(to: app.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        let bundle = try #require(Bundle(url: root.appendingPathComponent("KidSafe.app")))
        let support = root.appendingPathComponent("support")

        // Installation sur le port 8141, une liste bloquant bad.example.
        let inst = try #require(try BundledPrivoxy.prepare(bundle: bundle, supportDir: support, port: 8141))
        _ = try inst.install(.init(files: [("yamoxy-cat-t.action", "{ +block{test} }\n.bad.example\n")], options: .init()))
        var ctl = PrivoxyController(binary: inst.privoxyBinary, configFile: inst.configFile, host: "127.0.0.1", port: 8141, useLaunchAgent: false)
        #expect(ctl.start())
        defer { ctl.stop() }
        let proxy = ["-x", "http://127.0.0.1:8141"]

        // Éditeur fermé par défaut, ouvert par l'option (Privoxy relit la config tout seul).
        #expect(curl(proxy + ["http://p.p/edit-actions-list?f=0"]).contains("disabled"))
        try inst.updateOptions(.init(editActions: true, logBlocked: true))
        try await Task.sleep(for: .seconds(1))
        #expect(!curl(proxy + ["http://p.p/edit-actions-list?f=0"]).contains("is disabled"))

        // Journal : un site bloqué apparaît.
        _ = curl(proxy + ["http://bad.example/"])
        var logged = false
        for _ in 0..<15 where !logged {
            try await Task.sleep(for: .milliseconds(200))
            logged = BlockLog.recent(BlockLog.logFile(confDir: inst.confDir)).contains { $0.host == "bad.example" }
        }
        #expect(logged, "journal : \((try? String(contentsOf: BlockLog.logFile(confDir: inst.confDir), encoding: .utf8)) ?? "absent")")

        // Compteurs du moniteur, lus directement sur le port de Privoxy.
        let counters = await Monitor.counters(host: "127.0.0.1", port: 8141)
        #expect(counters != nil && (counters?.requests ?? 0) >= 2 && (counters?.blocked ?? 0) >= 1)
        #expect(counters?.since != nil)

        // Changement de port.
        ctl.stop()
        try BundledPrivoxy.setPort(8142, configFile: inst.configFile)
        ctl = PrivoxyController(binary: inst.privoxyBinary, configFile: inst.configFile, host: "127.0.0.1", port: 8142, useLaunchAgent: false)
        #expect(ctl.start())
        #expect(curl(["-x", "http://127.0.0.1:8142", "http://p.p/"]).contains("8142"))

        // Réinitialisation : user.action d'origine, listes KidSafe conservées.
        try "{ +block } \n.perso.example\n".write(to: inst.confDir.appendingPathComponent("user.action"), atomically: true, encoding: .utf8)
        let reset = try #require(try BundledPrivoxy.reset(bundle: bundle, supportDir: support, port: 8142))
        #expect(!(try String(contentsOf: reset.confDir.appendingPathComponent("user.action"), encoding: .utf8)).contains("perso.example"))
        #expect(PrivoxyConfigEditor.managedActionFiles(in: try String(contentsOf: reset.configFile, encoding: .utf8)).contains("yamoxy-cat-t.action"))
        try reset.testConfig()
    }
}

@Suite(.serialized) struct MonitorTests {
    init() { Localization.forcedLanguage = "fr" }

    @Test func parsesPrivoxyCounters() {
        let html = "<p>   519 out of 3587 requests have been blocked,\n which equals a block rate of 14.47%.</p>"
        let c = Monitor.parseCounters(html)
        #expect(c?.blocked == 519 && c?.requests == 3587)
        #expect(Monitor.parseCounters("<p>nothing</p>") == nil)
    }

    @Test func summarizesLogAndCategories() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-mon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "# x\n{ +block{Yamoxy : Contenus pour adultes} }\n.bad.example\n{ -block }\n.ok.bad.example\n"
            .write(to: dir.appendingPathComponent("yamoxy-cat-adult.action"), atomically: true, encoding: .utf8)
        try "{ +block{Yamoxy : TikTok} }\n.tiktok.com\n".write(to: dir.appendingPathComponent("yamoxy-services.action"), atomically: true, encoding: .utf8)
        let index = Monitor.CategoryIndex(confDir: dir)
        #expect(index.category(of: "www.bad.example") == "Contenus pour adultes")
        #expect(index.category(of: "ok.bad.example") == nil)       // exception : pas une catégorie de blocage
        #expect(index.category(of: "m.tiktok.com") == "TikTok")

        let now = Date()
        func e(_ host: String, _ ago: TimeInterval) -> BlockLog.Entry { .init(date: now.addingTimeInterval(-ago), target: host, host: host) }
        let s = Monitor.summarize([e("www.bad.example", 60), e("www.bad.example", 120), e("tiktok.com", 7200), e("old.example", 9 * 86400)],
                                  index: index, now: now)
        #expect(s.total == 4)
        // Les deux blocages d'il y a 1 et 2 min : heure en cours, ou la précédente juste après l'heure pile.
        #expect(s.perHour.count == 24 && s.perHour.suffix(2).map(\.count).reduce(0, +) >= 2)
        #expect(s.perDay.count == 7 && s.perDay.map(\.count).reduce(0, +) == 3)   // la ligne d'il y a 9 jours est hors période
        #expect(s.topDomains.first?.host == "www.bad.example" && s.topDomains.first?.count == 2)
        #expect(s.perCategory.first?.name == "Contenus pour adultes")

        let html = Dashboard.html(.init(counters: .init(requests: 1000, blocked: 120, since: now), domainsOnLists: 87887,
                                        summary: s, logEnabled: true, version: "0.6.0"))
        #expect(html.contains("Requêtes bloquées") && html.contains("12,0 %") && html.contains("www.bad.example"))
        #expect(!html.contains("http://") && !html.contains("https://"))   // page autonome, aucun appel externe
        #expect(html.contains("yamoxy://dashboard/refresh") && html.contains("Instantané du"))
        #expect(html.contains("Blocages enregistrés (7 jours)"))
        #expect(Dashboard.esc("<b>&\"") == "&lt;b&gt;&amp;&quot;")
    }
}

@Suite(.serialized) struct GuideTests {
    @Test func guideInBothLanguages() throws {
        defer { Localization.forcedLanguage = "fr" }
        Localization.forcedLanguage = "fr"
        let fr = try #require(UserGuide.html(version: "1.0"))
        #expect(fr.contains("Guide d'utilisation") && fr.contains("id=\"desinstaller\"") && fr.contains("lang=\"fr\""))
        Localization.forcedLanguage = "en"
        let en = try #require(UserGuide.html(version: "1.0"))
        #expect(en.contains("User guide") && en.contains("id=\"uninstall\"") && en.contains("lang=\"en\""))
        // Captures intégrées (une par {{shot:…}}), aucun espace réservé restant.
        for page in [fr, en] {
            #expect(page.matches(of: /data:image\/(png|jpeg);base64,/).count == 19)
            #expect(!page.contains("{{shot:"))
        }
        // Chaque lien du sommaire pointe vers une section existante.
        for page in [fr, en] {
            let anchors = page.matches(of: /href="#([a-z\-]+)"/).map { String($0.1) }
            #expect(!anchors.isEmpty)
            for a in anchors { #expect(page.contains("id=\"\(a)\""), "ancre manquante : \(a)") }
        }
    }
}

@Suite struct BlockNotifierTests {
    @Test func reportsOnlyVisibleBlocksOncePerSite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-notify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("log"), withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) throws { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try write("yamoxy-cat-adult.action", "# KidSafe\n\n{ +block{Yamoxy : Adultes} }\n.pornhub.com\n.xvideos.com\n\n{ -block }\n.safe.xvideos.com\n")
        try write("yamoxy-cat-ads.action", "# KidSafe\n\n{ +block{Yamoxy : Publicité} }\n.doubleclick.net\n")
        try write(PrivoxyActions.customBlockFileName, PrivoxyActions.customBlockFile(domains: ["roblox.com"]))
        let tiktok = try #require(SocialService.all.first { $0.id == "tiktok" })
        try write(PrivoxyActions.servicesFileName, PrivoxyActions.servicesFile(blocked: [tiktok]))
        let log = BlockLog.logFile(confDir: dir)
        try "2026-11-21 08:00:00.000 01 Crunch: Blocked: www.pornhub.com:443\n".write(to: log, atomically: true, encoding: .utf8)

        let n = BlockNotifier(confDir: dir)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(n.poll(now: t0) == nil)                       // lignes déjà présentes : ignorées
        func append(_ hosts: [String], partial: String = "") throws {
            let h = try FileHandle(forWritingTo: log); defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: Data((hosts.map { "2026-11-21 08:00:01.000 02 Crunch: Blocked: \($0)\n" }.joined() + partial).utf8))
        }

        try append(["ad.doubleclick.net:443", "unknown.example:443", "safe.xvideos.com:443"])
        #expect(n.poll(now: t0) == nil)                       // publicité, règle de base de Privoxy, exception
        try append(["www.pornhub.com:443", "pornhub.com:443"])
        #expect(n.poll(now: t0) == .init(site: "pornhub.com", reason: "Adultes", key: "pornhub.com"))
        #expect(n.poll(now: t0) == nil)                       // même site : déjà signalé
        try append([], partial: "2026-11-21 08:00:02.000 03 Crunch: Blocked: rob")
        #expect(n.poll(now: t0) == nil)                       // ligne incomplète : attend la suite
        try append([], partial: "lox.com:443\n")
        #expect(n.poll(now: t0)?.reason == L("action.reason.custom"))
        let first = try #require(tiktok.domains.first), second = try #require(tiktok.domains.dropFirst().first)
        try append([first + ":443"])
        #expect(n.poll(now: t0)?.key == "service:" + tiktok.name)
        try append([second + ":443"])
        #expect(n.poll(now: t0) == nil)                       // TikTok : une seule notification pour tous ses domaines
        try append(["http://www.pornhub.com/video"])
        #expect(n.poll(now: t0.addingTimeInterval(BlockNotifier.repeatInterval + 1))?.site == "pornhub.com")

        BlockLog.clear(log)                                   // journal vidé : reprise au début
        #expect(n.poll(now: t0) == nil)
        try append(["xvideos.com:443"])
        #expect(n.poll(now: t0)?.site == "xvideos.com")
    }
}

@Suite struct ProtectionTests {
    @Test func blockWhenClosedNeedsPasswordAndDecodesOldFiles() throws {
        var c = Catalog.default
        #expect(!c.blockWhenClosed && !c.keepsProxyWhenClosed)
        c.blockWhenClosed = true
        #expect(!c.keepsProxyWhenClosed)   // sans mot de passe, n'importe qui peut quitter KidSafe
        c.parentPassword = PasswordHash.make("secret")
        #expect(c.keepsProxyWhenClosed)
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(Catalog.self, from: data).keepsProxyWhenClosed)
        // Fichier d'une version précédente : réglage absent → désactivé.
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json["blockWhenClosed"] = nil
        let old = try JSONDecoder().decode(Catalog.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!old.blockWhenClosed)
    }

    @Test func firefoxRuleKeepsOtherPolicies() {
        let other: [String: Any] = ["EnterprisePoliciesEnabled": true, "DisableTelemetry": true]
        let merged = FirefoxPolicy.merged(other)
        #expect(FirefoxPolicy.isInstalled(merged))
        #expect(merged["DisableTelemetry"] as? Bool == true)
        let removed = FirefoxPolicy.removed(merged)
        #expect(!FirefoxPolicy.isInstalled(removed))
        #expect(removed["DisableTelemetry"] as? Bool == true && removed["EnterprisePoliciesEnabled"] as? Bool == true)
        // Seule la règle de KidSafe : tout est retiré, y compris l'activation des règles.
        #expect(FirefoxPolicy.removed(FirefoxPolicy.merged([:])).isEmpty)
        // Règle présente mais non verrouillée, ou règles désactivées : pas verrouillé.
        #expect(!FirefoxPolicy.isInstalled(["EnterprisePoliciesEnabled": true, "Proxy": ["Mode": "system"]]))
        #expect(!FirefoxPolicy.isInstalled(["Proxy": ["Mode": "system", "Locked": true]]))
        // Liste de propriétés valide pour `defaults import`.
        #expect((try? PropertyListSerialization.data(fromPropertyList: merged, format: .xml, options: 0)) != nil)
    }

    @Test func heartbeatAndEvents() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-events-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let beat = Heartbeat.file(supportDir: dir), events = EventLog.file(supportDir: dir)
        #expect(Heartbeat.lastBeat(beat) == nil)
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        Heartbeat.beat(beat, now: t)
        Heartbeat.beat(beat, now: t.addingTimeInterval(30))
        #expect(Heartbeat.lastBeat(beat).map { abs($0.timeIntervalSince(t.addingTimeInterval(30))) < 1 } == true)
        Heartbeat.clear(beat)
        #expect(Heartbeat.lastBeat(beat) == nil)   // arrêt normal : rien à signaler au lancement suivant

        for i in 0..<(EventLog.keep + 5) {
            EventLog.append(.init(date: t.addingTimeInterval(Double(i) * 60), kind: .unexpectedStop, lastSeen: t), to: events)
        }
        EventLog.append(.init(date: t.addingTimeInterval(-30 * 24 * 3600), kind: .loginItemDisabled), to: events)
        let all = EventLog.load(events)
        #expect(all.count == EventLog.keep)
        // Récents : moins d'une semaine, du plus récent au plus ancien.
        let recent = EventLog.recent(events, now: t.addingTimeInterval(3600 * 2))
        #expect(recent.first?.kind == .unexpectedStop && recent.count == EventLog.keep - 1)
        #expect(recent.first!.date > recent.last!.date)
        Localization.forcedLanguage = "fr"
        defer { Localization.forcedLanguage = nil }
        #expect(EventLog.describe(recent[0], locale: Locale(identifier: "fr")).contains("inattendue"))
    }
}

@Suite struct ListStatusTests {
    @Test func fetcherKnowsWhenAListChanged() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-fetch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("list.txt")
        let src = Catalog.Source(url: file.absoluteString)
        let fetcher = SourceFetcher(cacheDir: dir.appendingPathComponent("cache"))
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        try "a.example\nb.example\n".write(to: file, atomically: true, encoding: .utf8)
        let first = try await fetcher.fetch(src, now: t0)
        #expect(!first.unchanged && !first.fromCache && first.changed == t0)

        // Même contenu : inchangée, la date de changement reste celle du premier téléchargement.
        let same = try await fetcher.fetch(src, now: t0.addingTimeInterval(3600))
        #expect(same.unchanged && same.changed == t0 && same.dataDate == t0.addingTimeInterval(3600))

        try "a.example\nc.example\n".write(to: file, atomically: true, encoding: .utf8)
        let t2 = t0.addingTimeInterval(7200)
        let changed = try await fetcher.fetch(src, now: t2)
        #expect(!changed.unchanged && changed.changed == t2)

        // Source disparue : copie du cache, datée de la dernière vérification réussie.
        try FileManager.default.removeItem(at: file)
        let cached = try await fetcher.fetch(src, now: t0.addingTimeInterval(9000))
        #expect(cached.fromCache && cached.dataDate == t2 && cached.warning != nil)
        #expect(String(decoding: cached.data, as: UTF8.self).contains("c.example"))
    }

    @Test func engineReportsStepsAndStatus() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kidsafe-lists-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let conf = root.appendingPathComponent("conf")
        try FileManager.default.createDirectory(at: conf, withIntermediateDirectories: true)
        try "listen-address 127.0.0.1:8118\nactionsfile user.action\n".write(to: conf.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let list = root.appendingPathComponent("adult.txt")
        try "a.example\nb.example\n".write(to: list, atomically: true, encoding: .utf8)
        var catalog = Catalog(categories: [.init(id: "t", name: "Test", enabled: true, sources: [.init(url: list.absoluteString)])])
        catalog.hardenPrivoxy = false
        let engine = KidSafeEngine(paths: KidSafePaths(supportDir: root.appendingPathComponent("support")))
        let installer = PrivoxyInstaller(confDir: conf, privoxyBinary: nil)

        final class Steps: @unchecked Sendable { var all: [ListProgress] = []; let lock = NSLock() }
        let steps = Steps()
        let r1 = try await engine.apply(catalog, installer: installer) { _, s in steps.lock.lock(); steps.all.append(s); steps.lock.unlock() }
        #expect(steps.all.contains(.converting) && steps.all.last == .installing)
        #expect(steps.all.contains { if case .downloading = $0 { true } else { false } })
        #expect(r1.status.lists["t"]?.changedNow == true && r1.status.lists["t"]?.delta == nil)   // première fois

        let r2 = try await engine.apply(catalog, installer: installer)
        #expect(r2.status.lists["t"]?.changedNow == false && r2.status.lists["t"]?.delta == 0)
        #expect(r2.status.summary(for: ["t"]) == .init(checked: 1, updated: 0, unchanged: 1, failed: 0))

        try "a.example\nb.example\nc.example\n".write(to: list, atomically: true, encoding: .utf8)
        let r3 = try await engine.apply(catalog, installer: installer)
        #expect(r3.status.lists["t"]?.changedNow == true && r3.status.lists["t"]?.delta == 1)

        // Téléchargement impossible : copie utilisée, comptée comme échec dans le résumé.
        try FileManager.default.removeItem(at: list)
        let r4 = try await engine.apply(catalog, installer: installer)
        #expect(r4.status.lists["t"]?.cacheUsed != nil && r4.status.lists["t"]?.error != nil)
        #expect(r4.status.domainCounts["t"] == 3)
        #expect(r4.status.summary(for: ["t"])?.failed == 1)

        // Fichier d'état d'une version précédente : lisible, sans état par liste.
        let old = try JSONDecoder().decode(KidSafeStatus.self, from: Data(#"{"domainCounts":{"t":3},"failures":{},"warnings":{}}"#.utf8))
        #expect(old.lists.isEmpty && old.domainCounts["t"] == 3)
    }
}

/// KidSafe devient Yamoxy (0.9.0) : ce qu'a laissé KidSafe est repris, sans rien perdre ni laisser de trace.
@Suite struct RenameToYamoxyTests {
    static let legacyConfig = """
    confdir /old/privoxy
    actionsfile default.action
    # >>> KidSafe : bloc géré automatiquement, ne pas modifier >>>
    actionsfile kidsafe-cat-adult.action
    actionsfile kidsafe-allow.action
    toggle 1
    # <<< KidSafe <<<
    #KidSafe-désactivé# toggle  1
    actionsfile user.action

    """

    @Test func configEditorTakesOverKidSafeBlock() {
        let old = Self.legacyConfig
        #expect(PrivoxyConfigEditor.hasBlock(old))
        #expect(PrivoxyConfigEditor.managedActionFiles(in: old) == ["kidsafe-cat-adult.action", "kidsafe-allow.action"])
        // Retrait : bloc enlevé, directive d'origine restaurée.
        let removed = PrivoxyConfigEditor.remove(from: old)
        #expect(!removed.contains("KidSafe") && removed.contains("\ntoggle  1\n"))
        // Remplacement : un seul bloc, au nouveau nom.
        let new = PrivoxyConfigEditor.apply(actionFiles: ["yamoxy-cat-adult.action"], to: old)
        #expect(!new.contains("KidSafe") && new.components(separatedBy: PrivoxyConfigEditor.beginMarker).count == 2)
        #expect(PrivoxyConfigEditor.managedActionFiles(in: new) == ["yamoxy-cat-adult.action"])
        // Pause écrite par KidSafe : toujours reconnue.
        #expect(PrivoxyConfigEditor.isPaused("# >>> KidSafe : bloc géré automatiquement, ne pas modifier >>>\n# KidSafe : filtrage en pause\n# <<< KidSafe <<<\n"))
    }

    @Test func installerRemovesKidSafeFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-inst-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Self.legacyConfig.write(to: dir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("kidsafe-cat-adult.action"), atomically: true, encoding: .utf8)
        let r = try PrivoxyInstaller(confDir: dir).install(.init(files: [("yamoxy-cat-adult.action", "A")], options: .init()))
        #expect(r.removed == ["kidsafe-cat-adult.action"])
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.lowercased().contains("kidsafe") }
        #expect(left.isEmpty)
        #expect(!(try String(contentsOf: dir.appendingPathComponent("config"), encoding: .utf8)).contains("KidSafe"))
    }

    /// Faux .app contenant un Privoxy factice et ses fichiers par défaut.
    private func fakeBundle(_ root: URL) throws -> Bundle {
        let app = root.appendingPathComponent("Yamoxy.app/Contents")
        let conf = app.appendingPathComponent("Resources/privoxy-conf")
        let fm = FileManager.default
        try fm.createDirectory(at: conf.appendingPathComponent("templates"), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: app.appendingPathComponent("Helpers/privoxy"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.appendingPathComponent("Helpers/privoxy").path)
        try "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleVersion</key><string>0.9.0</string></dict></plist>"
            .write(to: app.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        for f in ["match-all.action", "default.action", "default.filter", "trust", "user.action", "user.filter", "VERSION", "templates/blocked"] {
            try f.write(to: conf.appendingPathComponent(f), atomically: true, encoding: .utf8)
        }
        try "confdir .\nlogdir .\nactionsfile default.action\nactionsfile user.action\nlisten-address 127.0.0.1:8118\n"
            .write(to: conf.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        return try #require(Bundle(url: root.appendingPathComponent("Yamoxy.app")))
    }

    @Test func prepareConvertsKidSafeFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("yamoxy-prep-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let bundle = try fakeBundle(root)
        let support = root.appendingPathComponent("Yamoxy")
        let dir = BundledPrivoxy.installDir(supportDir: support)
        try fm.createDirectory(at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        // État laissé par KidSafe 0.8 : config, deux listes, marque de version, règles de l'utilisateur.
        try Self.legacyConfig.write(to: dir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "# KidSafe — Adultes\n\n{ +block{KidSafe : Adultes} }\n.bad.example\n".write(to: dir.appendingPathComponent("kidsafe-cat-adult.action"), atomically: true, encoding: .utf8)
        try "# KidSafe — Liste blanche\n\n{ -block }\n.ok.example\n".write(to: dir.appendingPathComponent("kidsafe-allow.action"), atomically: true, encoding: .utf8)
        try "0.8.0/4.2.0".write(to: dir.appendingPathComponent(".kidsafe-bundle"), atomically: true, encoding: .utf8)
        try "{ +block }\n.mine.example\n".write(to: dir.appendingPathComponent("user.action"), atomically: true, encoding: .utf8)

        let inst = try #require(try BundledPrivoxy.prepare(bundle: bundle, supportDir: support))
        let cfg = try String(contentsOf: inst.configFile, encoding: .utf8)
        #expect(PrivoxyConfigEditor.managedActionFiles(in: cfg) == ["yamoxy-cat-adult.action", "yamoxy-allow.action"])
        #expect(!cfg.contains("KidSafe") && cfg.contains("confdir \(dir.path)"))
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        #expect(!names.contains { $0.lowercased().contains("kidsafe") })
        let adult = try String(contentsOf: dir.appendingPathComponent("yamoxy-cat-adult.action"), encoding: .utf8)
        #expect(adult == "# Yamoxy — Adultes\n\n{ +block{Yamoxy : Adultes} }\n.bad.example\n", "\(adult.debugDescription)")
        // Les règles personnelles sont gardées.
        #expect(try String(contentsOf: dir.appendingPathComponent("user.action"), encoding: .utf8).contains("mine.example"))
    }

    @Test func movesKidSafeFolder() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("yamoxy-move-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let old = base.appendingPathComponent("KidSafe"), new = base.appendingPathComponent("Yamoxy")
        let oldPaths = KidSafePaths(supportDir: old)
        // Pas encore de dossier : le nouveau nom.
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        #expect(KidSafePaths.resolve(base: base).supportDir.path == new.path)
        #expect(KidSafePaths.migrateLegacy(base: base, stopPrivoxy: { _ in Issue.record("rien à arrêter") }) == .nothing)

        // Dossier de KidSafe : catalogue avec une liste importée du disque, Privoxy installé.
        try fm.createDirectory(at: BundledPrivoxy.installDir(supportDir: old), withIntermediateDirectories: true)
        try "0.8.0/4.2.0".write(to: BundledPrivoxy.installDir(supportDir: old).appendingPathComponent(".kidsafe-bundle"), atomically: true, encoding: .utf8)
        let src = base.appendingPathComponent("ma-liste.txt")
        try "bad.example\n".write(to: src, atomically: true, encoding: .utf8)
        var catalog = Catalog.default
        try catalog.addLocalList(file: src, id: "perso", name: "Perso", listsDir: oldPaths.listsDir)
        try catalog.save(to: oldPaths.catalogFile)
        #expect(KidSafePaths.resolve(base: base).supportDir.path == old.path)   // tant qu'il n'est pas déplacé

        var stopped: URL?
        #expect(KidSafePaths.migrateLegacy(base: base, stopPrivoxy: { stopped = $0 }) == .moved)
        #expect(stopped?.path == old.path)
        #expect(!fm.fileExists(atPath: old.path) && KidSafePaths.resolve(base: base).supportDir.path == new.path)
        let moved = try Catalog.load(from: KidSafePaths(supportDir: new).catalogFile)
        let raw = try #require(moved.categories.first { $0.id == "perso" }?.sources.first?.url)
        let url = try #require(URL(string: raw))
        #expect(url.path == KidSafePaths(supportDir: new).listsDir.appendingPathComponent("perso.txt").path)
        #expect(fm.fileExists(atPath: url.path))
        // Marque de version effacée : la config de Privoxy sera régénérée avec les nouveaux chemins.
        #expect(!fm.fileExists(atPath: BundledPrivoxy.installDir(supportDir: new).appendingPathComponent(".kidsafe-bundle").path))

        // Les deux dossiers existent (cas improbable) : on ne touche à rien.
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        #expect(KidSafePaths.migrateLegacy(base: base, stopPrivoxy: { _ in Issue.record("rien à arrêter") }) == .nothing)
        #expect(fm.fileExists(atPath: old.path) && fm.fileExists(atPath: new.path))
    }
}

/// Ligne d'état sous « Configurer / Retirer le proxy / Vérifier » : chaque clic doit donner un message clair.
@Suite(.serialized) struct ProxyActionStatusTests {
    /// 14:32 aujourd'hui, heure locale.
    let at = Calendar.current.date(bySettingHour: 14, minute: 32, second: 0, of: Date())!

    @Test func everyStepAndResultIsTranslated() {
        defer { Localization.forcedLanguage = "fr" }
        for lang in ["fr", "en"] {
            Localization.forcedLanguage = lang
            let steps: [ProxyActionStatus.Step] = [.startingPrivoxy, .settingProxy, .removingProxy, .checking]
            for s in steps {
                let p = ProxyActionStatus.progress(s)
                #expect(p.isProgress && !p.text.hasPrefix("proxy.") && p.text.hasSuffix("…"), "\(lang) \(s)")
            }
            var all: [ProxyActionStatus] = []
            for action in [ProxyActionStatus.Action.configure, .remove, .check] {
                for (running, ok) in [(true, true), (true, false), (false, true), (false, false)] {
                    all.append(.result(action, at: at, privoxyRunning: running, systemProxyOK: ok))
                }
                all.append(.result(action, at: at, privoxyRunning: true, systemProxyOK: true, error: "execution error: User canceled. (-128)"))
            }
            all.append(.result(.configure, at: at, privoxyRunning: false, systemProxyOK: false, privoxyFailed: true))
            for r in all {
                #expect(!r.isProgress && !r.text.contains("proxy.") && !r.text.contains("%@"), "\(lang) : \(r.text)")
            }
        }
    }

    @Test func configure() {
        defer { Localization.forcedLanguage = "fr" }
        Localization.forcedLanguage = "fr"
        let ok = ProxyActionStatus.result(.configure, at: at, privoxyRunning: true, systemProxyOK: true)
        #expect(ok.kind == .success)
        #expect(ok.text == "Proxy configuré à 14:32 : Privoxy répond et le Mac passe par le filtre.")
        let half = ProxyActionStatus.result(.configure, at: at, privoxyRunning: true, systemProxyOK: false)
        #expect(half.kind == .warning && half.text == "Configuration terminée à 14:32, mais le proxy du Mac n'est pas en place.")
        let failed = ProxyActionStatus.result(.configure, at: at, privoxyRunning: true, systemProxyOK: false, error: "networksetup")
        #expect(failed.kind == .failure && failed.text == "Le proxy n'a pas pu être réglé : networksetup")
        let noPrivoxy = ProxyActionStatus.result(.configure, at: at, privoxyRunning: false, systemProxyOK: false, privoxyFailed: true)
        #expect(noPrivoxy.kind == .failure && noPrivoxy.text.hasPrefix("Privoxy n'a pas démarré"))
        // Mot de passe administrateur refusé (-128) : annulé, pas une erreur.
        let cancelled = ProxyActionStatus.result(.configure, at: at, privoxyRunning: true, systemProxyOK: false, error: "User canceled. (-128)")
        #expect(cancelled.kind == .cancelled && cancelled.text == "Annulé : rien n'a été modifié.")
    }

    @Test func remove() {
        defer { Localization.forcedLanguage = "fr" }
        Localization.forcedLanguage = "fr"
        let ok = ProxyActionStatus.result(.remove, at: at, privoxyRunning: true, systemProxyOK: false)
        #expect(ok.kind == .success && ok.text == "Proxy retiré à 14:32 : le filtrage est désactivé pour tout le Mac.")
        let still = ProxyActionStatus.result(.remove, at: at, privoxyRunning: true, systemProxyOK: true)
        #expect(still.kind == .warning && still.text.hasPrefix("Retrait terminé à 14:32, mais"))
        #expect(ProxyActionStatus.result(.remove, at: at, privoxyRunning: true, systemProxyOK: true, error: "(-128)").kind == .cancelled)
    }

    @Test func check() {
        defer { Localization.forcedLanguage = "fr" }
        Localization.forcedLanguage = "fr"
        let ok = ProxyActionStatus.result(.check, at: at, privoxyRunning: true, systemProxyOK: true)
        #expect(ok.kind == .success && ok.text == "Vérifié à 14:32 : tout est en ordre.")
        #expect(ProxyActionStatus.result(.check, at: at, privoxyRunning: false, systemProxyOK: true).text
                == "Vérifié à 14:32 : Privoxy ne répond pas. Cliquez sur « Configurer ».")
        #expect(ProxyActionStatus.result(.check, at: at, privoxyRunning: true, systemProxyOK: false).text
                == "Vérifié à 14:32 : le proxy du Mac n'est pas en place. Cliquez sur « Configurer ».")
        let both = ProxyActionStatus.result(.check, at: at, privoxyRunning: false, systemProxyOK: false)
        #expect(both.kind == .warning && both.text.contains("Privoxy ne répond pas et le proxy du Mac"))
        Localization.forcedLanguage = "en"
        // L'heure anglaise contient une espace insécable fine (« 2:32 PM ») : on vérifie autour.
        let en = ProxyActionStatus.result(.check, at: at, privoxyRunning: true, systemProxyOK: false).text
        #expect(en.hasPrefix("Checked at 2:32") && en.hasSuffix("PM: the Mac's proxy is not set. Click “Set up”."))
    }

    /// Une vérification instantanée reste visible un instant (sinon : « il ne se passe rien »).
    @Test func progressStaysVisible() {
        #expect(ProxyActionStatus.minimumProgress >= 0.4 && ProxyActionStatus.minimumProgress <= 1)
    }
}

/// Mot de passe parent : quand Yamoxy est verrouillé, ce qui le déverrouille, combien de temps.
@Suite struct ParentLockTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let pw = PasswordHash.make("Licorne-42", iterations: 1000)

    @Test func withoutPasswordNothingIsLocked() {
        var lock = ParentLock()
        #expect(!lock.isLocked(password: nil, at: t0))
        do { let ok = lock.unlock(password: nil, attempt: "", at: t0); #expect(ok) }
        #expect(!lock.isLocked(password: nil, at: t0.addingTimeInterval(3600)))
    }

    @Test func passwordLocksUntilTheRightOneIsTyped() {
        var lock = ParentLock()
        #expect(lock.isLocked(password: pw, at: t0))
        for wrong in ["", "licorne-42", "Licorne-4", "Licorne-42 ", "LICORNE-42"] {
            do { let ok = lock.unlock(password: pw, attempt: wrong, at: t0); #expect(!ok) }
            #expect(lock.isLocked(password: pw, at: t0))
        }
        do { let ok = lock.unlock(password: pw, attempt: "Licorne-42", at: t0); #expect(ok) }
        #expect(!lock.isLocked(password: pw, at: t0))
    }

    @Test func relocksAfterFiveMinutes() {
        var lock = ParentLock()
        do { let ok = lock.unlock(password: pw, attempt: "Licorne-42", at: t0); #expect(ok) }
        #expect(!lock.isLocked(password: pw, at: t0.addingTimeInterval(4 * 60 + 59)))
        #expect(lock.isLocked(password: pw, at: t0.addingTimeInterval(5 * 60)))
        lock.expire(at: t0.addingTimeInterval(60))
        #expect(lock.unlockedUntil != nil)          // pas encore expiré
        lock.expire(at: t0.addingTimeInterval(5 * 60))
        #expect(lock.unlockedUntil == nil)
        #expect(lock.isLocked(password: pw, at: t0.addingTimeInterval(5 * 60)))
    }

    @Test func lockNowAndWrongAttemptKeepState() {
        var lock = ParentLock()
        do { let ok = lock.unlock(password: pw, attempt: "Licorne-42", at: t0); #expect(ok) }
        // Une mauvaise saisie pendant le déverrouillage ne le prolonge pas et ne l'annule pas.
        let until = lock.unlockedUntil
        do { let ok = lock.unlock(password: pw, attempt: "faux", at: t0.addingTimeInterval(60)); #expect(!ok) }
        #expect(lock.unlockedUntil == until)
        lock.lock()
        #expect(lock.isLocked(password: pw, at: t0.addingTimeInterval(1)))
    }

    @Test func newPasswordOrAdminResetUnlocks() {
        var lock = ParentLock()
        lock.unlockByParent(at: t0)
        #expect(!lock.isLocked(password: pw, at: t0.addingTimeInterval(60)))
        #expect(lock.isLocked(password: pw, at: t0.addingTimeInterval(ParentLock.unlockDuration)))
    }

    @Test func hashIsSaltedStrictAndRobust() {
        let accents = PasswordHash.make("Éléphant vert 🦎", iterations: 1000)
        #expect(accents.verify("Éléphant vert 🦎"))
        #expect(!accents.verify("Elephant vert 🦎"))
        let again = PasswordHash.make("Licorne-42", iterations: 1000)
        #expect(again.salt != pw.salt && again.hash != pw.hash && again.verify("Licorne-42"))
        #expect(PasswordHash.make("x").iterations == PasswordHash.defaultIterations)
        // Fichier abîmé ou modifié à la main : refusé, jamais accepté par erreur.
        var tampered = pw
        tampered.hash = PasswordHash.make("autre", iterations: 1000).hash
        #expect(!tampered.verify("Licorne-42") && !tampered.verify("autre"))
        var garbage = pw
        garbage.salt = "pas du base64 !"
        #expect(!garbage.verify("Licorne-42"))
        garbage = pw
        garbage.hash = ""
        #expect(!garbage.verify("Licorne-42") && !garbage.verify(""))
    }

    @Test func passwordSurvivesSaveAndRemovalTurnsOffBlockWhenClosed() throws {
        var c = Catalog.default
        c.parentPassword = pw
        c.blockWhenClosed = true
        let loaded = try JSONDecoder().decode(Catalog.self, from: JSONEncoder().encode(c))
        #expect(loaded.parentPassword?.verify("Licorne-42") == true)
        #expect(loaded.keepsProxyWhenClosed)
        // Le mot de passe lui-même n'est jamais écrit dans le fichier.
        let text = String(decoding: try JSONEncoder().encode(c), as: UTF8.self)
        #expect(!text.contains("Licorne"))
        c.removeParentPassword()
        #expect(c.parentPassword == nil && !c.blockWhenClosed && !c.keepsProxyWhenClosed)
    }
}

/// Plusieurs comptes sur le Mac : qui filtre réellement (page show-status de Privoxy) ?
@Suite struct ProxyOwnerTests {
    /// Extrait réel de http://p.p/show-status (Privoxy 4.2.0) : un commentaire sépare le port de la virgule.
    @Test func realStatusPageWithCommentBeforeTheComma() {
        let html = """
        <h1>
          This is <a href="https://www.privoxy.org/">Privoxy</a> 4.2.0 on localhost (127.0.0.1), port 8128<!-- @if-can-toggle-start -->,
          enabled<!-- if-can-toggle-end@ -->
        </h1>
        <li>/Users/lea/Library/Application Support/Yamoxy/privoxy/config</li>
        """
        let on = ProxyOwner.parse(showStatus: html, endpoint: .init(host: "127.0.0.1", port: 8128), home: "/Users/tom")
        #expect(on.owner == .otherAccount("lea"))
        #expect(on.filtering == true)
        let off = ProxyOwner.parse(showStatus: html.replacingOccurrences(of: "enabled<", with: "disabled<"),
                                   endpoint: .init(host: "127.0.0.1", port: 8128), home: "/Users/tom")
        #expect(off.filtering == false)
    }

    let e = SystemStatus.Endpoint(host: "127.0.0.1", port: 8128)

    func page(_ state: String, _ path: String) -> String {
        """
        <p>This is <a href="https://www.privoxy.org/">Privoxy</a> 4.2.0 on localhost (127.0.0.1), port 8128,
                  \(state)
        </p><table><tr><td><a href="/show-status?file=actions&index=0">\(path)/match-all.action</a></td></tr></table>
        """
    }

    @Test func anotherAccountFilters() {
        let o = ProxyOwner.parse(showStatus: page("enabled", "/Users/lea/Library/Application Support/Yamoxy/privoxy"),
                                 endpoint: e, home: "/Users/tom")
        #expect(o.owner == .otherAccount("lea"))
        #expect(o.filtering == true)
        #expect(o.endpoint == e)
    }

    @Test func thisAccountAndPaused() {
        let o = ProxyOwner.parse(showStatus: page("disabled", "/Users/lea/Library/Application Support/Yamoxy/privoxy"),
                                 endpoint: e, home: "/Users/lea")
        #expect(o.owner == .thisAccount)
        #expect(o.filtering == false)
        // Ancien dossier KidSafe : c'est toujours le compte qui compte.
        let old = ProxyOwner.parse(showStatus: page("enabled", "/Users/lea/Library/Application Support/KidSafe/privoxy"),
                                   endpoint: e, home: "/Users/lea")
        #expect(old.owner == .thisAccount)
    }

    @Test func privoxyOutsideAccountsOrNotPrivoxy() {
        let brew = ProxyOwner.parse(showStatus: page("enabled", "/opt/homebrew/etc/privoxy"), endpoint: e, home: "/Users/lea")
        #expect(brew.owner == .otherPrivoxy && brew.filtering == true)
        let other = ProxyOwner.parse(showStatus: "<html>Squid proxy /Users/lea/</html>", endpoint: e, home: "/Users/lea")
        #expect(other.owner == .unknown && other.filtering == nil)
    }
}

/// Réglages de tout le Mac (0.10) : profil « Ce Mac », reprise d'un catalogue 0.9, fichier.
@Suite struct ProfileStoreTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID().uuidString).json")
    }

    @Test func freshStoreHasOneProfileForEveryAccount() {
        let store = ProfileStore.fresh(catalog: .default, name: "Ce Mac")
        #expect(store.isValid)
        #expect(store.profiles.map(\.id) == [ProfileStore.thisMacID])
        #expect(store.parentPassword == nil)
        #expect(store.profile(forAccount: "lea").id == ProfileStore.thisMacID)
        #expect(store.profile(forAccount: nil).id == ProfileStore.thisMacID)
    }

    @Test func importingA09CatalogMovesThePasswordToTheMac() {
        var old = Catalog.default
        old.blockedDomains = ["www.letemps.ch"]
        old.parentPassword = PasswordHash.make("secret", iterations: 1000)
        let store = ProfileStore.importing(legacy: old, name: "Ce Mac")
        #expect(store.parentPassword?.verify("secret") == true)
        let profile = store.profile(forAccount: "tom")
        #expect(profile.catalog.blockedDomains == ["www.letemps.ch"])
        #expect(profile.catalog.parentPassword == nil)
        #expect(profile.catalog.categories == old.categories)
    }

    @Test func unknownOrStaleAssignmentFallsBackToDefault() {
        var store = ProfileStore.fresh(catalog: .default, name: "Ce Mac")
        var strict = Catalog.default
        strict.strictMode = true
        store.profiles.append(.init(id: "lea", name: "Léa", catalog: strict))
        store.assignments = ["lea": "lea", "tom": "disparu"]
        #expect(store.isValid)
        #expect(store.profile(forAccount: "lea").catalog.strictMode)
        #expect(store.profile(forAccount: "tom").id == ProfileStore.thisMacID)
        #expect(store.profile(forAccount: "inconnu").id == ProfileStore.thisMacID)
    }

    @Test func updateNeverStoresAPasswordInAProfile() {
        var store = ProfileStore.fresh(catalog: .default, name: "Ce Mac")
        let ok = store.update(profileID: ProfileStore.thisMacID) {
            $0.blockedDomains.append("tiktok.com")
            $0.parentPassword = PasswordHash.make("x", iterations: 1000)
        }
        #expect(ok)
        #expect(store.profiles[0].catalog.blockedDomains.contains("tiktok.com"))
        #expect(store.profiles[0].catalog.parentPassword == nil)
        let missing = store.update(profileID: "absent") { $0.strictMode = true }
        #expect(!missing)
    }

    @Test func saveAndLoadRoundTripWithPrivatePermissions() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        var store = ProfileStore.importing(legacy: .default, name: "Ce Mac")
        store.parentPassword = PasswordHash.make("pw", iterations: 1000)
        try store.save(to: url)
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        #expect(try ProfileStore.load(from: url) == store)
        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains("\"pw\""))
    }

    @Test func refusesNewerOrBrokenFiles() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        var store = ProfileStore.fresh(catalog: .default, name: "Ce Mac")
        store.version = ProfileStore.currentVersion + 1
        try store.save(to: url)
        #expect(throws: ProfileStore.LoadError.newerVersion(ProfileStore.currentVersion + 1)) { try ProfileStore.load(from: url) }

        store.version = ProfileStore.currentVersion
        store.defaultProfileID = "absent"
        try store.save(to: url)
        #expect(throws: ProfileStore.LoadError.invalid) { try ProfileStore.load(from: url) }

        try Data("{pas du json".utf8).write(to: url)
        #expect(throws: (any Error).self) { try ProfileStore.load(from: url) }
    }
}

/// Règles du service système (0.10) : qui peut modifier, mot de passe parent, frein aux essais.
@Suite struct ServiceLogicTests {
    private let admin = ServiceClientInfo(uid: 501, isAdmin: true)
    private let child = ServiceClientInfo(uid: 502, isAdmin: false)
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func logic(password: String? = nil) -> ServiceLogic {
        var store = ProfileStore.fresh(catalog: .default, name: "Ce Mac")
        store.parentPassword = password.map { PasswordHash.make($0, iterations: 1000) }
        var l = ServiceLogic(store: store)
        l.hashIterations = 1000
        return l
    }

    private func changed() -> Catalog {
        var c = Catalog.default
        c.blockedDomains = ["tiktok.com"]
        return c
    }

    @Test func withoutPasswordOnlyAnAdminCanModify() {
        var l = logic()
        var s = ServiceSession()
        let denied = l.handle(.setCatalog(changed()), client: child, session: &s, at: t0)
        #expect(denied.reply.error == .adminOnly)
        #expect(denied.effects.isEmpty)
        #expect(denied.reply.catalog == nil)
        #expect(l.store.profiles[0].catalog.blockedDomains.isEmpty)

        let ok = l.handle(.setCatalog(changed()), client: admin, session: &s, at: t0)
        #expect(ok.reply.error == nil)
        #expect(ok.effects == [.save, .reapply])
        #expect(ok.reply.catalog?.blockedDomains == ["tiktok.com"])
    }

    @Test func statusIsOpenButHidesSettingsFromLockedClients() {
        var l = logic(password: "secret")
        var s = ServiceSession()
        let r = l.handle(.status, client: child, session: &s, at: t0).reply
        #expect(r.error == nil)
        #expect(r.hasPassword)
        #expect(!r.canModify)
        #expect(r.catalog == nil)
        #expect(r.profileName == "Ce Mac")
    }

    @Test func passwordLocksEveryoneUntilTypedOnThatConnection() {
        var l = logic(password: "secret")
        var parent = ServiceSession(), other = ServiceSession()
        // Verrouillé : même un administrateur ne modifie rien.
        #expect(l.handle(.setCatalog(changed()), client: admin, session: &parent, at: t0).reply.error == .locked)
        #expect(l.handle(.unlock(password: "Secret"), client: child, session: &parent, at: t0).reply.error == .wrongPassword)
        #expect(l.handle(.setCatalog(changed()), client: child, session: &parent, at: t0).reply.error == .locked)
        // Bon mot de passe, saisi depuis le compte de l'enfant (« Mode parent ») : cette connexion peut modifier.
        let unlocked = l.handle(.unlock(password: "secret"), client: child, session: &parent, at: t0).reply
        #expect(unlocked.error == nil)
        #expect(unlocked.canModify)
        #expect(l.handle(.setCatalog(changed()), client: child, session: &parent, at: t0).effects == [.save, .reapply])
        // Une autre connexion reste verrouillée.
        #expect(l.handle(.setCatalog(.default), client: child, session: &other, at: t0).reply.error == .locked)
        #expect(l.store.profiles[0].catalog.blockedDomains == ["tiktok.com"])
    }

    @Test func unlockExpiresAndLockRelocks() {
        var l = logic(password: "secret")
        var s = ServiceSession()
        _ = l.handle(.unlock(password: "secret"), client: child, session: &s, at: t0)
        let later = t0.addingTimeInterval(ParentLock.unlockDuration + 1)
        #expect(l.handle(.setCatalog(changed()), client: child, session: &s, at: later).reply.error == .locked)
        _ = l.handle(.unlock(password: "secret"), client: child, session: &s, at: later)
        #expect(l.handle(.lock, client: child, session: &s, at: later).reply.canModify == false)
        #expect(l.handle(.setCatalog(changed()), client: child, session: &s, at: later).reply.error == .locked)
    }

    @Test func repeatedWrongPasswordsAreThrottledAcrossConnections() {
        var l = logic(password: "secret")
        for i in 0..<AttemptThrottle.freeAttempts {
            var s = ServiceSession()   // nouvelle connexion à chaque essai
            #expect(l.handle(.unlock(password: "faux\(i)"), client: child, session: &s, at: t0).reply.error == .wrongPassword)
        }
        var s = ServiceSession()
        // Même le bon mot de passe est refusé pendant l'attente.
        let blocked = l.handle(.unlock(password: "secret"), client: child, session: &s, at: t0.addingTimeInterval(5)).reply
        #expect(blocked.error == .throttled)
        #expect(blocked.retryAfter == t0.addingTimeInterval(AttemptThrottle.baseDelay))
        #expect(!blocked.canModify)
        // Après l'attente : le bon mot de passe passe et remet le compteur à zéro.
        let after = t0.addingTimeInterval(AttemptThrottle.baseDelay + 1)
        #expect(l.handle(.unlock(password: "secret"), client: child, session: &s, at: after).reply.error == nil)
        #expect(l.throttle.failures == 0)
    }

    @Test func throttleDelayDoublesUpToTheMaximum() {
        var t = AttemptThrottle()
        for _ in 0..<AttemptThrottle.freeAttempts - 1 { t.recordFailure(at: t0) }
        #expect(t.canTry(at: t0))
        t.recordFailure(at: t0)
        #expect(t.blockedUntil == t0.addingTimeInterval(30))
        t.recordFailure(at: t0)
        #expect(t.blockedUntil == t0.addingTimeInterval(60))
        for _ in 0..<20 { t.recordFailure(at: t0) }
        #expect(t.blockedUntil == t0.addingTimeInterval(AttemptThrottle.maxDelay))
    }

    @Test func settingAndRemovingThePassword() {
        var l = logic()
        var s = ServiceSession(), childSession = ServiceSession()
        // Un enfant ne peut pas poser son propre mot de passe sur un Mac pas encore protégé.
        #expect(l.handle(.setPassword("pirate"), client: child, session: &childSession, at: t0).reply.error == .adminOnly)
        #expect(l.store.parentPassword == nil)

        let set = l.handle(.setPassword("  nouveau  "), client: admin, session: &s, at: t0)
        #expect(set.effects == [.save])
        #expect(l.store.parentPassword?.verify("nouveau") == true)
        #expect(set.reply.canModify)   // celui qui vient de le choisir reste déverrouillé

        var c = Catalog.default
        c.blockWhenClosed = true
        _ = l.handle(.setCatalog(c), client: admin, session: &s, at: t0)
        // Le supprimer : il faut d'abord le saisir, même si la connexion est encore déverrouillée.
        #expect(l.handle(.setPassword(nil), client: admin, session: &s, at: t0).reply.error == .locked)
        #expect(l.store.parentPassword != nil)
        #expect(l.handle(.unlock(password: "nouveau"), client: admin, session: &s, at: t0).reply.error == nil)
        let removed = l.handle(.setPassword(nil), client: admin, session: &s, at: t0)
        #expect(removed.effects == [.save, .reapply])
        #expect(l.store.parentPassword == nil)
        #expect(l.store.profiles[0].catalog.blockWhenClosed == false)
    }

    @Test func changingOrRemovingThePasswordNeedsItJustEntered() {
        var l = logic(password: "secret")
        var s = ServiceSession()
        // Déverrouillé depuis trois minutes : les réglages passent, pas le mot de passe.
        _ = l.handle(.unlock(password: "secret"), client: admin, session: &s, at: t0)
        let later = t0.addingTimeInterval(ParentLock.proofDuration + 60)
        #expect(l.handle(.status, client: admin, session: &s, at: later).reply.canModify)
        #expect(l.handle(.setPassword("autre"), client: admin, session: &s, at: later).reply.error == .locked)
        #expect(l.handle(.setPassword(nil), client: admin, session: &s, at: later).reply.error == .locked)
        #expect(l.store.parentPassword?.verify("secret") == true)
        // Saisi à l'instant : le changement passe, et le nouveau est exigé pour le suivant.
        _ = l.handle(.unlock(password: "secret"), client: admin, session: &s, at: later)
        #expect(l.handle(.setPassword("autre"), client: admin, session: &s, at: later).reply.error == nil)
        #expect(l.store.parentPassword?.verify("autre") == true)
        // « Verrouiller maintenant » efface aussi la preuve.
        _ = l.handle(.unlock(password: "autre"), client: admin, session: &s, at: later)
        _ = l.handle(.lock, client: admin, session: &s, at: later)
        #expect(l.handle(.setPassword(nil), client: admin, session: &s, at: later).reply.error == .locked)
        // « Mot de passe oublié ? » : root, authentifié par macOS, n'a pas à le connaître.
        var rootSession = ServiceSession()
        let root = ServiceClientInfo(uid: 0, isAdmin: true)
        #expect(l.handle(.setPassword(nil), client: root, session: &rootSession, at: later).reply.error == nil)
        #expect(l.store.parentPassword == nil)
    }

    // MARK: 0.11, « Filtrer ce compte »

    private let parent = ServiceClientInfo(uid: 501, isAdmin: true, account: "camille")
    private let kid = ServiceClientInfo(uid: 502, isAdmin: false, account: "lou")

    @Test func everyAccountIsFilteredByDefault() {
        var l = logic()
        var s = ServiceSession()
        #expect(l.store.unfilteredAccounts.isEmpty)
        #expect(l.store.isFiltered(account: "lou") && l.store.isFiltered(account: "camille"))
        // Fenêtre d'ouverture de session (aucun compte à l'écran) : filtrée.
        #expect(l.store.isFiltered(account: nil))
        let r = l.handle(.status, client: kid, session: &s, at: t0).reply
        #expect(r.accountFiltered == true)
    }

    @Test func aParentCanStopFilteringAnAccount() {
        var l = logic()
        var a = ServiceSession(), c = ServiceSession()
        let off = l.handle(.setAccountFiltered(account: "camille", filtered: false), client: parent, session: &a, at: t0)
        #expect(off.reply.error == nil && off.effects == [.save, .screenAccount])
        #expect(off.reply.unfilteredAccounts == ["camille"] && off.reply.accountFiltered == false)
        #expect(!l.store.isFiltered(account: "camille") && l.store.isFiltered(account: "lou"))
        // L'enfant voit son propre état, pas la liste.
        let seen = l.handle(.status, client: kid, session: &c, at: t0).reply
        #expect(seen.accountFiltered == true && seen.unfilteredAccounts == nil)
        // Redemander la même chose ne réécrit rien.
        #expect(l.handle(.setAccountFiltered(account: "camille", filtered: false), client: parent, session: &a, at: t0).effects.isEmpty)
        let on = l.handle(.setAccountFiltered(account: "camille", filtered: true), client: parent, session: &a, at: t0)
        #expect(on.effects == [.save, .screenAccount] && on.reply.unfilteredAccounts == [])
    }

    @Test func onlyAnAdminWithThePasswordChoosesWhoIsFiltered() {
        var l = logic(password: "secret")
        var a = ServiceSession(), c = ServiceSession()
        // Un compte standard ne peut pas se sortir du filtrage, même avec le mot de passe parent.
        #expect(l.handle(.setAccountFiltered(account: "lou", filtered: false), client: kid, session: &c, at: t0).reply.error == .adminOnly)
        _ = l.handle(.unlock(password: "secret"), client: kid, session: &c, at: t0)
        #expect(l.handle(.setAccountFiltered(account: "lou", filtered: false), client: kid, session: &c, at: t0).reply.error == .adminOnly)
        // Un administrateur : le mot de passe parent d'abord.
        #expect(l.handle(.setAccountFiltered(account: "lou", filtered: false), client: parent, session: &a, at: t0).reply.error == .locked)
        _ = l.handle(.unlock(password: "secret"), client: parent, session: &a, at: t0)
        #expect(l.handle(.setAccountFiltered(account: "lou", filtered: false), client: parent, session: &a, at: t0).reply.error == nil)
        #expect(l.store.isFiltered(account: "lou") == false)
        // Un nom qui n'est pas un nom court de compte est refusé.
        for bad in ["", "a b", "../x", "lou\nroot"] {
            #expect(l.handle(.setAccountFiltered(account: bad, filtered: false), client: parent, session: &a, at: t0).reply.error == .invalid)
        }
    }

    @Test func unfilteredAccountsSurviveSavingAndOldFilesStillLoad() throws {
        var store = ProfileStore.fresh(catalog: .default, name: "Ce Mac")
        let first = store.setFiltered(false, account: "sacha")
        let second = store.setFiltered(false, account: "camille")
        let again = store.setFiltered(false, account: "camille")
        #expect(first && second && !again)
        #expect(store.unfilteredAccounts == ["camille", "sacha"])
        let data = try JSONEncoder().encode(store)
        #expect(try JSONDecoder().decode(ProfileStore.self, from: data).unfilteredAccounts == ["camille", "sacha"])
        // Fichier de la 0.10 : pas de liste, tout le monde filtré.
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["unfilteredAccounts"] = nil
        let old = try JSONDecoder().decode(ProfileStore.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.unfilteredAccounts.isEmpty && old.isFiltered(account: "camille"))
    }

    @Test func theMenuSaysWhenTheAccountOnScreenIsNotFiltered() {
        var status = YamoxyService.Status(version: "0.11.0", pid: 1, startedAt: t0, updatedAt: t0, port: 8198,
                                          privoxyListening: true, privoxyRestarts: 0, profileName: "Ce Mac", filteringEnabled: true,
                                          listsAppliedAt: t0, takesOverSystemProxy: true, systemProxyOK: true, lastError: nil)
        #expect(ServiceProtection.evaluate(status: status, at: t0) == .protected)
        status.screenAccountUnfiltered = true
        #expect(ServiceProtection.evaluate(status: status, at: t0) == .accountUnfiltered)
        #expect(!ServiceProtection.accountUnfiltered.isProtected)
        // Une panne ou une pause passent avant : elles concernent tous les comptes.
        status.systemProxyOK = false
        #expect(ServiceProtection.evaluate(status: status, at: t0) == .problem(.proxyNotSet))
        status.systemProxyOK = true; status.filteringEnabled = false
        #expect(ServiceProtection.evaluate(status: status, at: t0) == .off)
        // Compte non filtré resté en arrière-plan : son app ne dit pas « Protection active ».
        status.filteringEnabled = true; status.screenAccountUnfiltered = nil
        var l = logic()
        var a = ServiceSession()
        _ = l.handle(.setAccountFiltered(account: "camille", filtered: false), client: parent, session: &a, at: t0)
        var mine = l.handle(.status, client: parent, session: &a, at: t0).reply
        mine.status = status
        #expect(ServiceProtection.evaluate(mine, reachable: true, at: t0) == .accountUnfiltered)
        var theirs = l.handle(.status, client: kid, session: &a, at: t0).reply
        theirs.status = status
        #expect(ServiceProtection.evaluate(theirs, reachable: true, at: t0) == .protected)
    }

    @Test func aRelayedConfigGoesBackToFilteringWithItsLists() {
        let base = "listen-address 127.0.0.1:8198\n"
        let filtering = PrivoxyConfigEditor.apply(actionFiles: ["a.action", "b.action"], to: base, options: .init())
        var relay = PrivoxyConfigEditor.Options()
        relay.relay = true
        let relayed = PrivoxyConfigEditor.apply(actionFiles: PrivoxyConfigEditor.managedActionFiles(in: filtering), to: filtering, options: relay)
        #expect(relayed != filtering && !PrivoxyConfigEditor.isPaused(relayed))
        let back = PrivoxyConfigEditor.apply(actionFiles: PrivoxyConfigEditor.managedActionFiles(in: relayed), to: relayed, options: .init())
        #expect(back == filtering)
    }

    @Test func adminsCanBeExemptedFromTheParentPassword() {
        var l = logic(password: "secret")
        var a = ServiceSession(), c = ServiceSession()
        // Par défaut : un administrateur est verrouillé comme tout le monde.
        #expect(!l.handle(.status, client: admin, session: &a, at: t0).reply.canModify)
        #expect(l.handle(.status, client: admin, session: &a, at: t0).reply.adminsUnlocked == false)
        // Cocher la case : réservé à un administrateur qui vient de saisir le mot de passe.
        #expect(l.handle(.setAdminsUnlocked(true), client: admin, session: &a, at: t0).reply.error == .locked)
        _ = l.handle(.unlock(password: "secret"), client: child, session: &c, at: t0)
        #expect(l.handle(.setAdminsUnlocked(true), client: child, session: &c, at: t0).reply.error == .adminOnly)
        _ = l.handle(.unlock(password: "secret"), client: admin, session: &a, at: t0)
        let stale = t0.addingTimeInterval(ParentLock.proofDuration + 1)
        #expect(l.handle(.setAdminsUnlocked(true), client: admin, session: &a, at: stale).reply.error == .locked)
        let on = l.handle(.setAdminsUnlocked(true), client: admin, session: &a, at: t0)
        #expect(on.reply.error == nil && on.effects == [.save] && on.reply.adminsUnlocked == true)

        // Une nouvelle connexion d'administrateur modifie sans mot de passe ; un compte standard, non.
        var later = ServiceSession(), kid = ServiceSession()
        let day = t0.addingTimeInterval(86_400)
        #expect(l.handle(.status, client: admin, session: &later, at: day).reply.canModify)
        var cat = Catalog.default
        cat.blockedDomains = ["exemple.test"]
        #expect(l.handle(.setCatalog(cat), client: admin, session: &later, at: day).reply.error == nil)
        #expect(!l.handle(.status, client: child, session: &kid, at: day).reply.canModify)
        #expect(l.handle(.setCatalog(.default), client: child, session: &kid, at: day).reply.error == .locked)
        // Le mot de passe lui-même reste protégé : le changer ou le supprimer le redemande, même pour l'administrateur.
        #expect(l.handle(.setPassword(nil), client: admin, session: &later, at: day).reply.error == .locked)
        #expect(l.handle(.setPassword("autre"), client: admin, session: &later, at: day).reply.error == .locked)
        // Décocher : sans saisie. L'administrateur est de nouveau verrouillé.
        #expect(l.handle(.setAdminsUnlocked(false), client: admin, session: &later, at: day).reply.error == nil)
        #expect(!l.handle(.status, client: admin, session: &later, at: day).reply.canModify)
    }

    @Test func removingThePasswordResetsTheAdminExemption() {
        var l = logic(password: "secret")
        var a = ServiceSession()
        _ = l.handle(.unlock(password: "secret"), client: admin, session: &a, at: t0)
        _ = l.handle(.setAdminsUnlocked(true), client: admin, session: &a, at: t0)
        _ = l.handle(.setPassword(nil), client: admin, session: &a, at: t0)
        #expect(l.store.parentPassword == nil && l.store.adminsUnlocked == false)
        // Sans mot de passe, il n'y a rien à dispenser.
        #expect(l.handle(.setAdminsUnlocked(true), client: admin, session: &a, at: t0).reply.error == .invalid)
        // Un nouveau mot de passe repart verrouillé pour tous, et les anciens fichiers de réglages se lisent toujours.
        _ = l.handle(.setPassword("neuf"), client: admin, session: &a, at: t0)
        var fresh = ServiceSession()
        #expect(!l.handle(.status, client: admin, session: &fresh, at: t0).reply.canModify)
        let data = try! JSONEncoder().encode(l.store)
        var json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        json.removeValue(forKey: "adminsUnlocked")
        let old = try! JSONDecoder().decode(ProfileStore.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.adminsUnlocked == false)
    }

    @Test func aFreshProofComesOnlyFromTypingThePassword() {
        let hash = PasswordHash.make("secret", iterations: 1_000)
        var lock = ParentLock()
        lock.unlockByParent(at: t0)
        #expect(!lock.isLocked(password: hash, at: t0) && !lock.hasFreshProof(at: t0))
        let wrong = lock.unlock(password: hash, attempt: "faux", at: t0)
        #expect(!wrong && !lock.hasFreshProof(at: t0))
        let right = lock.unlock(password: hash, attempt: "secret", at: t0)
        #expect(right)
        #expect(lock.hasFreshProof(at: t0.addingTimeInterval(ParentLock.proofDuration)))
        #expect(!lock.hasFreshProof(at: t0.addingTimeInterval(ParentLock.proofDuration + 1)))
    }

    /// Déverrouiller puis supprimer le mot de passe : une seule saisie, tant qu'elle est récente.
    @Test func aPasswordJustTypedIsNotAskedAgain() {
        #expect(!ParentLock.isFresh(nil, at: t0))
        #expect(ParentLock.isFresh(t0, at: t0.addingTimeInterval(30)))
        #expect(ParentLock.isFresh(t0, at: t0.addingTimeInterval(ParentLock.proofDuration)))
        #expect(!ParentLock.isFresh(t0, at: t0.addingTimeInterval(ParentLock.proofDuration + 1)))
        // L'app prend de l'avance sur le service, pour ne jamais lui envoyer une demande qu'il refuserait.
        #expect(ParentLock.isFresh(t0, at: t0.addingTimeInterval(ParentLock.proofDuration - 10), margin: 10))
        #expect(!ParentLock.isFresh(t0, at: t0.addingTimeInterval(ParentLock.proofDuration - 9), margin: 10))
        #expect(!ParentLock.isFresh(t0.addingTimeInterval(5), at: t0))
    }

    @Test func takingOverTheProxyIsForAdminsOnly() {
        var l = logic(password: "secret")
        var s = ServiceSession()
        _ = l.handle(.unlock(password: "secret"), client: child, session: &s, at: t0)
        #expect(l.handle(.setTakeover(true), client: child, session: &s, at: t0).reply.error == .adminOnly)
        var locked = ServiceSession()
        #expect(l.handle(.setTakeover(true), client: admin, session: &locked, at: t0).reply.error == .locked)
        #expect(l.handle(.setTakeover(true), client: admin, session: &s, at: t0).effects == [.save, .proxy])
        #expect(l.store.takesOverSystemProxy)
        // Déjà pris en charge : « Configurer » remet le proxy tout de suite, sans rien enregistrer.
        #expect(l.handle(.setTakeover(true), client: admin, session: &s, at: t0).effects == [.proxy])
        #expect(l.handle(.setTakeover(false), client: admin, session: &s, at: t0).effects == [.save, .proxy])
        #expect(l.handle(.setTakeover(false), client: admin, session: &s, at: t0).effects.isEmpty)
    }

    @Test func parentOnlyActionsNeedThePasswordOrAnAdmin() {
        let guarded: [(ServiceRequest, ServiceLogic.Effect)] = [
            (.restartPrivoxy, .restartPrivoxy), (.setFirefoxLock(true), .firefox(true)), (.setFirefoxLock(false), .firefox(false)),
            (.clearBlockLog, .clearLog), (.blockLog(limit: 20), .attachLog(limit: 20)), (.monitor, .attachMonitor)]
        // Sans mot de passe : réservé à un administrateur.
        var open = logic()
        for (request, effect) in guarded {
            var s = ServiceSession()
            let denied = open.handle(request, client: child, session: &s, at: t0)
            #expect(denied.reply.error == .adminOnly)
            #expect(denied.effects.isEmpty)
            #expect(open.handle(request, client: admin, session: &s, at: t0).effects == [effect])
        }
        // Avec mot de passe : verrouillé pour tous, puis ouvert à la connexion qui l'a saisi.
        var l = logic(password: "secret")
        for (request, effect) in guarded {
            var s = ServiceSession()
            #expect(l.handle(request, client: child, session: &s, at: t0).reply.error == .locked)
            // Les compteurs ne sont pas un historique : un administrateur les lit même verrouillé.
            let lockedAdmin = l.handle(request, client: admin, session: &s, at: t0)
            if request == .monitor { #expect(lockedAdmin.effects == [.attachMonitor]) } else { #expect(lockedAdmin.reply.error == .locked) }
            _ = l.handle(.unlock(password: "secret"), client: child, session: &s, at: t0)
            #expect(l.handle(request, client: child, session: &s, at: t0).effects == [effect])
        }
    }

    @Test func aLockedAdminReadsTheSettingsButCannotChangeThem() {
        var l = logic(password: "secret")
        var s = ServiceSession()
        let seen = l.handle(.status, client: admin, session: &s, at: t0).reply
        #expect(!seen.canModify)
        #expect(seen.catalog == Catalog.default)
        #expect(l.handle(.status, client: child, session: &s, at: t0).reply.catalog == nil)
        let denied = l.handle(.setCatalog(changed()), client: admin, session: &s, at: t0)
        #expect(denied.reply.error == .locked)
        #expect(denied.effects.isEmpty)
        #expect(l.store.profiles[0].catalog.blockedDomains.isEmpty)
    }

    @Test func rootAlwaysPassesForTheForgottenPassword() {
        let root = ServiceClientInfo(uid: 0, isAdmin: true)
        var l = logic(password: "secret")
        var s = ServiceSession()
        #expect(l.handle(.status, client: root, session: &s, at: t0).reply.canModify)
        let removed = l.handle(.setPassword(nil), client: root, session: &s, at: t0)
        #expect(removed.reply.error == nil)
        #expect(removed.effects == [.save, .reapply])
        #expect(l.store.parentPassword == nil)
    }

    @Test func legacySettingsAreImportedOnceBeforeTheTakeover() {
        var legacy = changed()
        legacy.parentPassword = PasswordHash.make("ancien", iterations: 1000)
        // Compte standard : jamais. Administrateur sans mot de passe dans le service : oui.
        var l = logic()
        var s = ServiceSession()
        #expect(l.handle(.importLegacy(legacy), client: child, session: &s, at: t0).reply.error == .adminOnly)
        let done = l.handle(.importLegacy(legacy), client: admin, session: &s, at: t0)
        #expect(done.reply.error == nil)
        #expect(done.effects == [.save, .reapply])
        #expect(l.store.profiles[0].catalog.blockedDomains == ["tiktok.com"])
        #expect(l.store.profiles[0].catalog.parentPassword == nil)   // le mot de passe vit dans le service, pas dans le profil
        // Le mot de passe du compte est repris, et celui qui a lancé la reprise reste déverrouillé.
        #expect(l.store.parentPassword?.verify("ancien") == true)
        #expect(done.reply.hasPassword && done.reply.canModify)
        var other = ServiceSession()
        #expect(!l.handle(.status, client: admin, session: &other, at: t0).reply.canModify)

        // Un mot de passe existe déjà dans le service : il faut le saisir, et il n'est pas remplacé.
        var guarded = logic(password: "secret")
        var g = ServiceSession()
        #expect(guarded.handle(.importLegacy(legacy), client: admin, session: &g, at: t0).reply.error == .locked)
        _ = guarded.handle(.unlock(password: "secret"), client: admin, session: &g, at: t0)
        #expect(guarded.handle(.importLegacy(legacy), client: admin, session: &g, at: t0).reply.error == nil)
        #expect(guarded.store.parentPassword?.verify("secret") == true)

        // Une fois que le service gère le proxy du Mac, ses réglages font foi.
        var taken = logic()
        var t = ServiceSession()
        _ = taken.handle(.setTakeover(true), client: admin, session: &t, at: t0)
        let refused = taken.handle(.importLegacy(legacy), client: admin, session: &t, at: t0)
        #expect(refused.reply.error == .invalid)
        #expect(refused.effects.isEmpty)
        #expect(taken.store.profiles[0].catalog.blockedDomains.isEmpty)
    }

    @Test func uninstallIsForAnUnlockedAdmin() {
        var l = logic(password: "secret")
        var s = ServiceSession()
        #expect(l.handle(.uninstall, client: admin, session: &s, at: t0).reply.error == .locked)
        _ = l.handle(.unlock(password: "secret"), client: child, session: &s, at: t0)
        #expect(l.handle(.uninstall, client: child, session: &s, at: t0).reply.error == .adminOnly)
        #expect(l.handle(.uninstall, client: admin, session: &s, at: t0).effects == [.uninstall])
        var open = logic()
        var o = ServiceSession()
        #expect(open.handle(.uninstall, client: child, session: &o, at: t0).reply.error == .adminOnly)
        #expect(open.handle(.uninstall, client: admin, session: &o, at: t0).effects == [.uninstall])
    }

    @Test func blockLogSizeIsBounded() {
        var l = logic()
        var s = ServiceSession()
        #expect(l.handle(.blockLog(limit: 1_000_000), client: admin, session: &s, at: t0).effects == [.attachLog(limit: ServiceLogic.maxLogEntries)])
        #expect(l.handle(.blockLog(limit: -5), client: admin, session: &s, at: t0).effects == [.attachLog(limit: 1)])
    }

    @Test func anyoneMayRefreshTheListsButNotInARow() {
        var l = logic(password: "secret")
        var s = ServiceSession()
        #expect(l.handle(.refreshLists, client: child, session: &s, at: t0).effects == [.refreshLists])
        // Une autre connexion, 10 s plus tard : trop tôt.
        var other = ServiceSession()
        let again = l.handle(.refreshLists, client: admin, session: &other, at: t0.addingTimeInterval(10))
        #expect(again.reply.error == .tooSoon)
        #expect(again.reply.retryAfter == t0.addingTimeInterval(ServiceLogic.refreshInterval))
        #expect(again.effects.isEmpty)
        #expect(l.handle(.refreshLists, client: child, session: &s, at: t0.addingTimeInterval(61)).effects == [.refreshLists])
    }

    @Test func firefoxRuleIsWrittenAndRemovedWithoutTouchingOtherRules() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-ff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let domain = dir.appendingPathComponent("org.example.firefoxtest").path
        // Une règle du parent, déjà là.
        try PropertyListSerialization.data(fromPropertyList: ["EnterprisePoliciesEnabled": true, "DisableTelemetry": true], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: domain + ".plist"))
        #expect(FirefoxPolicy.setDirect(true, domain: domain) == nil)
        var prefs = FirefoxPolicy.readFile(domain)
        #expect(FirefoxPolicy.isInstalled(prefs))
        #expect(prefs["DisableTelemetry"] as? Bool == true)
        #expect(FirefoxPolicy.setDirect(false, domain: domain) == nil)
        prefs = FirefoxPolicy.readFile(domain)
        #expect(!FirefoxPolicy.isInstalled(prefs))
        #expect(prefs["DisableTelemetry"] as? Bool == true)
        #expect(FirefoxPolicy.setDirect(false, domain: domain) == nil)   // déjà retirée : rien à faire
    }

    @Test func requestsAndRepliesSurviveTheWire() throws {
        let requests: [ServiceRequest] = [.status, .unlock(password: "é🙂"), .lock, .setCatalog(changed()), .setPassword(nil), .setTakeover(true),
                                          .refreshLists, .restartPrivoxy, .setFirefoxLock(true), .blockLog(limit: 50), .clearBlockLog, .monitor]
        for r in requests {
            let data = try ServiceReply.encoder.encode(r)
            #expect(try ServiceReply.decoder.decode(ServiceRequest.self, from: data) == r)
        }
        var l = logic()
        var s = ServiceSession()
        var reply = l.handle(.status, client: admin, session: &s, at: t0).reply
        reply.blocks = [BlockLog.Entry(date: t0, target: "https://exemple.org/page", host: "exemple.org")]
        reply.monitor = ServiceMonitor(counters: Monitor.Counters(requests: 120, blocked: 7, since: t0), lists: KidSafeStatus())
        let data = try ServiceReply.encoder.encode(reply)
        #expect(try ServiceReply.decoder.decode(ServiceReply.self, from: data) == reply)
    }
}

/// Relance de l'app quand elle a été mise à jour depuis un autre compte.
@Suite struct AppVersionWatchTests {
    @Test func sameVersionNeverRelaunches() {
        var w = AppVersionWatch(running: "0.10.0|0.10.0")
        for _ in 0..<3 { let r = w.observe(disk: "0.10.0|0.10.0"); #expect(!r) }
    }

    @Test func newVersionMustBeSeenTwiceInARow() {
        var w = AppVersionWatch(running: "0.9.5|0.9.5")
        do { let r = w.observe(disk: "0.10.0|0.10.0"); #expect(!r) }
        do { let r = w.observe(disk: "0.10.0|0.10.0"); #expect(r) }
    }

    @Test func appMissingOrChangingAgainStartsOver() {
        var w = AppVersionWatch(running: "0.9.5|0.9.5")
        do { let r = w.observe(disk: "0.10.0|0.10.0"); #expect(!r) }
        do { let r = w.observe(disk: nil); #expect(!r) }                 // app en cours de remplacement
        do { let r = w.observe(disk: "0.10.0|0.10.0"); #expect(!r) }
        do { let r = w.observe(disk: "0.10.1|0.10.1"); #expect(!r) }     // encore remplacée entre-temps
        do { let r = w.observe(disk: "0.10.1|0.10.1"); #expect(r) }
        // Revenue à la version qui tourne : plus rien à faire.
        var back = AppVersionWatch(running: "0.9.5|0.9.5")
        do { let r = back.observe(disk: "0.10.0|0.10.0"); #expect(!r) }
        do { let r = back.observe(disk: "0.9.5|0.9.5"); #expect(!r) }
        do { let r = back.observe(disk: "0.10.0|0.10.0"); #expect(!r) }
    }

    @Test func readsTheVersionFromDiskAndChecksTheExecutable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-watch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Yamoxy.app")
        #expect(AppVersionWatch.diskVersion(of: app) == nil)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let plist = app.appendingPathComponent("Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "0.10.0", "CFBundleVersion": "42"],
                                           format: .xml, options: 0).write(to: plist)
        #expect(AppVersionWatch.diskVersion(of: app) == "0.10.0|42")
        #expect(AppVersionWatch.identity(version: "0.10.0", build: "42") == "0.10.0|42")
        // Info.plist présent mais exécutable pas encore copié : pas lançable.
        #expect(!AppVersionWatch.isLaunchable(app, expectedTeam: nil))
        let exe = app.appendingPathComponent("Contents/MacOS/Yamoxy")
        FileManager.default.createFile(atPath: exe.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        #expect(AppVersionWatch.isLaunchable(app, expectedTeam: nil))
        // Une équipe est attendue, l'app n'est pas signée : refusée.
        #expect(!AppVersionWatch.isLaunchable(app, expectedTeam: "SQMFQLF33A"))
        try Data("abîmé".utf8).write(to: plist)
        #expect(AppVersionWatch.diskVersion(of: app) == nil)
    }

    @Test func relaunchCommandWaitsForTheOldProcessAndQuotesThePath() {
        let cmd = AppVersionWatch.relaunchCommand(app: URL(fileURLWithPath: "/Applications/Yam'oxy.app"), pid: 4242,
                                                  env: ["KIDSAFE_LANG": "fr"])
        #expect(cmd.contains("kill -0 4242"))
        #expect(cmd.hasSuffix("/usr/bin/open --env 'KIDSAFE_LANG=fr' '/Applications/Yam'\\''oxy.app'"))
    }
}

/// Rôle de l'app dans un compte et état de la protection rapporté par le service (0.10).
@Suite struct ServiceRoleTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func reply(_ change: (inout YamoxyService.Status) -> Void = { _ in }) -> ServiceReply {
        var s = YamoxyService.Status(version: "0.10.0", pid: 1, startedAt: t0, updatedAt: t0, port: 8128, privoxyListening: true,
                                     privoxyRestarts: 0, profileName: "Ce Mac", filteringEnabled: true, listsAppliedAt: t0,
                                     takesOverSystemProxy: true, systemProxyOK: true, lastError: nil)
        change(&s)
        return ServiceReply(error: nil, hasPassword: true, canModify: false, retryAfter: nil, profileName: "Ce Mac", catalog: nil, status: s)
    }

    /// Constat sur macOS 14 : l'accord donné des heures après le clic sur « Installer » doit être suivi.
    @Test func anApprovalGivenLateIsStillFollowed() {
        typealias S = YamoxyService
        // Rien n'a été demandé dans ce compte : l'app n'attend rien, même si un service répond.
        #expect(S.installWait(requested: false, installed: true, answers: true, pending: true) == .forget)
        // Demande en attente d'accord : l'app surveille, il n'y a pas d'échéance.
        #expect(S.installWait(requested: true, installed: false, answers: false, pending: true) == .wait)
        // Accord donné, le service démarre : pas encore de réponse, l'app attend encore.
        #expect(S.installWait(requested: true, installed: true, answers: false, pending: true) == .wait)
        #expect(S.installWait(requested: true, installed: true, answers: false, pending: false) == .wait)
        // Le service répond : l'app passe la main.
        #expect(S.installWait(requested: true, installed: true, answers: true, pending: true) == .follow)
        // macOS n'a plus la demande et aucun service n'existe : l'app oublie.
        #expect(S.installWait(requested: true, installed: false, answers: false, pending: false) == .forget)
    }

    @Test func roleDependsOnTheServiceAndTheAccount() {
        #expect(YamoxyService.role(serviceInstalled: false, isAdmin: false) == .legacy)
        #expect(YamoxyService.role(serviceInstalled: false, isAdmin: true) == .legacy)
        #expect(YamoxyService.role(serviceInstalled: true, isAdmin: true) == .parent)
        #expect(YamoxyService.role(serviceInstalled: true, isAdmin: false) == .child)
        #expect(YamoxyService.role(serviceInstalled: true, isAdmin: false, override: "legacy") == .legacy)
        #expect(YamoxyService.role(serviceInstalled: false, isAdmin: true, override: "child") == .child)
        #expect(YamoxyService.role(serviceInstalled: true, isAdmin: false, override: "n'importe quoi") == .child)
    }

    @Test func rootIsAnAdminAndNobodyIsNot() {
        #expect(YamoxyService.isAdmin(uid: 0))
        if let nobody = getpwnam("nobody") { #expect(!YamoxyService.isAdmin(uid: nobody.pointee.pw_uid)) }
    }

    @Test func theOldFilterBecomesARelayToTheService() {
        let config = "confdir /x\nactionsfile default.action\nforward .corp.example proxy.corp:3128\nactionsfile user.action\nlisten-address 127.0.0.1:8128\n"
        var options = PrivoxyConfigEditor.Options()
        options.active = false
        options.forwardTo = 8199
        let relay = PrivoxyConfigEditor.apply(actionFiles: [], to: config, options: options)
        // Tout part vers le filtre du service, lui-même ne filtre plus, et l'ancienne règle de transfert est neutralisée.
        #expect(relay.contains("forward / 127.0.0.1:8199"))
        #expect(relay.contains("toggle 0"))
        #expect(!relay.split(separator: "\n").contains("forward .corp.example proxy.corp:3128"))
        #expect(relay.contains("listen-address 127.0.0.1:8128"))
        #expect(PrivoxyConfigEditor.forwardPort(in: relay) == 8199)
        // Retour à la 0.9 : la config d'origine revient telle quelle, et une config normale n'est pas un relais.
        #expect(PrivoxyConfigEditor.remove(from: relay) == config)
        #expect(PrivoxyConfigEditor.forwardPort(in: config) == nil)
        #expect(PrivoxyConfigEditor.forwardPort(in: PrivoxyConfigEditor.apply(actionFiles: ["a.action"], to: config)) == nil)
    }

    @Test func theServiceKeepsARelayButStopsOtherOldFilters() {
        let now = Date()
        let app = "/Applications/Yamoxy.app/Contents/MacOS/Yamoxy"
        func privoxy(_ pid: Int32, _ uid: UInt32, _ user: String) -> SessionCleanup.Proc {
            .init(pid: pid, uid: uid, started: now.addingTimeInterval(-3600),
                  command: "/Users/\(user)/Library/Application Support/Yamoxy/privoxy/bin/privoxy --no-daemon /Users/\(user)/Library/Application Support/Yamoxy/privoxy/config")
        }
        let parent = privoxy(100, 501, "camille"), child = privoxy(200, 502, "lou")
        #expect(SessionCleanup.legacyConfig(of: parent) == "/Users/camille/Library/Application Support/Yamoxy/privoxy/config")
        #expect(SessionCleanup.legacyConfig(of: .init(pid: 1, uid: 0, started: now, command: "/usr/sbin/cupsd -l")) == nil)
        let plan = SessionCleanup.plan([parent, child], appExecutable: app, replacedAt: now.addingTimeInterval(-7200), now: now,
                                       takeover: true, ownConfig: "/Library/Application Support/Yamoxy/privoxy/config", keep: [100])
        #expect(plan.stop.map(\.pid) == [200])
    }

    @Test func aChildIsProtectedWhenAnotherAccountStillFilters() {
        // Service installé sans le proxy du Mac (avant la reprise) : le Yamoxy 0.9 du parent filtre encore tout le Mac.
        let e = SystemStatus.Endpoint(host: "127.0.0.1", port: 8128)
        let noProxy = reply { $0.systemProxyOK = false; $0.takesOverSystemProxy = false }
        let parent = ProxyOwner(owner: .otherAccount("parent"), endpoint: e, filtering: true)
        #expect(ServiceProtection.evaluate(noProxy, reachable: true, legacy: parent, at: t0) == .protectedByAccount("parent"))
        #expect(ServiceProtection.evaluate(noProxy, reachable: true, legacy: parent, at: t0).isProtected)
        #expect(ServiceProtection.evaluate(nil, reachable: false, legacy: parent, at: t0) == .protectedByAccount("parent"))
        // Ce compte-là en pause, un Privoxy inconnu, ou rien : toujours un problème.
        for other in [ProxyOwner(owner: .otherAccount("parent"), endpoint: e, filtering: false),
                      ProxyOwner(owner: .otherAccount("parent"), endpoint: e, filtering: nil),
                      ProxyOwner(owner: .otherPrivoxy, endpoint: e, filtering: true),
                      ProxyOwner(owner: .unknown, endpoint: e, filtering: nil)] {
            #expect(ServiceProtection.evaluate(noProxy, reachable: true, legacy: other, at: t0) == .problem(.proxyNotSet))
        }
        #expect(ServiceProtection.evaluate(noProxy, reachable: true, legacy: nil, at: t0) == .problem(.proxyNotSet))
        // Le service protège, est en pause ou désactivé : c'est lui qui compte, pas l'autre compte.
        #expect(ServiceProtection.evaluate(reply(), reachable: true, legacy: parent, at: t0) == .protected)
        #expect(ServiceProtection.evaluate(reply { $0.filteringEnabled = false }, reachable: true, legacy: parent, at: t0) == .off)
    }

    @Test func protectionStates() {
        #expect(ServiceProtection.evaluate(reply(), reachable: true, at: t0) == .protected)
        #expect(ServiceProtection.evaluate(reply(), reachable: true, at: t0).isProtected)
        #expect(ServiceProtection.evaluate(nil, reachable: true, at: t0) == .problem(.unreachable))
        #expect(ServiceProtection.evaluate(reply(), reachable: false, at: t0) == .problem(.unreachable))
        #expect(ServiceProtection.evaluate(reply { $0.privoxyListening = false }, reachable: true, at: t0) == .problem(.privoxyDown))
        #expect(ServiceProtection.evaluate(reply { $0.systemProxyOK = false }, reachable: true, at: t0) == .problem(.proxyNotSet))
        let until = t0.addingTimeInterval(300)
        #expect(ServiceProtection.evaluate(reply { $0.filteringEnabled = false; $0.pausedUntil = until }, reachable: true, at: t0) == .paused(until: until))
        // Pause dépassée mais pas encore reprise par le service, ou désactivation sans date : « désactivé ».
        #expect(ServiceProtection.evaluate(reply { $0.filteringEnabled = false; $0.pausedUntil = until }, reachable: true, at: until.addingTimeInterval(1)) == .off)
        #expect(ServiceProtection.evaluate(reply { $0.filteringEnabled = false }, reachable: true, at: t0) == .off)
        // Proxy absent : rien n'est filtré, même si le filtrage est « activé » ou en pause.
        #expect(ServiceProtection.evaluate(reply { $0.systemProxyOK = false; $0.filteringEnabled = false }, reachable: true, at: t0) == .problem(.proxyNotSet))
        #expect(!ServiceProtection.evaluate(reply { $0.filteringEnabled = false }, reachable: true, at: t0).isProtected)
    }

    /// Proxy enregistré partout mais pas appliqué par macOS (VPN, configuration réseau temporaire) : un état à part,
    /// puisque « Configurer » n'y peut rien.
    /// En veille (app supprimée), le service le dit : jamais « protection active », quoi que disent les autres champs.
    @Test func aServiceOnStandbyNeverCountsAsProtection() throws {
        let standby = reply { $0.standby = true }
        #expect(ServiceProtection.evaluate(standby, reachable: true, at: t0) == .problem(.standby))
        #expect(!ServiceProtection.evaluate(standby, reachable: true, at: t0).isProtected)
        #expect(ServiceProtection.evaluate(reply { $0.standby = true; $0.privoxyListening = false; $0.systemProxyOK = false },
                                           reachable: true, at: t0) == .problem(.standby))
        // Un service plus ancien ne publie pas ce champ.
        #expect(ServiceProtection.evaluate(reply { $0.standby = nil }, reachable: true, at: t0) == .protected)
    }

    @Test func aProxyThatMacOSDoesNotApplyIsItsOwnProblem() throws {
        let ignored = reply { $0.systemProxyOK = false; $0.proxyNotApplied = true }
        #expect(ServiceProtection.evaluate(ignored, reachable: true, at: t0) == .problem(.proxyNotApplied))
        #expect(!ServiceProtection.evaluate(ignored, reachable: true, at: t0).isProtected)
        // Le proxy appliqué l'emporte sur un drapeau resté levé ; un filtre arrêté passe avant.
        #expect(ServiceProtection.evaluate(reply { $0.proxyNotApplied = true }, reachable: true, at: t0) == .protected)
        #expect(ServiceProtection.evaluate(reply { $0.systemProxyOK = false; $0.proxyNotApplied = true; $0.privoxyListening = false },
                                           reachable: true, at: t0) == .problem(.privoxyDown))
        // Un autre compte qui filtre vaut toujours protection.
        let other = ProxyOwner(owner: .otherAccount("camille"), endpoint: .init(host: "127.0.0.1", port: 8128), filtering: true)
        #expect(ServiceProtection.evaluate(ignored, reachable: true, legacy: other, at: t0) == .protectedByAccount("camille"))
        // État publié par un service plus ancien, sans ce champ : lu sans erreur, comme « proxy absent ».
        var data = try ServiceReply.encoder.encode(reply { $0.systemProxyOK = false }.status!)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "proxyNotApplied")
        data = try JSONSerialization.data(withJSONObject: json)
        let old = try ServiceReply.decoder.decode(YamoxyService.Status.self, from: data)
        #expect(old.proxyNotApplied == nil)
        var r = reply(); r.status = old
        #expect(ServiceProtection.evaluate(r, reachable: true, at: t0) == .problem(.proxyNotSet))
    }

    @Test func allowingASiteFromParentMode() {
        var c = Catalog.default
        c.blockedDomains = ["exemple.org", "autre.ch"]
        #expect(c.allow(userInput: " https://www.Exemple.org/page ") == "www.exemple.org")
        #expect(c.allow(userInput: "exemple.org") == "exemple.org")
        #expect(c.allowlist.filter { $0 == "exemple.org" }.count == 1)
        #expect(c.blockedDomains == ["autre.ch"])
        _ = c.allow(userInput: "exemple.org")
        #expect(c.allowlist.filter { $0 == "exemple.org" }.count == 1)
        let before = c
        #expect(c.allow(userInput: "pas une adresse") == nil)
        #expect(c == before)
    }
}

/// Ménage du service dans les sessions ouvertes : anciennes apps à relancer, Privoxy de la 0.9 à arrêter.
@Suite struct SessionCleanupTests {
    private let app = "/Applications/Yamoxy.app/Contents/MacOS/Yamoxy"
    private let own = "/Library/Application Support/Yamoxy/privoxy/config"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func userPrivoxy(_ user: String) -> String {
        "/Users/\(user)/Library/Application Support/Yamoxy/privoxy/bin/privoxy --no-daemon /Users/\(user)/Library/Application Support/Yamoxy/privoxy/config"
    }

    @Test func parsesPsLines() {
        let ps = """
          13333   502 Sat Dec 19 18:49:22 2026     /Users/Shared/Yamoxy-0.10-test.app/Contents/MacOS/Yamoxy
          13251 4294967294 Sat Dec 19 18:49:05 2026 /Library/Application Support/Yamoxy/privoxy/bin/privoxy --no-daemon --user nobody /Library/Application Support/Yamoxy/privoxy/config
              1     0 Tue Dec  1 08:00:00 2026 /sbin/launchd
        ligne illisible
        """
        let procs = SessionCleanup.parse(ps)
        #expect(procs.count == 3)
        #expect(procs[0].pid == 13333 && procs[0].uid == 502)
        #expect(procs[0].command == "/Users/Shared/Yamoxy-0.10-test.app/Contents/MacOS/Yamoxy")
        #expect(procs[1].uid == 4_294_967_294)
        #expect(procs[1].command.hasSuffix(" /Library/Application Support/Yamoxy/privoxy/config"))
        #expect(Calendar.current.component(.day, from: procs[2].started) == 1)
        #expect(Calendar.current.component(.minute, from: procs[0].started) == 49)
    }

    @Test func standardAccountsKeepTheAppOpen() {
        let dock = "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"
        func p(_ pid: Int32, _ uid: UInt32, _ cmd: String) -> SessionCleanup.Proc { .init(pid: pid, uid: uid, started: t0, command: cmd) }
        // 501 : parent avec l'app ; 502 : enfant sans app ; 503 : enfant avec une copie de l'app ; 504 : parent sans app ;
        // 505 : compte sans session graphique.
        let procs = [p(1, 501, dock), p(2, 501, app), p(3, 502, dock), p(4, 503, dock), p(5, 503, "/Users/Shared/Copie.app/Contents/MacOS/Yamoxy"),
                     p(6, 504, dock), p(7, 505, "/bin/zsh"), p(8, 0, dock)]
        #expect(SessionCleanup.sessionsWithoutApp(procs) == [502, 504])
        func plan(missingBefore: Set<UInt32>) -> [UInt32] {
            SessionCleanup.plan(procs, appExecutable: app, replacedAt: t0.addingTimeInterval(-3600), now: t0, takeover: true, ownConfig: own,
                                missingBefore: missingBefore, isStandard: { $0 != 501 && $0 != 504 }).open
        }
        #expect(plan(missingBefore: []).isEmpty)              // premier relevé : l'app se relance peut-être d'elle-même
        #expect(plan(missingBefore: [502, 504]) == [502])     // second relevé : l'enfant seulement, pas le parent
        #expect(SessionCleanup.openCommand(uid: 502, app: "/Applications/Yamoxy.app")
                == ["/bin/launchctl", "asuser", "502", "/usr/bin/sudo", "-u", "#502", "/usr/bin/open", "-g", "/Applications/Yamoxy.app"])
    }

    @Test func anAppLaunchedRightAfterItsInstallIsNotOutdated() {
        // `ps` tronque à la seconde et macOS retouche les attributs au premier lancement : même seconde, pas de relance.
        let justLaunched = SessionCleanup.Proc(pid: 20, uid: 501, started: t0.addingTimeInterval(-0.8), command: app)
        let old = SessionCleanup.Proc(pid: 21, uid: 502, started: t0.addingTimeInterval(-600), command: app)
        let plan = SessionCleanup.plan([justLaunched, old], appExecutable: app, replacedAt: t0, now: t0.addingTimeInterval(300), takeover: false, ownConfig: own)
        #expect(plan.relaunch == [old])
    }

    @Test func outdatedAppsAreRelaunchedOnceAfterTheGracePeriod() {
        let old = SessionCleanup.Proc(pid: 10, uid: 502, started: t0.addingTimeInterval(-3600), command: app)
        let fresh = SessionCleanup.Proc(pid: 11, uid: 503, started: t0.addingTimeInterval(30), command: app)
        let other = SessionCleanup.Proc(pid: 12, uid: 504, started: t0.addingTimeInterval(-3600), command: "/Users/Shared/Copie.app/Contents/MacOS/Yamoxy")
        let root = SessionCleanup.Proc(pid: 13, uid: 0, started: t0.addingTimeInterval(-3600), command: app)
        let all = [old, fresh, other, root]
        func plan(after s: TimeInterval, handled: Set<Int32> = []) -> SessionCleanup.Plan {
            SessionCleanup.plan(all, appExecutable: app, replacedAt: t0, now: t0.addingTimeInterval(s), takeover: false, ownConfig: own, handled: handled)
        }
        #expect(plan(after: 60).relaunch.isEmpty)            // l'app récente se relance toute seule : on lui laisse le temps
        #expect(plan(after: 121).relaunch == [old])          // ni l'app à jour, ni une autre copie, ni root
        #expect(plan(after: 500, handled: [10]).isEmpty)     // une seule tentative par processus
        #expect(SessionCleanup.relaunchCommand(uid: 502, app: "/Applications/Yamoxy.app")
                == ["/bin/launchctl", "asuser", "502", "/usr/bin/sudo", "-u", "#502", "/usr/bin/open", "-n", "/Applications/Yamoxy.app"])
    }

    @Test func leftoverAccountPrivoxysStopOnlyOnceTheServiceFiltersAndNoOldAppWatchesThem() {
        let service = SessionCleanup.Proc(pid: 1, uid: 4_294_967_294, started: t0,
                                          command: "/Library/Application Support/Yamoxy/privoxy/bin/privoxy --no-daemon --user nobody \(own)")
        let lea = SessionCleanup.Proc(pid: 2, uid: 502, started: t0.addingTimeInterval(-100), command: userPrivoxy("lea"))
        let tom = SessionCleanup.Proc(pid: 3, uid: 503, started: t0.addingTimeInterval(-100), command: userPrivoxy("tom"))
        let tomOldApp = SessionCleanup.Proc(pid: 4, uid: 503, started: t0.addingTimeInterval(-100), command: app)
        let leaNewApp = SessionCleanup.Proc(pid: 5, uid: 502, started: t0.addingTimeInterval(10), command: app)
        let all = [service, lea, tom, tomOldApp, leaNewApp]
        func plan(takeover: Bool, _ procs: [SessionCleanup.Proc]) -> SessionCleanup.Plan {
            SessionCleanup.plan(procs, appExecutable: app, replacedAt: t0, now: t0.addingTimeInterval(20), takeover: takeover, ownConfig: own)
        }
        #expect(plan(takeover: false, all).stop.isEmpty)     // les comptes filtrent encore eux-mêmes
        #expect(plan(takeover: true, all).stop == [lea])     // jamais celui du service ; celui de Tom attend la relance de son app
        #expect(plan(takeover: true, [service, tom]).stop == [tom])   // plus d'app dans ce compte : Privoxy orphelin
    }
}

@Suite struct ReplaceWithoutGapTests {
    /// Le filtre du service reste en marche pendant une mise à jour : ses fichiers sont remplacés sans jamais
    /// manquer, et un dossier est mis à jour fichier par fichier (les fichiers disparus de la source sont retirés).
    @Test func filesAndFoldersAreReplacedInPlace() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("yamoxy-replace-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src"), dst = root.appendingPathComponent("dst")
        try fm.createDirectory(at: src.appendingPathComponent("templates"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dst.appendingPathComponent("templates"), withIntermediateDirectories: true)
        try "nouveau".write(to: src.appendingPathComponent("default.action"), atomically: true, encoding: .utf8)
        try "ancien".write(to: dst.appendingPathComponent("default.action"), atomically: true, encoding: .utf8)
        try "page".write(to: src.appendingPathComponent("templates/blocked"), atomically: true, encoding: .utf8)
        try "vieille page".write(to: dst.appendingPathComponent("templates/blocked"), atomically: true, encoding: .utf8)
        try "à retirer".write(to: dst.appendingPathComponent("templates/obsolete"), atomically: true, encoding: .utf8)

        try BundledPrivoxy.replace(dst.appendingPathComponent("default.action"), with: src.appendingPathComponent("default.action"))
        try BundledPrivoxy.replace(dst.appendingPathComponent("templates"), with: src.appendingPathComponent("templates"))
        try BundledPrivoxy.replace(dst.appendingPathComponent("trust"), with: src.appendingPathComponent("default.action"))

        #expect(try String(contentsOf: dst.appendingPathComponent("default.action"), encoding: .utf8) == "nouveau")
        #expect(try String(contentsOf: dst.appendingPathComponent("templates/blocked"), encoding: .utf8) == "page")
        #expect(try String(contentsOf: dst.appendingPathComponent("trust"), encoding: .utf8) == "nouveau")
        #expect(!fm.fileExists(atPath: dst.appendingPathComponent("templates/obsolete").path))
        #expect(try fm.contentsOfDirectory(atPath: dst.path).allSatisfy { !$0.hasPrefix(".") })
    }
}

@Suite struct BlockAlertTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var alert: BlockAlert { BlockAlert(site: "exemple-adulte.test", reason: "Adultes", key: "exemple-adulte.test", at: t0) }

    /// Le journal de Privoxy mêle tous les comptes : un blocage n'est montré qu'au compte à l'écran, et tout de suite.
    @Test func onlyTheOnScreenAccountSeesAFreshBlock() {
        #expect(BlockAlert.visible(alert, to: 502, consoleUID: 502, now: t0.addingTimeInterval(3)) == alert)
        // Session en arrière-plan : rien, même si le blocage vient d'arriver.
        #expect(BlockAlert.visible(alert, to: 501, consoleUID: 502, now: t0.addingTimeInterval(3)) == nil)
        // Fenêtre d'ouverture de session : aucun compte à l'écran.
        #expect(BlockAlert.visible(alert, to: 502, consoleUID: nil, now: t0.addingTimeInterval(3)) == nil)
        // Trop ancien : une app lancée plus tard n'apprend rien de ce qui a été bloqué avant.
        #expect(BlockAlert.visible(alert, to: 502, consoleUID: 502, now: t0.addingTimeInterval(BlockAlert.freshness + 1)) == nil)
        #expect(BlockAlert.visible(nil, to: 502, consoleUID: 502, now: t0) == nil)
    }

    /// Bloqué pendant que l'enfant (502) était à l'écran ; le parent (501) reprend la main quelques secondes
    /// après : la fenêtre n'est pas pour lui. L'enfant, s'il revient à temps, la voit encore.
    @Test func anAlertIsOnlyForTheAccountThatWasOnScreen() {
        var a = alert; a.uid = 502
        #expect(BlockAlert.visible(a, to: 501, consoleUID: 501, now: t0.addingTimeInterval(5)) == nil)
        #expect(BlockAlert.visible(a, to: 502, consoleUID: 502, now: t0.addingTimeInterval(5)) == a)
        // Fenêtre d'ouverture de session au moment du blocage, ou service plus ancien : compte inconnu.
        #expect(BlockAlert.visible(alert, to: 501, consoleUID: 501, now: t0.addingTimeInterval(5)) == alert)
    }

    /// Le signal envoyé aux apps ne dit rien du blocage, et le vrai service a son nom à lui.
    @Test func theBlockSignalIsNamedAfterTheService() {
        #expect(YamoxyService.blockSignal.hasPrefix(YamoxyService.label + ".block"))
    }

    /// La demande est permise à un compte enfant, verrouillé ou non : elle ne donne ni réglages ni historique.
    @Test func aChildMayAskButLearnsNoSettings() {
        var store = ProfileStore.fresh(catalog: .default, name: "Ce Mac")
        store.parentPassword = PasswordHash.make("secret", iterations: 1000)
        var l = ServiceLogic(store: store)
        var s = ServiceSession()
        let r = l.handle(.recentBlock, client: ServiceClientInfo(uid: 502, isAdmin: false), session: &s, at: t0)
        #expect(r.reply.error == nil)
        #expect(r.effects.isEmpty)
        #expect(r.reply.catalog == nil)
        #expect(r.reply.blocks == nil)
        #expect(r.reply.recentBlock == nil)   // rempli par le service seulement, selon le compte à l'écran
    }

    /// Une réponse d'un service plus ancien, sans ce champ, se lit toujours.
    @Test func repliesWithoutTheFieldStillDecode() throws {
        let reply = ServiceReply(error: nil, hasPassword: false, canModify: false, retryAfter: nil, profileName: "Ce Mac",
                                 catalog: nil, status: nil)
        var json = try #require(try JSONSerialization.jsonObject(with: ServiceReply.encoder.encode(reply)) as? [String: Any])
        json.removeValue(forKey: "recentBlock")
        let back = try ServiceReply.decoder.decode(ServiceReply.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back.recentBlock == nil)
    }
}

@Suite struct ServiceRemovalTests {
    /// Après la désinscription du service, l'outil retire de nouveau le dossier de réglages que l'app a recréé :
    /// seulement ce dossier-là quand il n'est pas celui du compte (essais), jamais ceux d'un autre.
    @Test func settingsFolderOfATestCopyIsTheOnlyOneRemoved() {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("yamoxy-reglages-\(UUID().uuidString)")
        #expect(KidSafeUninstaller.settingsDirs(paths: KidSafePaths(supportDir: dir)) == [dir])
        #expect(KidSafeUninstaller.settingsDirs(paths: .user).first == KidSafePaths.user.supportDir)
    }

    /// L'outil du .dmg arrête le service avant tout (sinon il remettrait le proxy), puis son Privoxy, puis son dossier.
    @Test func rootCommandsStopTheServiceFirstAndOnlyTouchItsOwnFolder() throws {
        let commands = try #require(ServiceRemoval.rootCommands(dir: URL(fileURLWithPath: "/Library/Application Support/Yamoxy")))
        let script = try #require(commands.first?.last)
        let bootout = try #require(script.range(of: "launchctl bootout system/app.kidsafe.KidSafe.service"))
        let rm = try #require(script.range(of: "/bin/rm -rf '/Library/Application Support/Yamoxy'"))
        #expect(bootout.lowerBound < rm.lowerBound)
        #expect(script.contains("pkill -f '/Library/Application Support/Yamoxy/privoxy/bin/privoxy'"))
        #expect(script.hasSuffix("exit 0"))
        // Jamais un autre dossier, ni un chemin trop court ou piégé.
        #expect(ServiceRemoval.rootCommands(dir: URL(fileURLWithPath: "/Library/Application Support")) == nil)
        #expect(ServiceRemoval.rootCommands(dir: URL(fileURLWithPath: "/Yamoxy")) == nil)
        #expect(ServiceRemoval.rootCommands(dir: URL(fileURLWithPath: "/tmp/x'; rm -rf ~ '/Yamoxy")) == nil)
    }

    @Test func theServicePortIsReadFromItsConfig() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("yamoxy-removal-\(UUID().uuidString)/Yamoxy")
        defer { try? fm.removeItem(at: dir.deletingLastPathComponent()) }
        #expect(!ServiceRemoval.present(dir: dir))
        #expect(ServiceRemoval.endpoint(dir: dir) == nil)
        let conf = BundledPrivoxy.installDir(supportDir: dir)
        try fm.createDirectory(at: conf, withIntermediateDirectories: true)
        try "listen-address  127.0.0.1:8129\n".write(to: conf.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        #expect(ServiceRemoval.present(dir: dir))
        #expect(ServiceRemoval.endpoint(dir: dir)?.port == 8129)
    }

    /// Une app 0.9 ne connaît pas la commande de désinscription : la lancer l'ouvrirait.
    @Test func onlyAppsThatContainTheServiceAreAsked() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("yamoxy-apps-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("old/Yamoxy.app"), new = root.appendingPathComponent("new/Yamoxy.app")
        for app in [old, new] { try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true) }
        let exe = new.appendingPathComponent("Contents/MacOS/YamoxyService")
        try "#!/bin/sh\n".write(to: exe, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        #expect(ServiceRemoval.appsWithService(among: [old, new]) == [new])
    }
}

@Suite struct UninstallSessionsTests {
    /// À la désinstallation, les apps des autres sessions sont fermées ; pas celle du compte qui désinstalle,
    /// ni un autre programme, ni une autre copie de Yamoxy.
    @Test func onlyOtherSessionsCopiesOfThisAppAreClosed() {
        let exe = "/Applications/Yamoxy.app/Contents/MacOS/Yamoxy"
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let procs = [
            SessionCleanup.Proc(pid: 10, uid: 501, started: t, command: exe),
            SessionCleanup.Proc(pid: 11, uid: 502, started: t, command: exe),
            SessionCleanup.Proc(pid: 12, uid: 502, started: t, command: "/Applications/Safari.app/Contents/MacOS/Safari"),
            SessionCleanup.Proc(pid: 13, uid: 503, started: t, command: "/Users/x/Desktop/Yamoxy.app/Contents/MacOS/Yamoxy"),
        ]
        #expect(SessionCleanup.appsToQuit(procs, appExecutable: exe, requestedBy: 501).map(\.pid) == [11])
    }
}

@Suite struct UninstallRelayTests {
    /// Le relais laissé par la désinstallation ne filtre rien, garde le port et ne lit aucun fichier de règles.
    @Test func theRelayKeepsThePortAndLoadsNoRules() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("yamoxy-relay-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("privoxy-source")
        try "#!/bin/sh\n".write(to: source, atomically: true, encoding: .utf8)
        let dir = root.appendingPathComponent("relais")
        #expect(UninstallRelay.leftoverPort(dir: dir) == nil)

        let controller = try UninstallRelay.prepare(binary: source, port: 8129, dir: dir)
        #expect(controller.port == 8129)
        #expect(controller.detached)
        #expect(fm.isExecutableFile(atPath: UninstallRelay.binary(in: dir).path))
        let config = try String(contentsOf: UninstallRelay.configFile(in: dir), encoding: .utf8)
        #expect(config.contains("listen-address  127.0.0.1:8129"))
        #expect(config.contains("toggle 0"))
        #expect(!config.contains("actionsfile"))
        #expect(!config.contains("filterfile"))
        #expect(config.contains("enable-remote-toggle 0"))
        #expect(UninstallRelay.leftoverPort(dir: dir) == 8129)
    }
}

@Suite struct ServiceUpdateTests {
    private func status(version: String = "0.10.2", age: TimeInterval = 5, now: Date) -> YamoxyService.Status {
        YamoxyService.Status(version: version, pid: 1, startedAt: now.addingTimeInterval(-600), updatedAt: now.addingTimeInterval(-age),
                             port: 8198, privoxyListening: true, privoxyRestarts: 0, profileName: "Ce Mac", filteringEnabled: true,
                             listsAppliedAt: now, takesOverSystemProxy: true, systemProxyOK: true, lastError: nil)
    }

    @Test func oldServiceStillFilteringIsAnUpdateNotAnAlarm() {
        let now = Date()
        let p = ServiceProtection.evaluate(nil, reachable: false, disk: status(now: now), appVersion: "0.10.3", at: now)
        #expect(p == .updating)
        #expect(p.isProtected)
    }

    @Test func onlyAStaleOrMissingFileIsAnAlarm() {
        let now = Date()
        // Même version que l'app, service en marche : l'app a été réinstallée, il filtre toujours et va se relancer.
        #expect(ServiceProtection.evaluate(nil, reachable: false, disk: status(version: "0.10.3", now: now), appVersion: "0.10.3", at: now) == .updating)
        // Fichier ancien : le service est arrêté, le fichier ne prouve plus rien.
        #expect(ServiceProtection.evaluate(nil, reachable: false, disk: status(age: 120, now: now), appVersion: "0.10.3", at: now) == .problem(.unreachable))
        #expect(ServiceProtection.evaluate(nil, reachable: false, disk: nil, appVersion: "0.10.3", at: now) == .problem(.unreachable))
    }

    @Test func publishedProblemsAreNotHidden() {
        let now = Date()
        var down = status(now: now); down.privoxyListening = false
        #expect(ServiceProtection.evaluate(nil, reachable: false, disk: down, appVersion: "0.10.3", at: now) == .problem(.privoxyDown))
        var noProxy = status(now: now); noProxy.systemProxyOK = false
        #expect(ServiceProtection.evaluate(nil, reachable: false, disk: noProxy, appVersion: "0.10.3", at: now) == .problem(.proxyNotSet))
        var off = status(now: now); off.filteringEnabled = false
        #expect(ServiceProtection.evaluate(nil, reachable: false, disk: off, appVersion: "0.10.3", at: now) == .off)
    }

    /// Réinstaller la même version remplace l'app sans changer son numéro : le service doit quand même se relancer.
    @Test func aSameVersionCopyIsSeenAsAReplacement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-same-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func install() throws -> URL {
            let app = dir.appendingPathComponent("Yamoxy.app")
            try? FileManager.default.removeItem(at: app)
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "0.11.0", "CFBundleVersion": "0.11.0"],
                                               format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
            return app
        }
        let app = try install()
        var w = AppVersionWatch(running: AppVersionWatch.launchIdentity(of: app, version: "0.11.0", build: "0.11.0"))
        let untouched = w.observe(disk: AppVersionWatch.diskIdentity(of: app))
        #expect(!untouched && !w.pending)
        // Un autre fichier occupe la place pendant la copie, pour que le système ne réutilise pas le même numéro.
        let keep = dir.appendingPathComponent("garde"); try Data("x".utf8).write(to: keep)
        _ = try install()
        #expect(AppVersionWatch.diskVersion(of: app) == "0.11.0|0.11.0")   // même version, même build
        let first = w.observe(disk: AppVersionWatch.diskIdentity(of: app))
        let second = w.observe(disk: AppVersionWatch.diskIdentity(of: app))
        #expect(!first && second)
        // App absente (copie en cours) : rien à faire.
        try FileManager.default.removeItem(at: app)
        #expect(AppVersionWatch.diskIdentity(of: app) == nil)
    }

    @Test func versionWatchSaysWhenASecondReadingIsNeeded() {
        var w = AppVersionWatch(running: "0.10.2|1")
        #expect(!w.pending)
        let first = w.observe(disk: "0.10.3|1")
        #expect(!first)
        #expect(w.pending)
        let second = w.observe(disk: "0.10.3|1")
        #expect(second)
        let back = w.observe(disk: "0.10.2|1")
        #expect(!back)
        #expect(!w.pending)
    }
}

@Suite struct AppPresenceWatchTests {
    /// Suite de relevés (vrai = app présente) → réponses de la veille.
    private func run(_ presence: [Bool], needed: Int) -> [Bool] {
        var w = AppPresenceWatch(needed: needed)
        return presence.map { w.observe(present: $0) }
    }

    @Test func aBriefAbsenceDuringAnUpdateIsIgnored() {
        // L'app revient au 4e relevé : le compte repart de zéro, il faut de nouveau quatre absences de suite.
        #expect(run([true, false, false, true, false, false, false, false], needed: 4)
                == [false, false, false, false, false, false, false, true])
    }

    @Test func aRemovedAppIsReportedOnceTheThresholdIsReached() {
        #expect(run([false, false, false], needed: 2) == [false, true, true])
        #expect(AppPresenceWatch(needed: 0).needed == 1)
    }

    /// Après un redémarrage, macOS lance le service depuis la corbeille : l'app n'y compte pas comme installée.
    @Test func anAppInTheTrashIsNotInstalled() throws {
        #expect(AppPresenceWatch.isInTrash(URL(fileURLWithPath: "/Users/camille/.Trash/Yamoxy.app")))
        #expect(AppPresenceWatch.isInTrash(URL(fileURLWithPath: "/Volumes/Disque/.Trashes/501/Yamoxy 2.app")))
        #expect(!AppPresenceWatch.isInTrash(URL(fileURLWithPath: "/Applications/Yamoxy.app")))
        #expect(!AppPresenceWatch.isInTrash(URL(fileURLWithPath: "/Users/camille/Trash/Yamoxy.app")))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for dir in ["Applications", ".Trash"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent("\(dir)/Yamoxy.app/Contents/MacOS"), withIntermediateDirectories: true)
        }
        #expect(AppPresenceWatch.isInstalled(root.appendingPathComponent("Applications/Yamoxy.app")))
        #expect(AppPresenceWatch.isPresent(root.appendingPathComponent(".Trash/Yamoxy.app")))
        #expect(!AppPresenceWatch.isInstalled(root.appendingPathComponent(".Trash/Yamoxy.app")))
        #expect(!AppPresenceWatch.isInstalled(root.appendingPathComponent("Applications/Autre.app")))
    }

    /// Ce que l'app soupçonne en regardant le service : en veille, arrêté, ou resté sur une version plus ancienne.
    @Test func theAppSuspectsAServiceThatIsNotItsOwn() {
        func s(standby: Bool = false, unreachable: Bool = false, service: String? = "0.11.6", app: String = "0.11.6") -> ServiceRepair.Reason? {
            ServiceRepair.suspicion(standby: standby, unreachable: unreachable, serviceVersion: service, appVersion: app)
        }
        #expect(s() == nil)
        #expect(s(standby: true) == .standby)
        #expect(s(unreachable: true, service: nil) == .stopped)
        #expect(s(service: "0.11.5") == .olderCopy)            // lancé depuis l'ancienne app, restée à la corbeille
        #expect(s(service: "0.11.7") == nil)                   // jamais de retour en arrière : c'est l'app qui est ancienne
        #expect(s(service: nil) == nil)                        // pas encore de réponse
        #expect(s(service: "0.11.5", app: "dev") == nil)       // app lancée hors de son paquet (tests)
    }

    /// L'app d'un administrateur refait l'inscription, et seulement quand il le faut.
    @Test func aStrandedServiceIsRegisteredAgainOnlyWhenNeeded() {
        func needed(_ reason: ServiceRepair.Reason, lasting: TimeInterval = 90, awaits: Bool = false, running: Bool = false,
                    admin: Bool = true, tried: Bool = false) -> Bool {
            ServiceRepair.needed(reason, lasting: lasting, awaitsApproval: awaits, serviceRunning: running, isAdmin: admin, alreadyTried: tried)
        }
        #expect(needed(.standby, running: true))               // en veille : son app a disparu, rien ne filtre
        #expect(needed(.stopped))                              // aucun service ne tourne : programme disparu, ou inscription perdue
        #expect(needed(.olderCopy, running: true))
        #expect(!needed(.standby, lasting: 10))                // il se relance peut-être tout seul
        #expect(!needed(.stopped, lasting: 29))
        #expect(needed(.stopped, lasting: 30))
        #expect(!needed(.olderCopy, lasting: 45))              // une mise à jour normale prend quelques secondes
        #expect(!needed(.stopped, awaits: true))               // désactivé par le parent, ou accord déjà demandé
        #expect(!needed(.stopped, running: true))              // mise à jour en cours : l'ancien service tourne
        #expect(!needed(.standby, admin: false))               // compte de l'enfant
        #expect(!needed(.olderCopy, tried: true))              // une seule fois par lancement
    }

    @Test func presenceIsReadOnDisk() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("presence-\(UUID().uuidString)/Yamoxy.app")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        #expect(!AppPresenceWatch.isPresent(app))
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        #expect(AppPresenceWatch.isPresent(app))   // remplacement en cours : un seul repère suffit
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/MacOS"))
        try Data().write(to: app.appendingPathComponent("Contents/Info.plist"))
        #expect(AppPresenceWatch.isPresent(app))
        try FileManager.default.removeItem(at: app)
        #expect(!AppPresenceWatch.isPresent(app))
    }
}

/// 0.11 : listes, domaines et horaires propres à un compte, appliqués quand il est à l'écran.
@Suite struct AccountRulesTests {
    private let parent = ServiceClientInfo(uid: 501, isAdmin: true, account: "camille")
    private let kid = ServiceClientInfo(uid: 502, isAdmin: false, account: "lou")
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func catalog(a: Bool = true, b: Bool = false) -> Catalog {
        Catalog(categories: [.init(id: "a", name: "A", enabled: a, sources: []), .init(id: "b", name: "B", enabled: b, sources: [])])
    }

    private func logic(password: String? = nil) -> ServiceLogic {
        var store = ProfileStore.fresh(catalog: catalog(), name: "Ce Mac")
        store.parentPassword = password.map { PasswordHash.make($0, iterations: 1000) }
        var l = ServiceLogic(store: store)
        l.hashIterations = 1000
        return l
    }

    @Test func anAccountWithoutItsOwnRulesFollowsTheMac() {
        var store = ProfileStore.fresh(catalog: catalog(), name: "Ce Mac")
        #expect(!store.hasOwnRules(account: "lou") && store.accountsWithOwnRules.isEmpty)
        #expect(store.catalog(forAccount: "lou") == store.macCatalog && store.catalog(forAccount: nil) == store.macCatalog)
        #expect(store.allCatalogs == [store.macCatalog])
        // Sans réglages propres, une modification faite pour lui va dans les réglages du Mac.
        var c = store.macCatalog
        c.blockedDomains = ["jeu.test"]
        let saved = store.setCatalog(c, forAccount: "lou")
        #expect(saved && store.macCatalog.blockedDomains == ["jeu.test"] && store.profiles.count == 1)
    }

    @Test func ownRulesCoverListsDomainsAndSocialNetworksOnly() {
        var store = ProfileStore.fresh(catalog: catalog(), name: "Ce Mac")
        let given = store.setOwnRules(true, account: "lou")
        let again = store.setOwnRules(true, account: "lou")
        #expect(given && !again && store.accountsWithOwnRules == ["lou"] && store.isValid)
        // Au départ : une copie des réglages du Mac.
        #expect(store.catalog(forAccount: "lou") == store.macCatalog)

        var own = store.catalog(forAccount: "lou")
        own.categories[1].enabled = true
        own.blockedDomains = ["jeu.test"]
        own.allowlist = ["ecole.test"]
        own.strictMode = true
        own.filteringEnabled = false          // pause : vaut pour tout le Mac
        own.refreshHours = 6                  // option du Mac
        let saved = store.setCatalog(own, forAccount: "lou")
        #expect(saved)
        // Les règles sont pour Lou seulement…
        let mac = store.macCatalog, lou = store.catalog(forAccount: "lou")
        #expect(mac.categories.map(\.enabled) == [true, false] && mac.blockedDomains.isEmpty && mac.allowlist.isEmpty && !mac.strictMode)
        #expect(lou.categories.map(\.enabled) == [true, true] && lou.blockedDomains == ["jeu.test"] && lou.allowlist == ["ecole.test"] && lou.strictMode)
        // … le reste est pour tout le Mac.
        #expect(!mac.filteringEnabled && mac.refreshHours == 6 && !lou.filteringEnabled && lou.refreshHours == 6)
        #expect(store.catalog(forAccount: "sacha") == mac)
        #expect(store.allCatalogs == [mac, lou])

        // Une option changée ensuite pour le Mac vaut aussi pour Lou, sans toucher à ses règles.
        var m = mac
        m.filteringEnabled = true
        m.blockedDomains = ["pub.test"]
        _ = store.setCatalog(m, forAccount: nil)
        #expect(store.catalog(forAccount: "lou").filteringEnabled && store.catalog(forAccount: "lou").blockedDomains == ["jeu.test"])

        // Une liste ajoutée plus tard aux réglages du Mac, que Lou ne connaît pas, s'applique aussi à lui.
        var more = store.macCatalog
        more.categories.append(.init(id: "c", name: "C", enabled: true, sources: []))
        _ = store.setCatalog(more, forAccount: nil)
        #expect(store.catalog(forAccount: "lou").categories.map(\.id) == ["a", "b", "c"])
        #expect(store.catalog(forAccount: "lou").categories.map(\.enabled) == [true, true, true])
    }

    @Test func ownRulesSurviveSavingAndCanBeRemoved() throws {
        var store = ProfileStore.fresh(catalog: catalog(), name: "Ce Mac")
        _ = store.setOwnRules(true, account: "lou")
        var own = store.catalog(forAccount: "lou")
        own.blockedDomains = ["jeu.test"]
        _ = store.setCatalog(own, forAccount: "lou")
        let back = try JSONDecoder().decode(ProfileStore.self, from: JSONEncoder().encode(store))
        #expect(back == store && back.catalog(forAccount: "lou").blockedDomains == ["jeu.test"])

        let removed = store.setOwnRules(false, account: "lou")
        let twice = store.setOwnRules(false, account: "lou")
        #expect(removed && !twice && store.profiles.count == 1 && store.assignments.isEmpty)
        #expect(store.catalog(forAccount: "lou") == store.macCatalog)
    }

    @Test func onlyAParentGivesAnAccountItsOwnSettings() {
        var l = logic(password: "secret")
        var a = ServiceSession(), c = ServiceSession()
        var own = l.store.macCatalog
        own.blockedDomains = ["jeu.test"]
        // Un compte standard, même avec le mot de passe parent : non.
        _ = l.handle(.unlock(password: "secret"), client: kid, session: &c, at: t0)
        #expect(l.handle(.setAccountCatalog(account: "lou", catalog: own), client: kid, session: &c, at: t0).reply.error == .adminOnly)
        // Un administrateur : le mot de passe parent d'abord.
        #expect(l.handle(.setAccountCatalog(account: "lou", catalog: own), client: parent, session: &a, at: t0).reply.error == .locked)
        _ = l.handle(.unlock(password: "secret"), client: parent, session: &a, at: t0)
        #expect(l.handle(.setAccountCatalog(account: "a b", catalog: own), client: parent, session: &a, at: t0).reply.error == .invalid)
        let done = l.handle(.setAccountCatalog(account: "lou", catalog: own), client: parent, session: &a, at: t0)
        #expect(done.reply.error == nil && done.effects == [.save, .reapply])
        // Le parent voit les réglages du Mac, et ceux de Lou à part.
        #expect(done.reply.catalog?.blockedDomains == [] && done.reply.accountCatalogs?["lou"]?.blockedDomains == ["jeu.test"])
        // Retirer : Lou suit de nouveau le Mac ; le redemander ne fait rien.
        let off = l.handle(.setAccountCatalog(account: "lou", catalog: nil), client: parent, session: &a, at: t0)
        #expect(off.effects == [.save, .reapply] && off.reply.accountCatalogs?.isEmpty == true)
        #expect(l.handle(.setAccountCatalog(account: "lou", catalog: nil), client: parent, session: &a, at: t0).effects.isEmpty)
    }

    @Test func parentModeInAChildAccountChangesThatAccountsRules() {
        var l = logic(password: "secret")
        var a = ServiceSession(), c = ServiceSession()
        _ = l.handle(.unlock(password: "secret"), client: parent, session: &a, at: t0)
        var own = l.store.macCatalog
        own.blockedDomains = ["jeu.test"]
        _ = l.handle(.setAccountCatalog(account: "lou", catalog: own), client: parent, session: &a, at: t0)

        // Verrouillé, l'enfant ne lit rien ; en Mode parent, il voit les réglages qui s'appliquent à lui.
        #expect(l.handle(.status, client: kid, session: &c, at: t0).reply.catalog == nil)
        let seen = l.handle(.unlock(password: "secret"), client: kid, session: &c, at: t0).reply
        #expect(seen.catalog?.blockedDomains == ["jeu.test"] && seen.accountCatalogs == nil)
        // « Autoriser ce site » depuis son compte : pour lui, pas pour tout le Mac. La pause, elle, vaut pour le Mac.
        var edited = seen.catalog!
        edited.allowlist = ["ecole.test"]
        edited.filteringEnabled = false
        #expect(l.handle(.setCatalog(edited), client: kid, session: &c, at: t0).reply.error == nil)
        #expect(l.store.macCatalog.allowlist.isEmpty && !l.store.macCatalog.filteringEnabled)
        #expect(l.store.catalog(forAccount: "lou").allowlist == ["ecole.test"])

        // Un enfant sans réglages propres modifie ceux du Mac, comme avant.
        let sacha = ServiceClientInfo(uid: 503, isAdmin: false, account: "sacha")
        var s = ServiceSession()
        var mac = l.handle(.unlock(password: "secret"), client: sacha, session: &s, at: t0).reply.catalog!
        mac.allowlist = ["musee.test"]
        _ = l.handle(.setCatalog(mac), client: sacha, session: &s, at: t0)
        #expect(l.store.macCatalog.allowlist == ["musee.test"] && l.store.catalog(forAccount: "lou").allowlist == ["ecole.test"])
    }

    @Test func listsOfEveryAccountAreDownloadedButOnlyTheActiveOnesLoaded() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-comptes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("list.txt")
        try "||bad.com^\n".write(to: src, atomically: true, encoding: .utf8)
        func cat(_ id: String, _ on: Bool) -> Catalog.Category { .init(id: id, name: id, enabled: on, sources: [.init(url: src.absoluteString)]) }
        let mac = Catalog(categories: [cat("a", true), cat("b", false), cat("c", false)])
        var lou = mac
        lou.categories[1].enabled = true
        var strict = mac
        strict.strictMode = true
        let updater = BlocklistUpdater(fetcher: SourceFetcher(cacheDir: dir.appendingPathComponent("cache")))

        let r = await updater.prepare(mac, others: [mac, lou, strict], existingConfDir: nil)
        #expect(r.plan.files.map(\.name) == ["yamoxy-strict.action", "yamoxy-cat-a.action", "yamoxy-cat-b.action",
                                             "yamoxy-block.action", "yamoxy-services.action", "yamoxy-allow.action"])
        #expect(r.plan.active == ["yamoxy-cat-a.action", "yamoxy-block.action", "yamoxy-services.action", "yamoxy-allow.action"])
        // Le compte en mode strict à l'écran : seule sa règle est chargée, les listes restent sur le disque.
        let s = await updater.prepare(strict, others: [mac, lou], existingConfDir: nil)
        #expect(s.plan.active == ["yamoxy-strict.action", "yamoxy-block.action", "yamoxy-services.action", "yamoxy-allow.action"])
        #expect(s.plan.files.map(\.name).contains("yamoxy-cat-b.action"))
        // Un seul jeu de réglages : comme avant.
        let alone = await updater.prepare(mac, existingConfDir: nil)
        #expect(alone.plan.active == alone.plan.files.map(\.name))
    }

    @Test func switchingAccountsLoadsTheirListsWithoutDownloading() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-bascule-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try ConfigEditorTests.config.write(to: dir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let inst = PrivoxyInstaller(confDir: dir)
        func read(_ name: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        func loaded() -> [String] { PrivoxyConfigEditor.managedActionFiles(in: read("config")) }

        let mac = catalog()
        var lou = catalog(a: true, b: true)
        lou.blockedDomains = ["jeu.test"]
        lou.allowlist = ["ecole.test"]
        // Listes des deux comptes sur le disque ; celles du Mac chargées.
        let small = ["yamoxy-block.action", "yamoxy-services.action", "yamoxy-allow.action"]
        _ = try inst.install(.init(files: [("yamoxy-cat-a.action", "{+block}\n.a.test\n"), ("yamoxy-cat-b.action", "{+block}\n.b.test\n"),
                                           ("yamoxy-block.action", PrivoxyActions.customBlockFile(domains: [])),
                                           ("yamoxy-services.action", PrivoxyActions.servicesFile(blocked: [])),
                                           ("yamoxy-allow.action", PrivoxyActions.allowFile(domains: []))],
                                   options: .init(catalog: mac), active: ["yamoxy-cat-a.action"] + small))
        #expect(loaded() == ["yamoxy-cat-a.action"] + small)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("yamoxy-cat-b.action").path))

        // Même compte : rien n'est réécrit, même plus tard (l'en-tête daté ne compte pas).
        let later = Date().addingTimeInterval(3600)
        #expect(try inst.switchRules(to: mac, date: later) == PrivoxyInstaller.SwitchReport())

        // Lou arrive à l'écran : ses listes, ses domaines.
        let toLou = try inst.switchRules(to: lou, date: later)
        #expect(toLou.changed && toLou.missing.isEmpty)
        #expect(loaded() == ["yamoxy-cat-a.action", "yamoxy-cat-b.action"] + small)
        #expect(read("yamoxy-block.action").contains(".jeu.test") && read("yamoxy-allow.action").contains(".ecole.test"))
        #expect(try inst.switchRules(to: lou, date: later.addingTimeInterval(60)).changed == false)

        // Retour au Mac : comme au départ.
        #expect(try inst.switchRules(to: mac).changed)
        #expect(loaded() == ["yamoxy-cat-a.action"] + small && !read("yamoxy-block.action").contains("jeu.test"))

        // Une liste cochée mais jamais téléchargée : signalée, pas chargée.
        var more = mac
        more.categories.append(.init(id: "c", name: "C", enabled: true, sources: []))
        let partial = try inst.switchRules(to: more)
        #expect(partial.missing == ["c"] && loaded() == ["yamoxy-cat-a.action"] + small)

        // Mode strict : sa règle est créée au besoin et remplace les listes.
        var strict = mac
        strict.strictMode = true
        #expect(try inst.switchRules(to: strict).changed)
        #expect(loaded() == ["yamoxy-strict.action"] + small)

        // Compte non filtré : mêmes fichiers, Privoxy en simple relais ; puis retour au filtrage.
        _ = try inst.switchRules(to: mac)
        let filtering = read("config")
        #expect(try inst.switchRules(to: mac, relay: true).changed)
        #expect(read("config") != filtering && loaded() == ["yamoxy-cat-a.action"] + small)
        _ = try inst.switchRules(to: mac)
        #expect(read("config") == filtering)

        // En pause : la config reste en pause, seuls les petits fichiers suivent le compte.
        try inst.pause(options: .init(catalog: mac))
        let paused = read("config")
        #expect(try inst.switchRules(to: lou).changed)
        #expect(read("config") == paused && read("yamoxy-block.action").contains(".jeu.test"))
    }

    @Test func aFileIsComparedByItsRulesNotItsDate() {
        let first = PrivoxyActions.customBlockFile(domains: ["jeu.test"], date: Date(timeIntervalSince1970: 1_800_000_000))
        let later = PrivoxyActions.customBlockFile(domains: ["jeu.test"], date: Date(timeIntervalSince1970: 1_800_086_400))
        let other = PrivoxyActions.customBlockFile(domains: ["autre.test"], date: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(first != later && PrivoxyActions.rules(in: first) == PrivoxyActions.rules(in: later))
        #expect(PrivoxyActions.rules(in: first) != PrivoxyActions.rules(in: other))
    }
}

/// 0.11 : sur un Mac à plusieurs comptes, le choix du compte est en tête de la page détaillée.
@Suite struct DashboardAccountChoiceTests {
    private func page(accounts: Int, logEnabled: Bool = true) -> String {
        let empty = Monitor.summary(from: Monitor.activity([]), index: nil)
        return Dashboard.html(.init(counters: nil, domainsOnLists: 0, summary: empty, logEnabled: logEnabled, version: "0.11.0",
                                    accounts: (0..<accounts).map { ("Compte \($0)", empty) }))
    }

    @Test func theChoiceComesBeforeTheFigures() throws {
        let html = page(accounts: 2)
        let choice = try #require(html.range(of: "class=\"scopes\""))
        let tiles = try #require(html.range(of: "class=\"tiles\""))
        #expect(choice.lowerBound < tiles.lowerBound)
        // Chaque vue a ses tuiles : celles du Mac pour « Tous les comptes », celles du compte sinon.
        #expect(html.components(separatedBy: "class=\"tiles\"").count == 4)
        #expect(html.contains("pendant que Compte 1 était à l'écran"))
    }

    @Test func aMacWithOneAccountHasNoChoice() {
        #expect(!page(accounts: 0).contains("class=\"scopes\""))
        #expect(page(accounts: 2).contains("class=\"scopes\""))
    }

    @Test func withoutTheLogAnAccountShowsNoFigure() {
        #expect(page(accounts: 1, logEnabled: false).contains("<div class=\"tv\">—</div>"))
    }
}

/// 0.11 : « Ce Mac » tient lieu de réglages du parent ; seuls les comptes d'enfants ont un onglet.
@Suite struct AccountTabsTests {
    @Test func onlyStandardAccountsGetATab() {
        let accounts: [(name: String, isAdmin: Bool)] = [("camille", true), ("lou", false), ("sacha", false), ("alex", true)]
        #expect(AccountTabs.names(accounts: accounts, ownRules: []) == ["lou", "sacha"])
        // Un seul compte, ou seulement des administrateurs : pas d'onglets de comptes.
        #expect(AccountTabs.names(accounts: [("camille", true)], ownRules: []).isEmpty)
        #expect(AccountTabs.names(accounts: [("camille", true), ("alex", true)], ownRules: []).isEmpty)
    }

    @Test func anAdministratorWithOwnSettingsKeepsItsTab() {
        let accounts: [(name: String, isAdmin: Bool)] = [("camille", true), ("lou", false)]
        // Réglages propres créés avant cette règle : l'onglet reste, pour pouvoir les retirer.
        #expect(AccountTabs.names(accounts: accounts, ownRules: ["camille"]) == ["camille", "lou"])
        #expect(AccountTabs.names(accounts: accounts, ownRules: ["lou"]) == ["lou"])
    }
}

/// 0.11 : dans la vue d'un compte, seule une règle modifiée lui donne ses propres réglages.
@Suite struct AccountRulesChangeTests {
    @Test func onlyRuleChangesCountAsTheAccountsOwn() {
        let mac = Catalog.default
        #expect(mac.hasSameRules(as: mac))
        // Ce qui vaut pour tout le Mac ne donne pas de réglages propres à un compte.
        var c = mac; c.refreshHours = 168
        #expect(mac.hasSameRules(as: c))
        c = mac; c.filteringEnabled.toggle()
        #expect(mac.hasSameRules(as: c))
        if let i = mac.categories.firstIndex(where: { Catalog.hasLevels($0.id) }) {
            c = mac; c.categories[i].level = .strong
            #expect(mac.hasSameRules(as: c))
        }
        // Une liste cochée, un domaine, le mode strict : des règles.
        c = mac; c.categories[0].enabled.toggle()
        #expect(!mac.hasSameRules(as: c))
        c = mac; c.blockedDomains.append("jeu.test")
        #expect(!mac.hasSameRules(as: c))
        c = mac; c.allowlist.append("ecole.test")
        #expect(!mac.hasSameRules(as: c))
        c = mac; c.strictMode.toggle()
        #expect(!mac.hasSameRules(as: c))
    }

    @Test func theFirstChangeInAnAccountsViewCreatesItsOwnSettings() {
        var l = ServiceLogic(store: .fresh(catalog: .default, name: "Ce Mac"))
        let parent = ServiceClientInfo(uid: 501, isAdmin: true, account: "camille")
        var s = ServiceSession()
        #expect(!l.store.hasOwnRules(account: "lou"))
        // L'app envoie le catalogue affiché (celui du Mac) avec un domaine de plus, pour ce compte.
        var changed = l.store.catalog(forAccount: "lou")
        changed.blockedDomains.append("jeu.test")
        let r = l.handle(.setAccountCatalog(account: "lou", catalog: changed), client: parent, session: &s, at: Date())
        #expect(r.reply.error == nil && r.effects == [.save, .reapply])
        #expect(l.store.hasOwnRules(account: "lou"))
        #expect(l.store.catalog(forAccount: "lou").blockedDomains == ["jeu.test"])
        // Le Mac et les autres comptes ne changent pas.
        #expect(l.store.macCatalog.blockedDomains.isEmpty && l.store.catalog(forAccount: "sacha").blockedDomains.isEmpty)
    }
}

/// 0.11 : blocages rattachés au compte qui était à l'écran, pour la page du moniteur.
@Suite struct AccountActivityTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    private func block(_ host: String, _ minutes: Double) -> BlockLog.Entry { .init(date: at(minutes), target: host, host: host) }

    @Test func theTimelineRemembersWhoWasOnScreen() {
        var t = ScreenTimeline()
        #expect(t.account(at: t0) == nil && t.accounts.isEmpty)
        let first = t.record("camille", at: at(0))
        let same = t.record("camille", at: at(5))          // toujours le même compte : rien de plus
        let second = t.record("lou", at: at(10))
        let login = t.record(nil, at: at(20))              // fenêtre d'ouverture de session
        let third = t.record("camille", at: at(30))
        #expect(first && !same && second && login && third && t.changes.count == 4)
        #expect(t.account(at: at(-1)) == nil)              // avant le premier relevé : inconnu
        #expect(t.account(at: at(0)) == "camille" && t.account(at: at(9.9)) == "camille")
        #expect(t.account(at: at(10)) == "lou" && t.account(at: at(19)) == "lou")
        #expect(t.account(at: at(25)) == nil)
        #expect(t.account(at: at(999)) == "camille")
        #expect(t.accounts == ["camille", "lou"])
        t.reset(to: "lou", at: at(40))
        #expect(t.changes.count == 1 && t.account(at: at(35)) == nil && t.account(at: at(41)) == "lou")
    }

    @Test func theTimelineIsCappedSavedAndPrivate() throws {
        var t = ScreenTimeline()
        for i in 0..<(ScreenTimeline.maxChanges + 10) { t.record(i % 2 == 0 ? "a" : "b", at: at(Double(i))) }
        #expect(t.changes.count == ScreenTimeline.maxChanges && t.changes.first?.date == at(10))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-suite-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var small = ScreenTimeline()
        small.record("lou", at: at(1)); small.record(nil, at: at(2))
        try small.save(to: url)
        #expect(ScreenTimeline.load(from: url) == small)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        // Fichier absent ou illisible : une suite vide, sans erreur.
        #expect(ScreenTimeline.load(from: url.appendingPathExtension("absent")) == ScreenTimeline())
    }

    @Test func blocksGoToTheAccountThatWasOnScreen() {
        var t = ScreenTimeline()
        t.record("camille", at: at(0)); t.record("lou", at: at(10)); t.record(nil, at: at(20)); t.record("sacha", at: at(30))
        let entries = [block("avant.test", -5), block("pub.test", 1), block("jeu.test", 11), block("jeu.test", 12),
                       block("video.test", 15), block("connexion.test", 25)]
        let a = ServiceActivity.make(entries: entries, timeline: t, now: at(40))
        #expect(a.all.total == 6)
        #expect(a.accounts["camille"]?.total == 1 && a.accounts["camille"]?.hosts == ["pub.test": 1])
        #expect(a.accounts["lou"]?.total == 3 && a.accounts["lou"]?.hosts == ["jeu.test": 2, "video.test": 1])
        // Un compte passé à l'écran sans aucun blocage est présent, à zéro.
        #expect(a.accounts["sacha"]?.total == 0 && a.accounts.count == 3)
        // Avant le premier relevé, ou à la fenêtre d'ouverture de session : comptés pour le Mac seulement.
        #expect(a.accounts.values.map(\.total).reduce(0, +) == 4)
        #expect(a.accounts["lou"]?.recent.first?.host == "video.test")
        // Aller-retour par le fil (JSON), comme entre le service et l'app.
        let back = try? JSONDecoder().decode(ServiceActivity.self, from: JSONEncoder().encode(a))
        #expect(back == a)
    }

    @Test func countedBlocksGiveTheSamePageAsTheLog() {
        let entries = [block("a.test", -1), block("a.test", -2), block("b.test", -120), block("vieux.test", -9 * 1440)]
        let direct = Monitor.summarize(entries, index: nil, now: t0)
        let counted = Monitor.summary(from: Monitor.activity(entries, now: t0), index: nil)
        #expect(counted.total == 4 && counted.total == direct.total)
        #expect(counted.perHour.map(\.count) == direct.perHour.map(\.count) && counted.perHour.map(\.hour) == direct.perHour.map(\.hour))
        #expect(counted.perDay.map(\.count).reduce(0, +) == 3)
        #expect(counted.topDomains.first?.host == "a.test" && counted.topDomains.first?.count == 2)
        #expect(counted.recent.first?.host == "a.test")

        // Beaucoup d'hôtes différents : les plus rares sont comptés ensemble, le total reste juste.
        var many = (0..<(BlockActivity.maxHosts + 50)).map { block("h\($0).test", -1) }
        many += [block("souvent.test", -1), block("souvent.test", -2)]
        let big = Monitor.activity(many, now: t0)
        #expect(big.hosts.count == BlockActivity.maxHosts && big.hosts["souvent.test"] == 2 && big.otherHits == 51)
        #expect(big.hosts.values.reduce(0, +) + big.otherHits == big.total)
        #expect(Monitor.summary(from: big, index: nil).perCategory.map(\.count).reduce(0, +) == big.total)
    }

    @Test func onlyTheParentReadsTheActivityOfAllAccounts() {
        var store = ProfileStore.fresh(catalog: .default, name: "Ce Mac")
        store.parentPassword = PasswordHash.make("secret", iterations: 1000)
        var l = ServiceLogic(store: store)
        let parent = ServiceClientInfo(uid: 501, isAdmin: true, account: "camille")
        let kid = ServiceClientInfo(uid: 502, isAdmin: false, account: "lou")
        var a = ServiceSession(), c = ServiceSession()
        #expect(l.handle(.activity, client: kid, session: &c, at: t0).reply.error == .locked)
        #expect(l.handle(.activity, client: parent, session: &a, at: t0).reply.error == .locked)
        _ = l.handle(.unlock(password: "secret"), client: parent, session: &a, at: t0)
        let ok = l.handle(.activity, client: parent, session: &a, at: t0)
        #expect(ok.reply.error == nil && ok.effects == [.attachActivity])
        // Sans mot de passe parent : un administrateur seulement.
        var open = ServiceLogic(store: .fresh(catalog: .default, name: "Ce Mac"))
        var s = ServiceSession()
        #expect(open.handle(.activity, client: kid, session: &s, at: t0).reply.error == .adminOnly)
        #expect(open.handle(.activity, client: parent, session: &s, at: t0).effects == [.attachActivity])
    }

    @Test func theMonitorPageOffersEachAccount() {
        let all = Monitor.summarize([block("a.test", -1), block("jeu.test", -2), block("jeu.test", -3)], index: nil, now: t0)
        let lou = Monitor.summarize([block("jeu.test", -2), block("jeu.test", -3)], index: nil, now: t0)
        let none = Monitor.summarize([], index: nil, now: t0)
        func page(_ accounts: [(name: String, summary: Monitor.Summary)]) -> String {
            Dashboard.html(.init(counters: nil, domainsOnLists: 10, summary: all, logEnabled: true, version: "0.11.0", accounts: accounts))
        }
        let plain = page([])
        #expect(!plain.contains("class=\"scopes\"") && !plain.contains("<script>") && plain.contains("a.test"))
        let scoped = page([("Lou <3", lou), ("Sacha", none)])
        #expect(scoped.contains("class=\"scopes\"") && scoped.contains("Tous les comptes"))
        #expect(scoped.contains("href=\"#s1\">Lou &lt;3</a>") && scoped.contains("href=\"#s2\">Sacha</a>"))   // nom échappé
        #expect(scoped.contains("id=\"s0\">") && scoped.contains("id=\"s1\" hidden>") && scoped.contains("id=\"s2\" hidden>"))
        #expect(scoped.contains("pendant que Lou &lt;3 était à l'écran"))
        #expect(!scoped.contains("http://") && !scoped.contains("https://"))   // page autonome, aucun appel externe
    }
}

/// Textes qui dépendent du Mac : langue de repli et nom d'un réglage de macOS.
@Suite struct SystemWordingTests {
    init() { Localization.forcedLanguage = "fr" }

    /// Un système ni en français ni en anglais (japonais, allemand…) reçoit l'anglais, pas le français.
    @Test func theFallbackLanguageIsEnglish() {
        #expect(Localization.bundle.developmentLocalization == "en")
    }

    /// macOS 14 dit « Ouverture », macOS 15 et suivants « Ouverture et extensions ».
    @Test func theLoginItemsSettingIsNamedAsTheMacNamesIt() {
        defer { Localization.forcedLanguage = "fr" }
        #expect(LoginItemsPane.nameKey(osMajor: 14) != LoginItemsPane.nameKey(osMajor: 15))
        #expect(LoginItemsPane.nameKey(osMajor: 27) == LoginItemsPane.nameKey(osMajor: 15))
        #expect(L(LoginItemsPane.nameKey(osMajor: 14)) == "Ouverture")
        #expect(L(LoginItemsPane.nameKey(osMajor: 15)) == "Ouverture et extensions")
        #expect(L("setup.step.approval.detail", L(LoginItemsPane.nameKey(osMajor: 14))).hasPrefix("Dans Général → Ouverture, activez Yamoxy. "))
        // macOS 14 demande le mot de passe administrateur à cette étape : la fenêtre le dit.
        #expect(L("setup.step.approval.detail", "x").contains("mot de passe administrateur"))
        Localization.forcedLanguage = "en"
        #expect(L(LoginItemsPane.nameKey(osMajor: 14)) == "Login Items")
        #expect(L("setup.step.approval.detail", L(LoginItemsPane.nameKey(osMajor: 15))).hasPrefix("In General → Login Items & Extensions, turn on Yamoxy. "))
        #expect(L("setup.step.approval.detail", "x").contains("administrator password"))
        #expect(L("app.login.approvalMessage", L(LoginItemsPane.nameKey(osMajor: 14))).contains("General → Login Items, allow"))
    }
}

/// Un navigateur réessaie plusieurs fois un site refusé : ses requêtes rapprochées font une tentative.
@Suite struct BlockAttemptTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func req(_ host: String, _ seconds: Double) -> BlockLog.Entry {
        .init(date: t0.addingTimeInterval(seconds), target: host + ":443", host: host)
    }
    /// Une visite de a.test (8 requêtes en une seconde), b.test 9 s après (8 requêtes), puis a.test de nouveau
    /// une minute plus tard, et un traceur isolé.
    private var visit: [BlockLog.Entry] {
        (0..<8).map { req("a.test", Double($0) * 0.1) } + (0..<8).map { req("b.test", 9 + Double($0) * 0.1) }
            + [req("a.test", 60), req("pub.test", 61), req("a.test", 62)]
    }

    @Test func repeatedRequestsMakeOneAttempt() {
        let a = BlockLog.attempts(visit.shuffled())
        #expect(a.map(\.host) == ["a.test", "b.test", "pub.test", "a.test"])
        #expect(a.map(\.requests) == [8, 8, 1, 2])
        #expect(a[0].date == t0.addingTimeInterval(0.7) && a[3].date == t0.addingTimeInterval(62))   // datée de sa dernière requête
        #expect(a[2].hits == nil)                                                // une seule requête : rien de plus
        // Des requêtes espacées de moins de 5 s se suivent dans la même tentative ; au-delà, une nouvelle.
        #expect(BlockLog.attempts([req("a.test", 0), req("a.test", 4), req("a.test", 8)]).map(\.requests) == [3])
        #expect(BlockLog.attempts([req("a.test", 0), req("a.test", 6)]).map(\.requests) == [1, 1])
        #expect(BlockLog.attempts([]).isEmpty)
    }

    @Test func theLatestAttemptsMatchTheFullGrouping() {
        let all = BlockLog.attempts(visit)
        let newestFirst = visit.sorted { $0.date > $1.date }
        for limit in 1...6 {
            let recent = BlockLog.recentAttempts(newestFirst, limit: limit)
            #expect(recent == Array(all.sorted { $0.date > $1.date }.prefix(limit)), "limite \(limit)")
        }
        #expect(BlockLog.recentAttempts([BlockLog.Entry](), limit: 5).isEmpty)
    }

    @Test func theMonitorCountsAttempts() {
        defer { Localization.forcedLanguage = "fr" }
        Localization.forcedLanguage = "fr"
        let now = t0.addingTimeInterval(120)
        let a = Monitor.activity(visit, now: now)
        #expect(a.total == 4 && a.hosts == ["a.test": 2, "b.test": 1, "pub.test": 1])
        #expect(a.perDay.reduce(0, +) == 4 && a.recent.first?.host == "a.test")
        let s = Monitor.summary(from: a, index: nil)
        let html = Dashboard.html(.init(counters: .init(requests: 100, blocked: 19, since: now), domainsOnLists: 10,
                                        summary: s, logEnabled: true, version: "0.11.3"))
        #expect(html.contains("×\u{202F}8") && html.contains("8 requêtes du navigateur") && html.contains("comptent pour un seul blocage"))
        #expect(!html.contains("×\u{202F}1<"))
    }

    @Test func aFileGivesItsLatestAttempts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-tentatives-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("log"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var lines = (0..<8).map { "2026-12-22 00:01:03.\(100 + $0) 0000700001 Crunch: Blocked: a.test:443" }
        lines += (0..<8).map { "2026-12-22 00:01:12.\(100 + $0) 0000700001 Crunch: Blocked: b.test:443" }
        lines.insert("2026-12-22 00:01:05.000 0000700001 Request: autre.test/", at: 8)
        try (lines.joined(separator: "\n") + "\n").write(to: BlockLog.logFile(confDir: dir), atomically: true, encoding: .utf8)
        let recent = BlockLog.recent(BlockLog.logFile(confDir: dir), limit: 5)
        #expect(recent.map(\.host) == ["b.test", "a.test"] && recent.map(\.requests) == [8, 8])
        #expect(BlockLog.recent(BlockLog.logFile(confDir: dir), limit: 1).map(\.requests) == [8])
    }
}

/// Pas de fenêtre « site bloqué » dans un compte pour une action faite dans un autre.
@Suite struct BlockOwnerTests {
    private let parent: UInt32 = 501, child: UInt32 = 502
    private let site = "exemple-adulte.test"

    @Test func aSingleSessionAlwaysOwnsItsBlocks() {
        var o = BlockOwners()
        #expect(o.owner(of: site, screen: parent, open: [parent]) == parent)
        #expect(o.owner(of: site, screen: parent, open: [parent]) == parent)
        // Sessions illisibles : comme avant, le compte à l'écran.
        #expect(o.owner(of: "autre.test", screen: parent, open: []) == parent)
    }

    @Test func aBackgroundSessionKeepsTheSitesItAskedFor() {
        var o = BlockOwners()
        #expect(o.owner(of: site, screen: child, open: [parent, child]) == child)
        // Le parent reprend la main ; le navigateur de l'enfant, resté ouvert, redemande le site.
        let retry = o.owner(of: site, screen: parent, open: [parent, child])
        #expect(retry == child)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let alert = BlockAlert(site: site, reason: "Adultes", key: site, at: t0, uid: retry)
        #expect(BlockAlert.visible(alert, to: parent, consoleUID: parent, now: t0.addingTimeInterval(1)) == nil)
        #expect(BlockAlert.visible(alert, to: child, consoleUID: parent, now: t0.addingTimeInterval(1)) == nil)
        // Des heures plus tard, au réveil du Mac : toujours à l'enfant.
        #expect(o.owner(of: site, screen: parent, open: [parent, child]) == child)
        // Un autre site, que le parent ouvre lui-même : à lui, avec sa fenêtre.
        #expect(o.owner(of: "autre.test", screen: parent, open: [parent, child]) == parent)
        // L'enfant revient à l'écran et rouvre le site : c'est le sien, il voit la fenêtre.
        #expect(o.owner(of: site, screen: child, open: [parent, child]) == child)
        // Fenêtre d'ouverture de session : le site connu reste à l'enfant, un site inconnu n'est à personne.
        #expect(o.owner(of: site, screen: nil, open: [parent, child]) == child)
        #expect(o.owner(of: "nouveau.test", screen: nil, open: [parent, child]) == nil)
    }

    @Test func aClosedSessionIsForgotten() {
        var o = BlockOwners()
        #expect(o.owner(of: site, screen: child, open: [parent, child]) == child)
        // L'enfant a fermé sa session : le site ouvert ensuite par le parent est à lui.
        #expect(o.owner(of: site, screen: parent, open: [parent]) == parent)
        #expect(o.owner(of: site, screen: parent, open: [parent, child]) == parent)
    }

    @Test func theFileIsPrivateAndHoldsNoSiteName() throws {
        var o = BlockOwners()
        _ = o.owner(of: site, screen: child, open: [parent, child])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-owners-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try o.save(to: url)
        #expect(BlockOwners.load(from: url) == o)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("exemple"))
        #expect(BlockOwners.load(from: url.appendingPathExtension("absent")) == BlockOwners())
    }

    @Test func openSessionsAreReadFromTheConsoleUserState() {
        let state: [String: Any] = ["Name": "camille", "UID": 501, "SessionInfo": [
            ["kCGSSessionUserIDKey": 502, "kCGSSessionUserNameKey": "lou", "kCGSSessionOnConsoleKey": false],
            ["kCGSSessionUserIDKey": 501, "kCGSSessionUserNameKey": "camille", "kCGSSessionOnConsoleKey": true]]]
        #expect(BlockOwners.openSessions(in: state) == [501, 502])
        #expect(BlockOwners.openSessions(in: nil).isEmpty && BlockOwners.openSessions(in: ["Name": "x"]).isEmpty)
    }
}

/// Les relances d'une session en arrière-plan sont comptées, dans le moniteur, pour le compte qui a demandé le site.
@Suite struct BackgroundBlockTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    private func block(_ host: String, _ minutes: Double) -> BlockLog.Entry { .init(date: at(minutes), target: host + ":443", host: host) }

    @Test func aRetryIsCountedForTheAccountThatAskedForTheSite() {
        // Lou ouvre le site (minute 1), Camille reprend l'écran (minute 10) ; le navigateur de Lou le redemande
        // aux minutes 12 et 400 (réveil du Mac). Entre-temps Camille se voit bloquer un traceur, à elle.
        var t = ScreenTimeline()
        t.record("lou", at: at(0)); t.record("camille", at: at(10))
        let burst = (0..<8).map { block("adulte.test", 12 + Double($0) / 600) }
        let entries = [block("adulte.test", 1)] + burst + [block("pub.test", 13), block("adulte.test", 400)]
        var bg = BackgroundBlocks()
        for e in burst + [entries.last!] { bg.note(host: e.host, account: "lou", since: at(1), at: e.date) }
        #expect(bg.periods.count == 1 && bg.periods[0].from == burst[0].date && bg.periods[0].to == at(400))

        let before = ServiceActivity.make(entries: entries, timeline: t, now: at(420))
        #expect(before.accounts["lou"]?.total == 1 && before.accounts["camille"]?.total == 3)
        let a = ServiceActivity.make(entries: entries, timeline: t, background: bg, now: at(420))
        #expect(a.all.total == 4)
        #expect(a.accounts["lou"]?.total == 3 && a.accounts["lou"]?.hosts == ["adulte.test": 3])
        #expect(a.accounts["camille"]?.total == 1 && a.accounts["camille"]?.hosts == ["pub.test": 1])
    }

    @Test func aNewOwnershipStartsANewPeriod() {
        var bg = BackgroundBlocks()
        bg.note(host: "adulte.test", account: "lou", since: at(1), at: at(12))
        bg.note(host: "adulte.test", account: "lou", since: at(1), at: at(20))
        // Lou a fermé sa session ; Camille a ouvert le site elle-même (minute 30) ; plus tard Lou le redemande.
        bg.note(host: "adulte.test", account: "lou", since: at(50), at: at(60))
        #expect(bg.periods.count == 2)
        let who = bg.lookup()
        #expect(who(block("adulte.test", 15)) == "lou" && who(block("adulte.test", 60)) == "lou")
        #expect(who(block("adulte.test", 30)) == nil)          // entre les deux périodes : au compte à l'écran
        #expect(who(block("autre.test", 15)) == nil && who(block("adulte.test", 11)) == nil)
        #expect(BackgroundBlocks().lookup()(block("adulte.test", 15)) == nil)
        bg.reset()
        #expect(bg.periods.isEmpty)
    }

    @Test func theListIsCappedSavedAndPrivate() throws {
        var bg = BackgroundBlocks()
        for i in 0..<(BackgroundBlocks.maxPeriods + 5) { bg.note(host: "h\(i).test", account: "lou", since: at(0), at: at(Double(i))) }
        #expect(bg.periods.count == BackgroundBlocks.maxPeriods && bg.lookup()(block("h0.test", 0)) == nil)
        var small = BackgroundBlocks()
        small.note(host: "adulte.test", account: "lou", since: Date(), at: Date())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-arriere-plan-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try small.save(to: url)
        #expect(BackgroundBlocks.load(from: url) == small)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("adulte"))
        #expect(BackgroundBlocks.load(from: url.appendingPathExtension("absent")) == BackgroundBlocks())
    }

    @Test func ownershipKeepsItsStartDateAndReadsThe0114File() throws {
        var o = BlockOwners()
        _ = o.owner(of: "adulte.test", screen: 502, open: [501, 502], now: at(1))
        _ = o.owner(of: "adulte.test", screen: 501, open: [501, 502], now: at(12))   // relance : rien ne change
        _ = o.owner(of: "adulte.test", screen: 502, open: [501, 502], now: at(20))
        #expect(o.assignedAt("adulte.test") == at(1) && o.assignedAt("autre.test") == .distantPast)
        _ = o.owner(of: "adulte.test", screen: 501, open: [501], now: at(30))          // session fermée : au parent
        #expect(o.assignedAt("adulte.test") == at(30))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-owners-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try o.save(to: url)
        #expect(BlockOwners.load(from: url) == o)
        // Fichier écrit par la 0.11.4, sans dates : les rattachements sont gardés.
        try Data("{\"owners\":{\"\(BlockOwners.fingerprint("adulte.test"))\":502}}".utf8).write(to: url)
        var old = BlockOwners.load(from: url)
        #expect(old.owner(of: "adulte.test", screen: 501, open: [501, 502]) == 502)
        #expect(old.assignedAt("adulte.test") == .distantPast)
    }

    @Test func onlyABlockOfTheOnScreenAccountIsShown() {
        let n = BlockNotifier(confDir: FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-absent-\(UUID().uuidString)"))
        func seen(_ site: String) -> BlockNotifier.Seen { (block(site, 0), .init(site: site, reason: "Adultes", key: site)) }
        let both = [seen("relance.test"), seen("visite.test")]
        // Le premier site est une relance en arrière-plan : c'est le second, celui du compte à l'écran, qui est signalé.
        #expect(n.choose(from: both, now: t0, eligible: { $0.key == "visite.test" })?.site == "visite.test")
        #expect(n.choose(from: both, now: t0.addingTimeInterval(5), eligible: { $0.key == "visite.test" }) == nil)   // déjà signalé
        // La relance n'a pas pris la place : si son compte revient à l'écran et rouvre le site, il a sa fenêtre.
        #expect(n.choose(from: both, now: t0.addingTimeInterval(9), eligible: { _ in true })?.site == "relance.test")
        #expect(n.choose(from: both, now: t0.addingTimeInterval(BlockNotifier.repeatInterval + 10))?.site == "relance.test")
    }
}

/// Le mot de passe parent survit à une mise à jour : des `profiles.json` écrits par d'anciennes versions
/// (chacun produit par le code de la version indiquée, avec un mot de passe d'essai) sont relus tels quels.
@Suite struct OldSettingsFileTests {
    private static let password = "essai-6EFD1141"
    private static let files: [(version: String, json: String)] = [
        ("0.10.0", #"{"assignments":{},"defaultProfileID":"ce-mac","parentPassword":{"hash":"KjaKEAzUpiY8ZoveXrneaKrB5NUCgWwWTu4rBsOewwM=","iterations":210000,"salt":"Nuts+Wrp93jh1RfVj3Uriw=="},"profiles":[{"catalog":{"advanced":{"logBlocked":false,"proxyBypass":[]},"allowlist":[],"blockWhenClosed":false,"blockedDomains":["example.net"],"categories":[],"filteringEnabled":true,"hardenPrivoxy":true,"notifyBlocked":true,"refreshHours":24,"services":{},"strictMode":false},"id":"ce-mac","name":"Ce Mac"}],"takesOverSystemProxy":false,"version":1}"#),
        ("0.10.6", #"{"adminsUnlocked":false,"assignments":{},"defaultProfileID":"ce-mac","parentPassword":{"hash":"qTD152+IUOTRXX4N6BORn0UwVnuEdiBX7lKtKnQrdJg=","iterations":210000,"salt":"LjKOZKPGYRy4b3YDnObw5w=="},"profiles":[{"catalog":{"advanced":{"logBlocked":false,"proxyBypass":[]},"allowlist":[],"blockWhenClosed":false,"blockedDomains":["example.net"],"categories":[],"filteringEnabled":true,"hardenPrivoxy":true,"notifyBlocked":true,"refreshHours":24,"services":{},"strictMode":false},"id":"ce-mac","name":"Ce Mac"}],"takesOverSystemProxy":false,"version":1}"#),
        ("0.11.2", #"{"adminsUnlocked":false,"assignments":{},"defaultProfileID":"ce-mac","parentPassword":{"hash":"asloekIacMFvivW/n0YpxdlYDydC+pr2jyH6CwW9ZYQ=","iterations":210000,"salt":"fY3V51FZCeXR+xY/vKbtPw=="},"profiles":[{"catalog":{"advanced":{"logBlocked":false,"proxyBypass":[]},"allowlist":[],"blockWhenClosed":false,"blockedDomains":["example.net"],"categories":[],"filteringEnabled":true,"hardenPrivoxy":true,"notifyBlocked":true,"refreshHours":24,"services":{},"strictMode":false},"id":"ce-mac","name":"Ce Mac"}],"takesOverSystemProxy":false,"unfilteredAccounts":[],"version":1}"#)
    ]

    @Test func thePasswordWrittenByAnOlderVersionStillLocksTheSettings() throws {
        for f in Self.files {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(f.version)-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            try Data(f.json.utf8).write(to: url)
            let store = try ProfileStore.load(from: url)
            #expect(store.isValid, "\(f.version)")
            #expect(store.parentPassword?.verify(Self.password) == true, "\(f.version)")
            #expect(store.parentPassword?.verify(Self.password + "x") == false, "\(f.version)")
            #expect(store.profile(forAccount: "lou").catalog.blockedDomains == ["example.net"], "\(f.version)")
            #expect(!store.adminsUnlocked && store.isFiltered(account: "lou"), "\(f.version)")

            // Dans le service : l'enfant ne peut rien changer, le parent non plus sans le mot de passe.
            var logic = ServiceLogic(store: store)
            let child = ServiceClientInfo(uid: 502, isAdmin: false, account: "lou")
            let parent = ServiceClientInfo(uid: 501, isAdmin: true, account: "camille")
            var session = ServiceSession()
            #expect(logic.handle(.status, client: child, session: &session).reply.hasPassword, "\(f.version)")
            #expect(!logic.handle(.status, client: child, session: &session).reply.canModify, "\(f.version)")
            #expect(!logic.handle(.status, client: parent, session: &session).reply.canModify, "\(f.version)")
            #expect(logic.handle(.setPassword(nil), client: child, session: &session).reply.error != nil, "\(f.version)")
            #expect(logic.handle(.unlock(password: "faux"), client: child, session: &session).reply.error != nil, "\(f.version)")
            // Mode parent, dans le compte de l'enfant : le bon mot de passe ouvre, « Verrouiller » referme.
            #expect(logic.handle(.unlock(password: Self.password), client: child, session: &session).reply.error == nil, "\(f.version)")
            #expect(logic.handle(.status, client: child, session: &session).reply.canModify, "\(f.version)")
            #expect(logic.handle(.lock, client: child, session: &session).reply.error == nil, "\(f.version)")
            #expect(!logic.handle(.status, client: child, session: &session).reply.canModify, "\(f.version)")
            #expect(logic.store.parentPassword == store.parentPassword, "\(f.version)")

            // Réenregistré par la version actuelle, puis relu : toujours le même mot de passe.
            try logic.store.save(to: url)
            #expect(try ProfileStore.load(from: url).parentPassword?.verify(Self.password) == true, "\(f.version)")
        }
    }
}
