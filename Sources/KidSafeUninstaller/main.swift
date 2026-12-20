import AppKit
import KidSafeCore

// « Désinstaller Yamoxy » (fourni dans le .dmg) : remet le Mac dans son état d'origine,
// même si l'app a déjà été supprimée ou ne s'ouvre plus. Retire aussi ce qu'a laissé KidSafe (ancien nom).

/// `--yes` (tests, scripts) : pas de confirmation ni de message final. Le mot de passe parent reste exigé.
let assumeYes = CommandLine.arguments.contains("--yes")
let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.activate(ignoringOtherApps: true)

func show(_ title: String, _ message: String, buttons: [String], style: NSAlert.Style = .informational,
          field: NSTextField? = nil) -> NSApplication.ModalResponse {
    let a = NSAlert()
    a.alertStyle = style
    a.messageText = title
    a.informativeText = message
    buttons.forEach { a.addButton(withTitle: $0) }
    if let field { field.frame = NSRect(x: 0, y: 0, width: 260, height: 24); a.accessoryView = field; a.window.initialFirstResponder = field }
    app.activate(ignoringOtherApps: true)
    return a.runModal()
}

// 1. Confirmation.
guard assumeYes || show(L("app.uninstall.title"), L("uninstaller.message"), buttons: [L("app.uninstall.ok"), L("app.cancel")],
           style: .warning) == .alertFirstButtonReturn else { exit(0) }

// 2. Mot de passe parent, s'il y en a un : sans lui, un enfant pourrait tout désinstaller.
/// Vrai une fois qu'un administrateur du Mac s'est authentifié à la place du mot de passe parent oublié.
var adminOverride = false
/// Dernier mot de passe parent accepté : essayé tel quel auprès du service, pour ne pas le redemander.
var typedPassword: String?

/// Demande le mot de passe parent (trois essais). « Mot de passe oublié » : un administrateur du Mac suffit.
@MainActor func askParentPassword(_ verify: (String) -> Bool) {
    var ok = false
    for _ in 0..<3 {
        let field = NSSecureTextField(string: "")
        let answer = show(L("app.lock.title"), L("uninstaller.password"),
                          buttons: [L("app.uninstall.ok"), L("app.cancel"), L("app.lock.forgot")], field: field)
        if answer == .alertThirdButtonReturn {
            // Mot de passe oublié : le mot de passe d'un administrateur du Mac (fenêtre de macOS) suffit.
            if let err = AdminShell.run([["/usr/bin/true"]], prompt: L("uninstaller.forgotPrompt")) {
                if !AdminShell.isCancel(err) { _ = show(L("app.lock.title"), L("app.lock.forgotFailed"), buttons: ["OK"], style: .warning) }
                continue
            }
            adminOverride = true
            ok = true; break
        }
        guard answer == .alertFirstButtonReturn else { exit(0) }
        if verify(field.stringValue) { typedPassword = field.stringValue; ok = true; break }
        NSSound.beep()
    }
    guard ok else {
        _ = show(L("app.lock.title"), L("uninstaller.badPassword"), buttons: ["OK"], style: .critical)
        exit(1)
    }
}

let paths = KidSafePaths.user
if let hash = (try? Catalog.load(from: paths.catalogFile))?.parentPassword {
    askParentPassword { hash.verify($0) }
}

// 2 bis. Service système (0.10) : il filtre tout le Mac et garde son propre mot de passe parent, qu'il vérifie
// lui-même. S'il ne répond pas (app supprimée…), c'est l'authentification d'un administrateur qui protège.
let service = ServiceClient()
let serviceStatus = try? service.send(.status, timeout: 4).get()
var serviceUnlocked = false
if let status = serviceStatus, !adminOverride {
    func unlock(_ password: String) -> Bool {
        (try? service.send(.unlock(password: password), timeout: 8).get())?.canModify == true
    }
    if status.canModify || !status.hasPassword {
        serviceUnlocked = true
    } else if let typedPassword, unlock(typedPassword) {
        serviceUnlocked = true
    } else {
        askParentPassword(unlock)
        serviceUnlocked = !adminOverride
    }
}

// 3. Quitter Yamoxy s'il tourne (le nettoyage ci-dessous retire le proxy et arrête Privoxy dans tous les cas).
for running in NSRunningApplication.runningApplications(withBundleIdentifier: KidSafeUninstaller.bundleID) {
    running.terminate()
    let end = Date().addingTimeInterval(10)
    while !running.isTerminated && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
    if !running.isTerminated { running.forceTerminate() }
}

// 4. Nettoyage (proxy de Yamoxy, Privoxy intégré, réglages).
// Port de Yamoxy : celui de sa config (il a pu être changé dans l'onglet Avancé), et le port par défaut.
let bundledConfig = BundledPrivoxy.installDir(supportDir: paths.supportDir).appendingPathComponent("config")
var endpoints = [SystemStatus.Endpoint(host: "127.0.0.1", port: BundledPrivoxy.port)]
if FileManager.default.fileExists(atPath: bundledConfig.path) {
    let e = SystemStatus.listenAddress(configFile: bundledConfig)
    if !endpoints.contains(e) { endpoints.append(e) }
}
if let ext = PrivoxyInstaller.detectExternal() { endpoints.append(SystemStatus.listenAddress(configFile: ext.configFile)) }

// Service système : d'abord par le service lui-même (il retire le proxy du Mac avant d'arrêter son Privoxy,
// internet n'est jamais coupé). Il refuse à un compte non administrateur ou verrouillé.
var serviceClean = false
if serviceStatus != nil, serviceUnlocked,
   case .success(let reply) = service.send(.uninstall, timeout: 30), reply.error == nil {
    serviceClean = true
}
// Sinon, ou s'il reste quelque chose : en administrateur. Le service est arrêté en premier, pour qu'il ne
// remette pas le proxy ; l'adresse de son Privoxy est lue avant que son dossier ne disparaisse.
if let e = ServiceRemoval.endpoint(), !endpoints.contains(e) { endpoints.append(e) }
if !serviceClean, serviceStatus != nil || ServiceRemoval.present(), let commands = ServiceRemoval.rootCommands() {
    if let err = AdminShell.run(commands, prompt: L("uninstaller.servicePrompt")) {
        _ = show(L("app.uninstall.title"), L("uninstaller.serviceFailed", AdminShell.isCancel(err) ? "" : err), buttons: ["OK"], style: .critical)
        exit(1)
    }
}
if let err = KidSafeUninstaller.perform(paths: paths, endpoints: endpoints, adminPrompt: L("app.proxy.adminPromptOff")) {
    _ = show(L("app.uninstall.title"), L("app.uninstall.proxyFailed", err), buttons: ["OK"], style: .critical)
    exit(1)
}

// Règle Firefox installée par Yamoxy (macOS demande le mot de passe administrateur).
if FirefoxPolicy.isInstalled { _ = FirefoxPolicy.remove(prompt: L("firefox.adminPromptOff")) }

// 5. L'app à la corbeille (sauf la copie du .dmg, en lecture seule), sous son nom actuel ou l'ancien (KidSafe) :
// seulement si c'est bien elle (même identifiant).
var apps = Set(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: KidSafeUninstaller.bundleID).map(\.standardizedFileURL))
for dir in ["/Applications", NSHomeDirectory() + "/Applications", NSHomeDirectory() + "/Desktop"] {
    for name in ["Yamoxy.app", "KidSafe.app"] {
        let candidate = URL(fileURLWithPath: dir + "/" + name)
        if Bundle(url: candidate)?.bundleIdentifier == KidSafeUninstaller.bundleID { apps.insert(candidate.standardizedFileURL) }
    }
}
let toTrash = apps.filter { !$0.path.hasPrefix("/Volumes/") && !$0.path.contains("/.Trash/") }

// Service système : le désinscrire de macOS (sinon il resterait dans « Ouverture » des Réglages Système et
// repartirait au prochain démarrage). Seule l'app qui le contient peut le faire : on la lance le temps de
// cette commande, avant de la mettre à la corbeille.
if serviceStatus != nil || serviceClean {
    for candidate in ServiceRemoval.appsWithService(among: Array(apps)) {
        let p = Process()
        p.executableURL = candidate.appendingPathComponent("Contents/MacOS/\(Brand.name)")
        p.environment = ProcessInfo.processInfo.environment.merging(["KIDSAFE_SERVICE_CMD": "unregister"]) { _, new in new }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { continue }
        let end = Date().addingTimeInterval(15)
        while p.isRunning && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        if p.isRunning { p.terminate() } else { break }
    }
    // L'app lancée pour cette commande a recréé son dossier de réglages : on le retire de nouveau.
    KidSafeUninstaller.removeSettings(paths: paths)
}
if !toTrash.isEmpty {
    var done = false
    NSWorkspace.shared.recycle(Array(toTrash)) { _, _ in done = true }
    let end = Date().addingTimeInterval(10)
    while !done && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
}

if !assumeYes { _ = show(L("uninstaller.doneTitle"), L("uninstaller.done"), buttons: ["OK"]) }
print("Yamoxy désinstallé. Mis à la corbeille : \(toTrash.map(\.path).joined(separator: ", "))")
exit(0)
