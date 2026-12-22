import Foundation
import Security

/// Détecte que l'app a été remplacée sur le disque pendant qu'elle tourne (mise à jour faite depuis un autre
/// compte du Mac : chaque session garde sinon l'ancienne version en mémoire jusqu'à sa relance).
///
/// Une version différente doit être vue deux fois de suite, à l'identique, avant de relancer : pendant une
/// mise à jour, l'app est copiée fichier par fichier et son Info.plist peut exister avant le reste.
public struct AppVersionWatch: Sendable, Equatable {
    /// Version en mémoire (« version|build »), lue au lancement.
    public let running: String
    private var candidate: String?

    public init(running: String) { self.running = running }

    /// Une autre version vient d'être vue sur le disque, une seule fois : il faut un second relevé identique
    /// pour agir (l'app peut être en cours de copie).
    public var pending: Bool { candidate != nil }

    /// À appeler régulièrement avec la version lue sur le disque. Vrai quand il faut relancer l'app.
    public mutating func observe(disk: String?) -> Bool {
        guard let disk, disk != running else { candidate = nil; return false }
        if candidate == disk { return true }
        candidate = disk
        return false
    }

    /// « version|build » de l'app, relue dans son Info.plist sur le disque (sans le cache de `Bundle`).
    /// nil si l'app a disparu ou est en cours de remplacement.
    public static func diskVersion(of app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = dict["CFBundleShortVersionString"] as? String else { return nil }
        return identity(version: version, build: dict["CFBundleVersion"] as? String)
    }

    public static func identity(version: String, build: String?) -> String { "\(version)|\(build ?? "")" }

    /// Comme `diskVersion`, plus le numéro de fichier de l'Info.plist : il change dès que l'app est remplacée,
    /// même par une copie de la même version (réinstallation). Sans lui, le service resterait sur l'ancienne
    /// copie en mémoire, à laquelle macOS ne laisse plus parler la nouvelle app.
    public static func diskIdentity(of app: URL) -> String? {
        guard let version = diskVersion(of: app) else { return nil }
        return "\(version)|\(fileNumber(of: app))"
    }

    /// Identité de l'app en mémoire, à relever au lancement : sa version, et l'Info.plist tel qu'il est alors sur le disque.
    public static func launchIdentity(of app: URL, version: String, build: String?) -> String {
        "\(identity(version: version, build: build))|\(fileNumber(of: app))"
    }

    private static func fileNumber(of app: URL) -> UInt64 {
        let plist = app.appendingPathComponent("Contents/Info.plist").path
        return ((try? FileManager.default.attributesOfItem(atPath: plist))?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }

    /// L'app sur le disque est-elle complète et signée par la même équipe que celle qui tournait au lancement ?
    /// `expectedTeam` nil (version de développement non signée) : seule la présence de l'exécutable compte.
    public static func isLaunchable(_ app: URL, expectedTeam: String?) -> Bool {
        guard let expectedTeam else {
            let name = app.deletingPathExtension().lastPathComponent
            return FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\(name)").path)
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
        else { return false }
        return AppUpdater.teamID(of: app) == expectedTeam
    }

    /// Lance, détaché de l'app, une commande qui attend la fin du processus `pid` puis rouvre l'app.
    /// `env` : variables KIDSAFE_* à transmettre (tests).
    public static func scheduleRelaunch(app: URL, pid: Int32, env: [String: String] = [:]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "/usr/bin/nohup /bin/sh -c \(AppUpdater.shellQuote(relaunchCommand(app: app, pid: pid, env: env))) >/dev/null 2>&1 &"]
        try p.run()
        p.waitUntilExit()
    }

    static func relaunchCommand(app: URL, pid: Int32, env: [String: String]) -> String {
        let envArgs = env.sorted { $0.key < $1.key }.map { "--env " + AppUpdater.shellQuote("\($0.key)=\($0.value)") + " " }.joined()
        return "i=0; while kill -0 \(pid) 2>/dev/null && [ $i -lt 60 ]; do sleep 0.5; i=$((i+1)); done; "
            + "/usr/bin/open \(envArgs)\(AppUpdater.shellQuote(app.path))"
    }
}

/// L'app a été supprimée sans passer par « Désinstaller Yamoxy… » (corbeille, `brew uninstall`). Le service
/// tourne encore, mais macOS ne pourra plus le démarrer au prochain redémarrage du Mac, alors que le proxy
/// du Mac pointerait toujours vers lui : plus d'internet dans les navigateurs. Le service se met donc en veille
/// de lui-même, une fois l'absence confirmée par plusieurs relevés de suite (une mise à jour remplace l'app
/// sans la faire disparaître plus d'un instant). Si le Mac s'éteint avant, le service retire le proxy en s'arrêtant.
public struct AppPresenceWatch: Sendable, Equatable {
    /// Nombre de relevés « absente » de suite avant de conclure.
    public let needed: Int
    private var misses = 0

    public init(needed: Int = 4) { self.needed = max(1, needed) }

    /// À appeler régulièrement. Vrai quand l'app est absente depuis `needed` relevés de suite.
    public mutating func observe(present: Bool) -> Bool {
        guard !present else { misses = 0; return false }
        misses += 1
        return misses >= needed
    }

    /// L'app est-elle dans une corbeille (celle d'un compte, ou celle d'un autre disque) ? Après un redémarrage
    /// du Mac, macOS retrouve l'app là où elle a été déplacée et lance le service depuis la corbeille.
    public static func isInTrash(_ app: URL) -> Bool {
        app.standardizedFileURL.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// Installée : présente, et pas à la corbeille.
    public static func isInstalled(_ app: URL) -> Bool { isPresent(app) && !isInTrash(app) }

    /// L'app est-elle encore à cet endroit ? Un seul de ses deux repères suffit (remplacement en cours).
    public static func isPresent(_ app: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path)
            || fm.fileExists(atPath: app.appendingPathComponent("Contents/MacOS").path)
    }
}
