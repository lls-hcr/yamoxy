import KidSafeCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    /// Onglet affiché ; gardé par la fenêtre, pour rester sur le même onglet après un changement de langue.
    @ObservedObject var selection: TabChoice
    /// Captures du guide : section de l'onglet Général à faire défiler en haut.
    var generalScrollTarget: String? = nil

    /// Onglets affichés. Général et Avancé valent pour tout le Mac : ils n'apparaissent pas dans la vue d'un compte.
    /// La barre est dessinée ici, et non par TabView : celle de TabView garde sa largeur quand le nombre
    /// d'onglets change, et tronque alors leurs titres (« Lis… », « Gén… »).
    private var tabs: [(tag: Int, title: String)] {
        var all = [(0, L("app.tab.lists")), (1, L("app.tab.social")), (2, L("app.tab.domains"))]
        if model.editingAccount == nil { all += [(3, L("app.tab.general")), (4, L("adv.tab"))] }
        return all.map { (tag: $0.0, title: $0.1) }
    }

    @ViewBuilder private var tabContent: some View {
        switch model.editingAccount == nil ? selection.tab : min(selection.tab, 2) {
        case 1: SocialTab()
        case 2: DomainsTab()
        case 3: GeneralTab(scrollTarget: generalScrollTarget)
        case 4: AdvancedTab()
        default: ListsTab()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.isLocked { LockBanner() }
            if model.canScopeSettings { ScopeBar() }
            VStack(spacing: 8) {
                Picker("", selection: $selection.tab) {
                    ForEach(tabs, id: \.tag) { Text($0.title).tag($0.tag) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("settings.tabs")
                .id(tabs.count)
                GroupBox {
                    tabContent.padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .padding()
            MenuBarHint()
        }
        .frame(width: 640, height: 590)
        .navigationTitle(L("app.settings"))
        .onChange(of: model.editingAccount) { _, account in
            if account != nil, selection.tab > 2 { selection.tab = 0 }
        }
    }
}

/// Choix des réglages affichés, toujours visible en haut de la fenêtre : ceux du Mac, ou ceux d'un compte.
/// Un compte suit les réglages du Mac jusqu'à ce qu'on en modifie un dans sa vue : ils deviennent alors les siens.
struct ScopeBar: View {
    @EnvironmentObject var model: AppModel

    private var choice: Binding<String> {
        Binding(get: { model.editingAccount ?? "" }, set: { model.selectEditingAccount($0.isEmpty ? nil : $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Quelques comptes : des onglets, tous visibles. Davantage : un menu.
            if model.scopedAccounts.count <= 4 {
                Picker("", selection: choice) { entries }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("scope.label")
            } else {
                Picker(L("scope.label"), selection: choice) { entries }.accessibilityIdentifier("scope.label").fixedSize()
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let name = model.editingOwnRules {
                    Button(L("scope.remove")) { model.removeOwnRules(name) }.accessibilityIdentifier("scope.remove").controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 10)
    }

    private var note: String {
        guard let name = model.editingAccount else { return L("scope.mac.note") }
        return L(model.editingOwnRules == nil ? "scope.follows" : "scope.own", model.fullName(ofAccount: name))
    }

    @ViewBuilder private var entries: some View {
        Text(L("scope.mac")).tag("")
        ForEach(model.scopedAccounts) { Text($0.fullName).tag($0.name) }
    }
}

/// Onglet affiché (choisi par les captures du guide ; sinon le premier).
final class TabChoice: ObservableObject {
    @Published var tab: Int
    init(_ tab: Int) { self.tab = tab }
}

/// Rappelle où se trouve KidSafe : l'app vit dans la barre de menus.
struct MenuBarHint: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: GeckoShape.symbol(active: model.isProtected, size: 14)).renderingMode(.template)
            Text(model.isProtected ? L("app.status.protected")
                 : model.accountUnfiltered ? L("account.unfiltered.title") : L("app.status.notProtected")).fontWeight(.semibold)
            Text("·")
            Text(L("app.hint.menuBar"))
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.bottom, 10)
    }
}

struct LockBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack {
            Image(systemName: "lock.fill")
            Text(L("app.lock.banner")).font(.callout)
            Spacer()
            Button(L("app.lock.unlock")) { _ = model.requireUnlock() }.accessibilityIdentifier("app.lock.unlock")
        }
        .padding(10)
        .background(Color.orange.opacity(0.15))
    }
}

// MARK: - Listes

struct ListsTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("app.lists.help")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                // Titres de thème en simples lignes : un en-tête de Section resterait collé en haut en défilant.
                ForEach(ListGroup.allCases, id: \.self) { group in
                    let lists = model.catalog.categories.filter { $0.custom != true && $0.group == group }
                    if !lists.isEmpty {
                        Section {
                            GroupTitle(text: group.title)
                            ForEach(lists, id: \.id) { CategoryToggle(category: $0, compact: false) }
                        }
                    }
                }
                let custom = model.catalog.categories.filter { $0.custom == true }
                Section {
                    GroupTitle(text: L("app.lists.custom"))
                    if custom.isEmpty { Text(L("app.lists.noCustom")).foregroundStyle(.secondary) }
                    ForEach(custom, id: \.id) { CategoryToggle(category: $0, compact: false) }
                }
            }
            .disabled(model.catalog.strictMode)
            // « Ajouter une liste » et la mise à jour valent pour tout le Mac : pas dans la vue d'un compte.
            if model.editingAccount == nil {
            HStack {
                AddListMenu()
                Spacer()
                if model.isApplying {
                    ProgressView().controlSize(.small)
                    Text(L("lists.updating")).font(.caption).foregroundStyle(.secondary)
                } else if let line = model.listsSummaryLine {
                    Text(verbatim: line.text).font(.caption).foregroundStyle(line.failed ? Color.orange : Color.secondary)
                        .multilineTextAlignment(.trailing)
                }
                Button(L("app.updateNow")) { model.refreshListsManually() }.accessibilityIdentifier("app.updateNow")
                    .disabled(model.isApplying || !model.engineReady || !model.catalog.filteringEnabled)
            }
            }
            TabFooter(scope: .lists)
        }
    }
}

/// Titre d'un thème dans l'onglet Listes (défile avec les listes).
struct GroupTitle: View {
    var text: String
    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.top, 8)
    }
}

/// Bouton « Réglages par défaut… » en bas d'un onglet.
struct ResetDefaultsButton: View {
    @EnvironmentObject var model: AppModel
    var scope: AppModel.DefaultsScope
    var body: some View {
        Button(L("reset.button")) { model.resetToDefaults(scope) }.accessibilityIdentifier("reset.button")
            .help(L("reset.\(scope.rawValue).message"))
    }
}

/// Bas d'onglet, toujours visible (sans défilement) : message d'erreur à gauche, « Réglages par défaut… » à droite.
struct TabFooter: View {
    @EnvironmentObject var model: AppModel
    var scope: AppModel.DefaultsScope
    var body: some View {
        // Dans la vue d'un compte, « Reprendre les réglages du Mac » (en haut) tient lieu de retour en arrière.
        HStack { ErrorLine(); Spacer(); if model.editingAccount == nil { ResetDefaultsButton(scope: scope) } }
    }
}

struct ErrorLine: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let err = model.lastError {
            Text(err).font(.caption).foregroundStyle(.red).textSelection(.enabled)
        }
    }
}

// MARK: - Réseaux sociaux

struct SocialTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("app.social.help")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(SocialService.all) { ServiceRow(service: $0) }
            }
            Text(L("app.social.note")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TabFooter(scope: .social)
        }
    }
}

struct ServiceRow: View {
    @EnvironmentObject var model: AppModel
    var service: SocialService

    var body: some View {
        let policy = model.catalog.policy(for: service.id)
        let blockedNow = policy.isBlocked(at: model.now)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: service.symbol).frame(width: 20)
                Text(service.name).font(.body.weight(.medium))
                if policy.mode != .allowed {
                    Text(blockedNow ? L("app.social.blockedNow") : L("app.social.allowedNow"))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(blockedNow ? Color.red.opacity(0.18) : Color.green.opacity(0.18)))
                }
                Spacer()
                Picker("", selection: Binding(get: { policy.mode }, set: { model.setServiceMode(service.id, $0) })) {
                    ForEach(ServicePolicy.Mode.allCases, id: \.self) { Text(L("app.social.mode." + $0.rawValue)).tag($0) }
                }
                .labelsHidden()
                .frame(width: 250)
            }
            if policy.mode == .blockedDuring || policy.mode == .allowedOnlyDuring {
                ForEach(Array(policy.windows.enumerated()), id: \.offset) { index, window in
                    WindowEditor(window: window,
                                 onChange: { new in model.updateWindows(service.id) { if index < $0.count { $0[index] = new } } },
                                 onRemove: { model.updateWindows(service.id) { if index < $0.count { $0.remove(at: index) } } })
                }
                Button {
                    model.updateWindows(service.id) { $0.append(ServicePolicy.defaultWindow(for: policy.mode)) }
                } label: { Label(L("app.social.addWindow"), systemImage: "plus") }
                .buttonStyle(.borderless).font(.caption)
                .padding(.leading, 28)
            }
        }
        .padding(.vertical, 3)
    }
}

/// Une plage : jours de la semaine + heure de début et de fin.
struct WindowEditor: View {
    var window: TimeWindow
    var onChange: (TimeWindow) -> Void
    var onRemove: () -> Void

    /// Initiales des jours, lundi d'abord, dans la langue de l'app.
    private var dayLetters: [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: Localization.currentLanguage)
        let s = cal.veryShortStandaloneWeekdaySymbols   // dimanche d'abord
        return Array(s[1...]) + [s[0]]
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(1...7, id: \.self) { day in
                    let on = window.days.contains(day)
                    Button(dayLetters[day - 1]) {
                        var w = window
                        if on { w.days.removeAll { $0 == day } } else { w.days.append(day); w.days.sort() }
                        onChange(w)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
                    .foregroundStyle(on ? .white : .primary)
                    .font(.caption.weight(.semibold))
                }
            }
            Text(L("app.social.from"))
            TimeField(minutes: window.start) { var w = window; w.start = $0; onChange(w) }
            Text(L("app.social.to"))
            TimeField(minutes: window.end) { var w = window; w.end = $0; onChange(w) }
            if window.end <= window.start, window.end != window.start {
                Text(L("app.social.nextDay")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: onRemove) { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
        }
        .padding(.leading, 28)
        .font(.callout)
    }
}

struct TimeField: View {
    var minutes: Int
    var onChange: (Int) -> Void

    var body: some View {
        DatePicker("", selection: Binding(get: { date(minutes) }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            onChange((c.hour ?? 0) * 60 + (c.minute ?? 0))
        }), displayedComponents: .hourAndMinute)
        .labelsHidden()
        .datePickerStyle(.stepperField)
        .frame(width: 80)
    }

    private func date(_ m: Int) -> Date {
        Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
    }
}

// MARK: - Domaines

struct DomainsTab: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var blockEntry = TextEntry()
    @StateObject private var allowEntry = TextEntry()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Vue d'un compte : son mode strict se règle ici (pour le Mac, il est dans Général).
            if model.editingAccount != nil {
                Toggle(L("app.general.strict"), isOn: Binding(get: { model.catalog.strictMode }, set: { model.setStrictMode($0) })).accessibilityIdentifier("app.general.strict")
                Text(L("app.general.strictHelp")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 16) {
                DomainColumn(title: L("app.domains.blocked"), help: L("app.domains.blockedHelp"), symbol: "hand.raised.fill",
                             tint: .red, testID: "domains.blocked", entry: blockEntry, domains: model.catalog.blockedDomains,
                             add: model.addBlocked, remove: model.removeBlocked)
                DomainColumn(title: L("app.tab.allow"), help: L("app.allow.help"), symbol: "checkmark.seal.fill",
                             tint: .green, testID: "domains.allowed", entry: allowEntry, domains: model.catalog.allowlist,
                             add: model.addAllowed, remove: model.removeAllowed)
            }
            TabFooter(scope: .domains)
        }
    }
}

struct DomainColumn: View {
    var title: String
    var help: String
    var symbol: String
    var tint: Color
    /// Préfixe des identifiants invisibles de la colonne, pour les essais automatiques.
    var testID: String
    @ObservedObject var entry: TextEntry
    var domains: [String]
    var add: (String) -> Bool
    var remove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.headline).foregroundStyle(tint)
            Text(help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField(L("app.allow.placeholder"), text: $entry.text).accessibilityIdentifier(testID + ".field").onSubmit(submit)
                Button(L("app.add"), action: submit).accessibilityIdentifier(testID + ".add").disabled(entry.text.isEmpty)
            }
            List {
                if domains.isEmpty { Text(L("app.domains.empty")).foregroundStyle(.secondary) }
                ForEach(domains, id: \.self) { d in
                    HStack {
                        Text(d)
                        Spacer()
                        Button { remove(d) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                            .accessibilityIdentifier(testID + ".remove." + d)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func submit() {
        if add(entry.text) { entry.text = "" }
    }
}

// MARK: - Général

/// Réglage du message « site bloqué » (aussi capturé seul pour le guide).
struct BlockMessageSetting: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        // Avec le service, le journal des blocages n'est plus lisible par les comptes : pas de message par site.
        if !model.viaService {
            Toggle(L("app.general.notify"), isOn: Binding(get: { model.catalog.notifyBlocked }, set: { model.setNotifyBlocked($0) })).accessibilityIdentifier("app.general.notify")
            Text(L("app.general.notifyHelp")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Protection contre les contournements (Réglages → Général) ; aussi capturée pour le guide.
struct ProtectionSettings: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Section(L("protect.section")) {
            if model.viaService {
                // Le filtrage ne dépend plus de l'app ouverte : il démarre avec le Mac, pour tous les comptes.
                Label(L("service.active"), systemImage: "checkmark.shield")
                Text(L("service.activeHelp")).font(.caption).foregroundStyle(.secondary)
                // Les comptes de ce Mac, tous protégés par le service.
                // Sur toute la largeur : nom, rôle et case « Filtré » tiennent sur une ligne.
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("setup.accounts.mac"))
                    AccountsList(editable: true).padding(.leading, 4)
                }
                Text(L("setup.account.filtered.help")).font(.caption).foregroundStyle(.secondary)
            } else {
                Toggle(L("protect.blockWhenClosed"), isOn: Binding(get: { model.catalog.keepsProxyWhenClosed },
                                                                   set: { model.setBlockWhenClosed($0) })).accessibilityIdentifier("protect.blockWhenClosed")
                    .disabled(!model.hasPassword)
                Text(L(model.hasPassword ? "protect.blockWhenClosedHelp" : "protect.needsPassword"))
                    .font(.caption).foregroundStyle(.secondary)
                if model.canOfferService {
                    HStack {
                        Button(L(model.singleAccount ? "service.offer.menu.single" : "service.offer.menu")) { model.showServiceSetup() }.accessibilityIdentifier("service.offer.menu")
                        if model.serviceInstallBusy { ProgressView().controlSize(.small) }
                    }
                    Text(model.serviceInstallNote ?? L("service.offer.help")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.firefoxInstalled || model.firefoxLocked {
                LabeledContent("Firefox") {
                    HStack {
                        if model.firefoxBusy { ProgressView().controlSize(.small) }
                        Text(L(model.firefoxLocked ? "firefox.locked" : "firefox.unlocked"))
                            .foregroundStyle(model.firefoxLocked ? Color.secondary : Color.orange)
                        Button(L(model.firefoxLocked ? "firefox.unlock" : "firefox.lock")) { model.setFirefoxLock(!model.firefoxLocked) }.accessibilityIdentifier("firefox.lock")
                            .disabled(model.firefoxBusy)
                    }
                }
                Text(L("firefox.help")).font(.caption).foregroundStyle(.secondary)
            }
            Text(L("protect.limitsNote")).font(.caption).foregroundStyle(.secondary)
        }
        .id("protection")
    }
}

struct GeneralTab: View {
    @EnvironmentObject var model: AppModel
    var scrollTarget: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            ScrollViewReader { proxy in
                form.onAppear {
                    guard let scrollTarget else { return }
                    // Après la mise en page du formulaire, sinon le défilement est ignoré.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { proxy.scrollTo(scrollTarget, anchor: .top) }
                }
            }
            TabFooter(scope: .general)
        }
    }

    private var form: some View {
        Form {
            Section(L("app.general.protection")) {
                Toggle(L("app.menu.filtering"), isOn: Binding(get: { model.catalog.filteringEnabled }, set: { model.setFiltering($0) })).accessibilityIdentifier("app.menu.filtering")
                Toggle(L("app.general.strict"), isOn: Binding(get: { model.catalog.strictMode }, set: { model.setStrictMode($0) })).accessibilityIdentifier("app.general.strict")
                Text(L("app.general.strictHelp")).font(.caption).foregroundStyle(.secondary)
                Toggle(L("app.login.toggle"), isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })).accessibilityIdentifier("app.login.toggle")
                Text(L(model.viaService ? "service.login.help" : "app.login.help")).font(.caption).foregroundStyle(.secondary)
                BlockMessageSetting()
                if model.loginItemStatus == .requiresApproval {
                    Problem(text: L("app.login.approvalMessage", LoginItemsPane.name))
                }
                Picker(L("app.general.refresh"), selection: Binding(get: { model.catalog.refreshHours }, set: { model.setRefreshHours($0) })) {
                    ForEach(Catalog.refreshChoices, id: \.self) { Text(L("app.refresh.\($0)")).tag($0) }
                }.accessibilityIdentifier("app.general.refresh")
                if let date = model.status.lastApplied {
                    LabeledContent(L("app.general.lastUpdate")) { Text(formatDate(date, date: .abbreviated, time: .shortened)) }
                }
            }
            Section(L("app.password.section")) {
                Text(L("app.password.help")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(model.hasPassword ? L("app.password.change") : L("app.password.set")) { model.setPassword() }.accessibilityIdentifier("app.password.set")
                    if model.hasPassword { Button(L("app.password.remove")) { model.removePassword() }.accessibilityIdentifier("app.password.remove") }
                }
                // Avec le service (tous les comptes protégés) : le mot de passe peut ne viser que les comptes standard.
                if model.viaService, model.hasPassword {
                    Toggle(L("app.password.adminsUnlocked"),
                           isOn: Binding(get: { model.adminsUnlocked }, set: { model.setAdminsUnlocked($0) })).accessibilityIdentifier("app.password.adminsUnlocked")
                    Text(L("app.password.adminsUnlocked.help")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .id("password")
            ProtectionSettings()
            Section(L("app.general.proxy")) {
                LabeledContent(L("app.general.privoxy")) {
                    Text(model.confDir?.path ?? L("app.general.notFound")).textSelection(.enabled)
                }
                // verbatim : sinon SwiftUI formate le port selon la langue (« 8'128 » en Suisse).
                LabeledContent(L("app.general.address")) { Text(verbatim: model.endpoint.map { "\($0.host):\($0.port)" } ?? "—") }
                LabeledContent(L("app.general.running")) { Text(model.privoxyRunning ? L("app.yes") : L("app.no")) }
                LabeledContent(L("app.general.systemProxy")) { Text(model.systemProxyOK ? L("app.yes") : L("app.no")) }
                HStack {
                    Button(L("app.proxy.configure")) { model.configureSystemProxy(true) }.accessibilityIdentifier("app.proxy.configure")
                    Button(L("app.proxy.remove")) { model.configureSystemProxy(false) }.accessibilityIdentifier("app.proxy.remove")
                    Button(L("app.general.check")) { model.checkSystemProxy() }.accessibilityIdentifier("app.general.check")
                }
                .disabled(!model.engineReady || model.proxyBusy)
                if let s = model.proxyActionStatus { ProxyActionStatusLine(status: s) }
            }
            Section(L("updates.section")) {
                LabeledContent(L("updates.current")) { Text(model.appVersion) }
                Text(.init(L("app.nameOrigin"))).font(.caption).foregroundStyle(.secondary)
                if model.canCheckUpdates {
                    Toggle(L("updates.auto"), isOn: $model.autoUpdateCheck).accessibilityIdentifier("updates.auto")
                    Toggle(L("autoupdate.toggle"), isOn: $model.autoInstallUpdates).accessibilityIdentifier("autoupdate.toggle")
                        .disabled(!model.autoUpdateCheck || !model.canAutoInstall)
                    if !model.canAutoInstall {
                        Text(L("autoupdate.cannot")).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(L("updates.checkNow")) { model.checkForUpdates() }.accessibilityIdentifier("updates.checkNow").disabled(model.isCheckingUpdates)
                        if model.isCheckingUpdates { ProgressView().controlSize(.small) }
                        Spacer()
                        if let d = model.lastUpdateCheck {
                            Text(L("updates.lastCheck", formatDate(d, date: .abbreviated, time: .shortened)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if model.isInstallingUpdate {
                        HStack { ProgressView().controlSize(.small); Text(L("autoupdate.installing")) }
                    } else if let u = model.availableUpdate {
                        Button { model.offerUpdate(u) } label: { Label(L("updates.menuAvailable", u.version), systemImage: "sparkles") }
                    }
                }
            }
            Section(L("app.uninstall.section")) {
                Text(L("app.uninstall.help")).font(.caption).foregroundStyle(.secondary)
                Button(role: .destructive) { model.uninstall() } label: { Label(L("app.uninstall.button"), systemImage: "trash") }.accessibilityIdentifier("app.uninstall.button")
            }
            Section(L("app.general.language")) {
                Picker(L("app.general.language"), selection: $model.language) {
                    Text(L("app.general.langSystem")).tag(AppModel.Language.system)
                    Text("Français").tag(AppModel.Language.fr)
                    Text("English").tag(AppModel.Language.en)
                }.accessibilityIdentifier("app.general.language")
                .labelsHidden()
            }
            .id("language")
            if model.donateURL != nil {
                Section(L("app.donate.section")) {
                    Text(L("app.donate.help")).font(.caption).foregroundStyle(.secondary)
                    Button { model.donate() } label: { Label(L("app.donate"), systemImage: "heart.fill") }
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(ColorSwitchStyle())
    }
}
