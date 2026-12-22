import AppKit
import KidSafeCore
import SwiftUI
import WebKit

/// Captures d'écran du guide : l'app dessine ses propres vues (données de démonstration) dans des
/// fenêtres hors écran et les enregistre en PNG. Aucune autorisation d'enregistrement d'écran n'est nécessaire.
///   KIDSAFE_SCREENSHOTS=<dossier> KIDSAFE_LANG=fr KidSafe.app/Contents/MacOS/KidSafe
@MainActor
struct Screenshotter {
    let model: AppModel

    func run(into dir: URL) {
        if let lang = ProcessInfo.processInfo.environment["KIDSAFE_LANG"] { Localization.forcedLanguage = lang }
        NSApp.setActivationPolicy(.regular)   // pour que les fenêtres de capture puissent être actives
        NSApp.activate(ignoringOtherApps: true)
        model.loadDemoState()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        shoot(AnyView(MenuShot()), "menu", width: 330, into: dir)
        shoot(AnyView(BlockSplashView(site: "pokerstars.com", reason: L("category.gambling")).padding(14)
                        .background(Color(nsColor: .windowBackgroundColor))), "splash", width: 448, into: dir)
        shoot(AnyView(TabShot { Form { Section(L("app.general.protection")) { BlockMessageSetting() } }.formStyle(.grouped).toggleStyle(ColorSwitchStyle()) }),
              "block-setting", width: 620, height: 200, into: dir)
        windowShot(tab: 0, "lists", into: dir)
        if let sec = model.catalog.categories.first(where: { $0.id == "security" }) {
            shoot(AnyView(ListInfoView(category: sec).background(Color(nsColor: .windowBackgroundColor))), "list-info", width: 360, into: dir)
        }
        windowShot(tab: 1, "social", into: dir)
        windowShot(tab: 2, "domains", into: dir)
        windowShot(tab: 3, "general", into: dir)
        windowShot(tab: 4, "advanced", into: dir)
        shoot(AnyView(MonitorView().background(Color(nsColor: .windowBackgroundColor))), "monitor", width: 340, into: dir)
        dashboard(into: dir)
        // Vérification de mise en page (pas pour le guide) : KIDSAFE_SHOTS_ALERTS=1.
        if ProcessInfo.processInfo.environment["KIDSAFE_SHOTS_ALERTS"] != nil {
            // Onglet Avancé en entier (le bas, avec les exclusions du proxy, n'apparaît pas dans la fenêtre).
            shoot(AnyView(TabShot { AdvancedTab().toggleStyle(ColorSwitchStyle()) }), "advanced-full", width: 620, height: 1500, into: dir)
            let (a, _) = AppModel.makeCheckboxAlert(title: L("protect.offer.title"), message: L("protect.offer.message"),
                choices: [L("protect.offer.bypass"), L("protect.offer.blockWhenClosed"), L("protect.offer.firefox")],
                ok: L("protect.offer.apply"), cancel: L("protect.offer.later"))
            alertShot(a, "alert-protect", into: dir)
            let (c, _) = AppModel.makeCheckboxAlert(title: L("protect.cleanup.title"), message: L("protect.cleanup.message"),
                choices: [L("protect.cleanup.bypass"), L("protect.cleanup.firefox")],
                ok: L("protect.cleanup.ok"), cancel: L("protect.cleanup.keep"))
            alertShot(c, "alert-cleanup", into: dir)
            model.loadDemoManagedElsewhere()
            shoot(AnyView(MenuShot()), "menu-managed", width: 330, into: dir)
            model.loadDemoManagedElsewhere(filtering: false)
            shoot(AnyView(MenuShot()), "menu-managed-paused", width: 330, into: dir)
        }
        if ProcessInfo.processInfo.environment["KIDSAFE_SHOTS_ALERTS"] != nil {
            // Menu minimal d'un compte enfant (service système installé).
            model.child.loadDemo(protection: .protected, blocked: ["tiktok", "instagram"])
            shoot(AnyView(MenuShot()), "child-protected", width: 330, into: dir)
            model.child.loadDemo(protection: .paused(until: Date().addingTimeInterval(14 * 60)))
            shoot(AnyView(MenuShot()), "child-paused", width: 330, into: dir)
            model.child.loadDemo(protection: .problem(.proxyNotSet))
            shoot(AnyView(MenuShot()), "child-problem", width: 330, into: dir)
            model.child.loadDemo(protection: .problem(.proxyNotApplied))
            shoot(AnyView(MenuShot()), "child-proxy-ignored", width: 330, into: dir)
            model.child.loadDemo(protection: .problem(.unreachable))
            shoot(AnyView(MenuShot()), "child-unreachable", width: 330, into: dir)
            model.child.loadDemo(protection: .updating)
            shoot(AnyView(MenuShot()), "child-updating", width: 330, into: dir)
            model.child.loadDemo(protection: .protectedByAccount("camille"))
            shoot(AnyView(MenuShot()), "child-legacy", width: 330, into: dir)
            model.child.loadDemo(protection: .protected, parentMode: true)
            shoot(AnyView(MenuShot()), "child-parent-mode", width: 330, into: dir)
            model.child.message = L("child.expired")
            shoot(AnyView(MenuShot()), "child-expired", width: 330, into: dir)
            model.child.active = false
            // Offre du service dans un compte administrateur en 0.9 : carte du menu, puis la fenêtre à chaque étape.
            model.demoOfferService = true
            model.loadDemoOwnFiltering()
            shoot(AnyView(MenuShot()), "setup-menu-card", width: 330, into: dir)
            model.macAccounts = [MacAccount(name: "camille", fullName: "Camille Martin", isAdmin: true, isCurrent: true),
                                 MacAccount(name: "lou", fullName: "Lou", isAdmin: false, isCurrent: false),
                                 MacAccount(name: "sacha", fullName: "Sacha", isAdmin: false, isCurrent: false)]
            shoot(AnyView(ServiceSetupView()), "setup-offer", width: 520, into: dir)
            // Mac à un seul compte : autres textes.
            let several = model.macAccounts
            model.macAccounts = [several[0]]
            shoot(AnyView(ServiceSetupView()), "setup-offer-single", width: 520, into: dir)
            shoot(AnyView(MenuShot()), "setup-menu-card-single", width: 330, into: dir)
            model.macAccounts = several
            for step in [SetupStep.approval, .lists, .done] {
                model.setupStep = step
                shoot(AnyView(ServiceSetupView()), "setup-\(step)", width: 520, into: dir)
            }
            // La vraie fenêtre garde la même instance d'un bout à l'autre : elle doit suivre la hauteur du contenu.
            panelShot(from: .settings, to: .done, "setup-panel-done", into: dir)
            // Comme au vrai premier lancement : la fenêtre s'ouvre avant que les comptes soient lus.
            let loaded = model.macAccounts
            model.macAccounts = []
            let longName = [MacAccount(name: "camille", fullName: "Camille Martin-Lefebvre", isAdmin: true, isCurrent: true), loaded[1]]
            panelShot(from: nil, to: nil, "setup-panel-offer", accountsAfter: longName, into: dir)
            panelShot(from: .settings, to: .done, "setup-panel-done-two", into: dir)
            model.macAccounts = loaded
            model.setupStep = .handover
            model.setupError = L("service.refused")
            shoot(AnyView(ServiceSetupView()), "setup-error", width: 520, into: dir)
            model.setupStep = nil
            model.setupError = nil
            model.demoOfferService = false
            // Interface complète d'un compte administrateur, branchée sur le service.
            model.loadDemoService()
            shoot(AnyView(MenuShot()), "service-menu", width: 330, into: dir)
            windowShot(tab: 3, "service-general", into: dir)
            windowShot(tab: 4, "service-advanced", into: dir)
            windowShot(tab: 3, "service-protection", scrollTo: "protection", keepTop: 372, into: dir)
            windowShot(tab: 3, "service-password", scrollTo: "password", into: dir)
            // 0.11 : Lou a ses propres réglages (plus de listes, un domaine bloqué), Sacha suit ceux du Mac.
            var lou = model.catalog
            for i in lou.categories.indices where lou.categories[i].custom != true { lou.categories[i].enabled = i % 3 != 2 }
            lou.blockedDomains = ["jeux-en-ligne.example"]
            model.loadDemoService(ownRules: ["lou": lou])
            model.editingAccount = "lou"; model.absorbService()
            windowShot(tab: 0, "service-scope-lists", into: dir)
            shoot(AnyView(MonitorView().background(Color(nsColor: .windowBackgroundColor))), "monitor-accounts", width: 340, into: dir)
            windowShot(tab: 2, "service-scope-domains", into: dir)
            model.editingAccount = "sacha"; model.absorbService()
            windowShot(tab: 0, "service-scope-follows", into: dir)
            model.editingAccount = nil; model.absorbService()
            windowShot(tab: 0, "service-scope-mac", into: dir)
            // Retour de la vue d'un compte (3 onglets) à « Ce Mac » (5 onglets), dans la même fenêtre.
            model.editingAccount = "lou"; model.absorbService()
            windowShot(tab: 0, "service-scope-back", backToMac: true, into: dir)
            model.loadDemoService()
            // 0.11 : le compte du parent n'est pas filtré (case « Filtré » décochée).
            model.loadDemoService(unfiltered: ["camille"])
            windowShot(tab: 3, "service-accounts", scrollTo: "protection", keepTop: 372, into: dir)
            model.loadDemoService(protection: .accountUnfiltered)
            shoot(AnyView(MenuShot()), "service-menu-unfiltered", width: 330, into: dir)
            model.child.loadDemo(protection: .accountUnfiltered)
            shoot(AnyView(MenuShot()), "child-unfiltered", width: 330, into: dir)
            model.child.active = false
            model.loadDemoService()
            model.loadDemoService(locked: true)
            shoot(AnyView(MenuShot()), "service-menu-locked", width: 330, into: dir)
            model.loadDemoService(protection: .problem(.proxyNotSet))
            shoot(AnyView(MenuShot()), "service-menu-noproxy", width: 330, into: dir)
            model.loadDemoService(protection: .problem(.proxyNotApplied))
            shoot(AnyView(MenuShot()), "service-menu-proxy-ignored", width: 330, into: dir)
            model.loadDemoService(protection: .problem(.unreachable))
            shoot(AnyView(MenuShot()), "service-menu-down", width: 330, into: dir)
            model.loadDemoService(protection: .updating)
            shoot(AnyView(MenuShot()), "service-menu-updating", width: 330, into: dir)
            model.loadDemoService(false)
        }
        model.loadDemoProtection()   // en dernier : mot de passe de démonstration (le menu ci-dessus n'en a pas)
        windowShot(tab: 3, "protection", scrollTo: "protection", keepTop: 372, into: dir)
    }

    /// Fenêtre de réglages complète, comme une capture de l'écran : barre de titre, onglets, pied de page,
    /// coins arrondis. `keepTop` : hauteur gardée (en points, depuis le haut), pour une seule section.
    /// Fenêtre d'installation construite comme la vraie (AppDelegate.showServiceSetup), ouverte sur une étape
    /// puis passée à une autre : la capture montre la fenêtre telle qu'elle reste, sans la recréer.
    private func panelShot(from: SetupStep?, to: SetupStep?, _ name: String, accountsAfter: [MacAccount]? = nil, into dir: URL) {
        model.setupStep = from
        let p = AppDelegate.makeSetupPanel(model: model, close: {})
        p.appearance = NSAppearance(named: .aqua)
        p.makeKeyAndOrderFront(nil)
        p.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        model.setupStep = to
        if let accountsAfter { model.macAccounts = accountsAfter }
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        if let frame = p.contentView?.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
            frame.display()
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        p.orderOut(nil)
    }

    private func windowShot(tab: Int, _ name: String, scrollTo: String? = nil, keepTop: CGFloat? = nil, backToMac: Bool = false, into dir: URL) {
        // Même construction que la vraie fenêtre (AppDelegate.showSettings).
        let controller = NSHostingController(rootView: SettingsView(selection: TabChoice(tab), generalScrollTarget: scrollTo).environmentObject(model)
                                                .environment(\.colorScheme, .light).environment(\.controlActiveState, .key))
        let w = KeyWindow(contentViewController: controller)
        w.styleMask = [.titled, .closable, .miniaturizable]
        w.appearance = NSAppearance(named: .aqua)
        w.title = L("app.settings")
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        if backToMac {
            model.selectEditingAccount(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        }
        w.makeFirstResponder(nil)   // pas de curseur clignotant dans un champ de texte
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        if ProcessInfo.processInfo.environment["KIDSAFE_SHOTS_DEBUG"] != nil { print(name, "key:", w.isKeyWindow, "app active:", NSApp.isActive, w.frame) }
        guard let frame = w.contentView?.superview else { return }   // cadre de la fenêtre, barre de titre comprise
        frame.display()
        guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        w.orderOut(nil)
        guard let full = rep.cgImage else { return }
        let scale = CGFloat(full.width) / frame.bounds.width
        let keep = min(CGFloat(full.height), (keepTop ?? frame.bounds.height) * scale)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: full.width, height: Int(keep), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let r = 16 * scale
        // Coins arrondis en haut ; en bas seulement si la fenêtre est entière (sinon le cadre déborde sous l'image).
        let below = keepTop == nil ? 0 : r * 2
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: -below, width: CGFloat(full.width), height: keep + below),
                           cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.clip()
        // L'app dessine hors écran sans être au premier plan ; trois éléments manquent alors dans la capture :
        // - la barre d'onglets n'est qu'un voile transparent (8 % de noir) sans le fond de la fenêtre dessous ;
        // - l'onglet choisi y laisse un trou transparent, sans son nom ;
        // - les boutons de la barre de titre sont gris.
        // On les complète, aux positions réelles. En pixels, lignes comptées depuis le haut.
        let tabs = Self.firstSubview(of: frame, NSTabView.self)
        let toFrame: (NSView) -> CGRect = { v in
            let r = v.convert(v.bounds, to: frame)
            return frame.isFlipped ? CGRect(x: r.minX, y: frame.bounds.height - r.maxY, width: r.width, height: r.height) : r
        }
        var strip: (x0: Int, x1: Int, y0: Int, y1: Int)?, hole: (x0: Int, x1: Int, y0: Int, y1: Int)?
        func grow(_ b: inout (x0: Int, x1: Int, y0: Int, y1: Int)?, _ x: Int, _ y: Int) {
            b = b.map { (min($0.x0, x), max($0.x1, x), min($0.y0, y), max($0.y1, y)) } ?? (x, x, y, y)
        }
        if let tabs {
            let top = Int(((frame.bounds.height - toFrame(tabs).maxY) * scale).rounded())   // bord haut de NSTabView
            let margin = Int(r) + 4
            for y in max(0, top - Int(30 * scale))..<min(rep.pixelsHigh, top + Int(30 * scale)) {
                for x in margin..<(rep.pixelsWide - margin) {
                    let a = rep.colorAt(x: x, y: y)?.alphaComponent ?? 1
                    if a < 0.99 { grow(&strip, x, y) }
                    if a < 0.01 { grow(&hole, x, y) }
                }
            }
        }
        let cgY = { (row: Int) -> CGFloat in keep - CGFloat(row) - 1 }   // ligne de pixel → y de CGContext
        if let s = strip {
            // Fond sous la barre : celui de la même ligne, juste à droite (blanc en haut, gris du cadre en bas).
            for y in s.y0...s.y1 {
                let c = rep.colorAt(x: s.x1 + 8, y: y).flatMap { $0.alphaComponent > 0.99 ? $0.cgColor : nil } ?? CGColor(gray: 1, alpha: 1)
                ctx.setFillColor(c)
                ctx.fill(CGRect(x: CGFloat(s.x0), y: cgY(y), width: CGFloat(s.x1 - s.x0 + 1), height: 1))
            }
        }
        ctx.draw(full, in: CGRect(x: 0, y: keep - CGFloat(full.height), width: CGFloat(full.width), height: CGFloat(full.height)))
        if let h = hole, let tabs, let label = tabs.selectedTabViewItem?.label {
            let box = CGRect(x: CGFloat(h.x0), y: cgY(h.y1), width: CGFloat(h.x1 - h.x0 + 1), height: CGFloat(h.y1 - h.y0 + 1))
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.078)); ctx.fill(box)   // voile de la barre sous les coins
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -scale / 2), blur: 2 * scale, color: CGColor(gray: 0, alpha: 0.15))
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.addPath(CGPath(roundedRect: box.insetBy(dx: scale, dy: scale), cornerWidth: 7 * scale, cornerHeight: 7 * scale, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
            let font = NSFont(descriptor: tabs.font.fontDescriptor, size: tabs.font.pointSize * scale) ?? tabs.font
            let text = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor(white: 0, alpha: 0.85)])   // couleur fixe : le Mac peut être en mode sombre
            let size = text.size()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            text.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2))
            NSGraphicsContext.restoreGraphicsState()
        }
        ctx.translateBy(x: 0, y: keep - CGFloat(full.height))
        ctx.scaleBy(x: scale, y: scale)
        for (kind, color) in [(NSWindow.ButtonType.closeButton, (255, 95, 87)), (.miniaturizeButton, (254, 188, 46))] {
            guard let b = w.standardWindowButton(kind) else { continue }
            let r = toFrame(b)
            let d = min(r.width, r.height) - 1, c = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
            ctx.setFillColor(CGColor(srgbRed: CGFloat(color.0) / 255, green: CGFloat(color.1) / 255, blue: CGFloat(color.2) / 255, alpha: 1))
            ctx.fillEllipse(in: c)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.12)); ctx.setLineWidth(0.5)
            ctx.strokeEllipse(in: c.insetBy(dx: 0.25, dy: 0.25))
        }
        guard let out = ctx.makeImage() else { return }
        let png = NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
        try? png?.write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// Fenêtre hors écran + cacheDisplay : rendu réel des contrôles AppKit, en apparence claire.
    /// Alerte affichée hors des modales, puis enregistrée telle que macOS la dessine.
    private func alertShot(_ a: NSAlert, _ name: String, into dir: URL) {
        a.layout()
        let w = a.window
        w.orderFront(nil)
        w.displayIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        guard let view = w.contentView?.superview ?? w.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        w.orderOut(nil)
    }

    private func shoot(_ view: AnyView, _ name: String, width: CGFloat, height: CGFloat? = nil, into dir: URL) {
        let host = NSHostingView(rootView: view.environmentObject(model).environmentObject(model.child).environment(\.colorScheme, .light)
                                    .environment(\.controlActiveState, .key))
        host.appearance = NSAppearance(named: .aqua)
        let size = CGSize(width: width, height: height ?? host.fittingSize.height)
        let w = KeyWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.contentView = host
        // Fenêtre active : sinon macOS dessine les interrupteurs et boutons en gris.
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))   // laisse SwiftUI terminer le rendu
        if ProcessInfo.processInfo.environment["KIDSAFE_SHOTS_DEBUG"] != nil { print(name, "key:", w.isKeyWindow, "app active:", NSApp.isActive) }
        host.display()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        w.orderOut(nil)
    }

    private static func firstSubview<T: NSView>(of view: NSView, _ type: T.Type) -> T? {
        for v in view.subviews {
            if let t = v as? T { return t }
            if let t = firstSubview(of: v, type) { return t }
        }
        return nil
    }

    /// Page détaillée du moniteur, rendue par WebKit avec un journal de démonstration.
    private func dashboard(into dir: URL) {
        let now = Date()
        let hosts = ["www.tiktok.com": 129, "m.youtube.com": 101, "roblox.com": 47, "adult-site.example": 21, "casino.example": 14, "ads.example": 9]
        var entries: [BlockLog.Entry] = []
        var rng = SystemRandomNumberGenerator()
        for (h, n) in hosts { for _ in 0..<n {
            let ago = TimeInterval(Int.random(in: 0..<(Bool.random(using: &rng) ? 86_400 : 6 * 86_400), using: &rng))
            entries.append(.init(date: now.addingTimeInterval(-ago), target: h, host: h))
        } }
        // Une visite refusée : le navigateur réessaie, le moniteur n'en fait qu'une ligne (× 6).
        for i in 0..<6 { entries.append(.init(date: now.addingTimeInterval(-90 + Double(i) * 0.2), target: "adult-site.example", host: "adult-site.example")) }
        for i in 0..<3 { entries.append(.init(date: now.addingTimeInterval(-300 + Double(i) * 0.3), target: "www.tiktok.com", host: "www.tiktok.com")) }
        var summary = Monitor.summarize(entries, index: nil, now: now)
        summary.perCategory = [(L("category.adult"), 139), ("TikTok", 129), ("YouTube", 101), (L("action.reason.custom").prefix(1).uppercased() + L("action.reason.custom").dropFirst(), 47)]
        let html = Dashboard.html(.init(counters: model.monitorCounters, domainsOnLists: 413_289, summary: summary, logEnabled: true, version: model.appVersion))
        snapshot(html, "dashboard", into: dir)
        guard ProcessInfo.processInfo.environment["KIDSAFE_SHOTS_ALERTS"] != nil else { return }
        // 0.11 : la même page avec le choix du compte, celui de Lou affiché.
        let mine = Monitor.summarize(entries.filter { $0.host.contains("ads") || $0.host.contains("casino") }, index: nil, now: now)
        var lou = Monitor.summarize(entries.filter { !$0.host.contains("ads") && !$0.host.contains("casino") }, index: nil, now: now)
        lou.perCategory = [(L("category.adult"), 21), ("TikTok", 129), ("YouTube", 101)]
        let scoped = Dashboard.html(.init(counters: model.monitorCounters, domainsOnLists: 413_289, summary: summary, logEnabled: true,
                                          version: model.appVersion, accounts: [("Camille Martin", mine), ("Lou", lou)]))
        snapshot(scoped, "dashboard-accounts", click: "document.querySelectorAll('.sc')[2].click()", into: dir)
        // La même page en thème sombre : pour relire les contrastes sans attendre un Mac réglé en sombre.
        snapshot(scoped, "dashboard-accounts-dark", click: "document.querySelectorAll('.sc')[2].click()", dark: true, into: dir)
    }

    private func snapshot(_ html: String, _ name: String, click: String? = nil, dark: Bool = false, into dir: URL) {
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 900))
        web.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = web
        w.orderFrontRegardless()
        web.loadHTMLString(html, baseURL: nil)
        let end = Date().addingTimeInterval(5)
        while web.isLoading && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        if let click {
            web.evaluateJavaScript(click, completionHandler: nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        var done = false
        web.takeSnapshot(with: nil) { image, _ in
            if let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
            }
            done = true
        }
        while !done && Date() < end.addingTimeInterval(5) { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        w.orderOut(nil)
    }
}

/// Le menu de la barre de menus, avec le fond arrondi d'une fenêtre de menu.
private struct MenuShot: View {
    var body: some View {
        MenuView()
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
    }
}

/// Contenu d'un onglet des réglages, dans le cadre de la fenêtre.
private struct TabShot<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// Fenêtre sans bordure qui peut devenir active (couleurs des contrôles comme à l'écran).
private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    // Les contrôles AppKit se dessinent en couleur seulement dans une fenêtre active.
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    // Reste hors de l'écran (macOS ramène sinon une fenêtre à barre de titre sur l'écran).
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
