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
