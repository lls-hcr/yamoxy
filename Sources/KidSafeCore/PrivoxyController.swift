import Darwin
import Foundation

/// Démarre, arrête et redémarre Privoxy pour l'app.
///
/// - Si un service launchd de l'utilisateur existe (`~/Library/LaunchAgents/*privoxy*.plist`,
///   créé par `brew services start privoxy`), il est utilisé.
/// - Sinon KidSafe lance Privoxy lui-même (`privoxy --no-daemon config`) et l'arrête en quittant.
///   Si l'app plante, Privoxy continue de tourner : la connexion reste disponible.
public final class PrivoxyController: @unchecked Sendable {
    public enum Mode: Equatable, Sendable { case none, launchd(String), child, external }

    public let binary: URL?
    public let configFile: URL
    public let host: String
    public let port: Int
    /// Faux pour le Privoxy intégré : on ne passe jamais par un service Homebrew.
    public let useLaunchAgent: Bool
    public private(set) var mode: Mode = .none
    /// Arguments ajoutés avant le fichier de configuration (ex. `--user nobody` pour le service système).
    public var extraArguments: [String] = []
    /// Service système : Privoxy est lancé dans son propre groupe de processus, pour survivre à une relance du
    /// service (mise à jour, plantage) ; au démarrage, un Privoxy déjà en marche avec notre fichier de
    /// configuration est repris tel quel au lieu d'être relancé. Internet n'est alors jamais coupé.
    public var detached = false
    /// Appelé (hors de tout verrou) quand le Privoxy suivi s'arrête sans que `stop()` l'ait demandé.
    public var onUnexpectedExit: (@Sendable () -> Void)?
    /// Vrai tant que le Privoxy lancé (ou repris) par ce contrôleur tourne.
    public var childIsRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        if let pid = childPID { return kill(pid, 0) == 0 }
        return child?.isRunning ?? false
    }
    /// Vrai si le dernier `start()` a repris un Privoxy déjà en marche.
    public private(set) var adopted = false
    private var child: Process?
    /// Privoxy lancé en mode détaché, ou repris : suivi par son numéro de processus.
    private var childPID: pid_t?
    private var exitWatch: DispatchSourceProcess?
    private var stopping = false
    private let lock = NSLock()

    public init(binary: URL?, configFile: URL, host: String, port: Int, useLaunchAgent: Bool = true) {
        self.binary = binary; self.configFile = configFile; self.host = host; self.port = port
        self.useLaunchAgent = useLaunchAgent
    }

    public var isListening: Bool { Self.isListening(host: host, port: port) }

    private static func appendHandle(_ file: URL) -> FileHandle? {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        return fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil
    }

    /// Démarre Privoxy s'il ne répond pas encore. Renvoie vrai s'il répond.
    @discardableResult
    public func start(timeout: TimeInterval = 8) -> Bool {
        lock.lock(); defer { lock.unlock() }
        adopted = false
        if isListening {
            if detached, childPID == nil, let pid = Self.listenerPID(port: port),
               Self.command(of: pid)?.hasSuffix(" " + configFile.path) == true {
                // Notre Privoxy, resté en marche pendant la relance du service : on le reprend.
                childPID = pid; mode = .child; adopted = true
                watchExit(of: pid)
                return true
            }
            if case .none = mode { mode = (useLaunchAgent ? loadedLabel() : nil).map { .launchd($0) } ?? .external }
            return true
        }
        if useLaunchAgent, let (label, plist) = launchAgent() {
            let target = "gui/\(getuid())/\(label)"
            if run("/bin/launchctl", ["print", target]) == nil {
                _ = run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", plist.path])
            } else {
                _ = run("/bin/launchctl", ["kickstart", target])
            }
            if waitUntil(listening: true, timeout: timeout) { mode = .launchd(label); return true }
        }
        guard let binary, FileManager.default.isExecutableFile(atPath: binary.path) else { return false }
        if detached {
            guard let pid = spawnDetached(binary) else { return false }
            childPID = pid; mode = .child
            watchExit(of: pid)
            return waitUntil(listening: true, timeout: timeout)
        }
        let p = Process()
        p.executableURL = binary
        p.arguments = ["--no-daemon"] + extraArguments + [configFile.path]
        p.currentDirectoryURL = configFile.deletingLastPathComponent()
        p.standardOutput = FileHandle.nullDevice
        // En mode --no-daemon, Privoxy écrit son journal sur la sortie d'erreur : on l'envoie dans
        // log/logfile (ajout en fin de fichier, pour que le journal puisse être vidé pendant l'exécution).
        p.standardError = Self.appendHandle(BlockLog.logFile(confDir: configFile.deletingLastPathComponent())) ?? FileHandle.nullDevice
        do { try p.run() } catch { return false }
        child = p
        mode = .child
        return waitUntil(listening: true, timeout: timeout)
    }

    /// Arrête Privoxy, quelle que soit la façon dont il a été lancé.
    public func stop(timeout: TimeInterval = 5) {
        lock.lock(); defer { lock.unlock() }
        if case .none = mode, isListening { mode = (useLaunchAgent ? loadedLabel() : nil).map { .launchd($0) } ?? .external }
        stopping = true
        defer { stopping = false }
        exitWatch?.cancel(); exitWatch = nil
        switch mode {
        case .child:
            // Pas de waitUntilExit : Privoxy a été lancé depuis un autre fil d'exécution et la
            // notification de fin n'arrive jamais sur celui qui attend (l'app restait bloquée en quittant).
            // On envoie le signal directement, puis on vérifie que le port est libéré.
            if let pid = childPID ?? child?.processIdentifier, pid > 0 {
                // Privoxy n'a rien à sauvegarder : court délai pour un arrêt propre, puis arrêt immédiat.
                kill(pid, SIGTERM)
                if !waitUntil(listening: false, timeout: 0.6) {
                    kill(pid, SIGKILL)
                    _ = waitUntil(listening: false, timeout: timeout)
                }
                if childPID != nil { var status: Int32 = 0; _ = waitpid(pid, &status, WNOHANG) }
            }
            child = nil
            childPID = nil
        case .launchd(let label):
            // KeepAlive : un simple kill le relancerait ; bootout décharge le service.
            _ = run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        case .external, .none:
            break
        }
        if !waitUntil(listening: false, timeout: timeout) {
            // Seulement le Privoxy qui utilise notre config, jamais un autre.
            _ = run("/usr/bin/pkill", ["-U", "\(getuid())", "-f", configFile.path])
            _ = waitUntil(listening: false, timeout: 2)
        }
        mode = .none
    }

    /// Redémarre Privoxy : coupe les connexions déjà ouvertes (onglets vers des sites désormais bloqués).
    @discardableResult
    public func restart() -> Bool {
        if case .launchd(let label) = mode {
            lock.lock()
            _ = run("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/\(label)"])
            lock.unlock()
            return waitUntil(listening: true, timeout: 8)
        }
        stop()
        return start()
    }

    // MARK: - Privoxy détaché (service système)

    /// Lance Privoxy dans son propre groupe de processus, sans hériter des fichiers ouverts du service.
    /// launchd arrête, à la fin d'un service, les processus restés dans son groupe : celui-ci n'en fait pas partie.
    private func spawnDetached(_ binary: URL) -> pid_t? {
        let dir = configFile.deletingLastPathComponent()
        let logFile = BlockLog.logFile(confDir: dir)
        try? FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        // Comme en mode normal : le journal de Privoxy (sortie d'erreur) en ajout à la fin de log/logfile.
        posix_spawn_file_actions_addopen(&actions, 2, logFile.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        posix_spawn_file_actions_addchdir_np(&actions, dir.path)
        let args = [binary.path, "--no-daemon"] + extraArguments + [configFile.path]
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var env: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin"), nil]
        defer { env.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, binary.path, &actions, &attr, &argv, &env) == 0, pid > 0 else { return nil }
        return pid
    }

    /// Prévient dès que ce Privoxy s'arrête tout seul, pour qu'il soit relancé sans attendre la minuterie.
    private func watchExit(of pid: pid_t) {
        exitWatch?.cancel()
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .userInitiated))
        src.setEventHandler { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            _ = waitpid(pid, &status, WNOHANG)
            self.lock.lock()
            let mine = self.childPID == pid && !self.stopping
            if mine { self.childPID = nil; self.mode = .none; self.exitWatch?.cancel(); self.exitWatch = nil }
            self.lock.unlock()
            if mine { self.onUnexpectedExit?() }
        }
        src.resume()
        exitWatch = src
    }

    // MARK: -

    /// Numéro du processus qui écoute sur ce port.
    public static func listenerPID(port: Int) -> pid_t? {
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"]
        let out = Pipe(); lsof.standardOutput = out; lsof.standardError = FileHandle.nullDevice
        guard (try? lsof.run()) != nil else { return nil }
        let pid = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").first.flatMap { pid_t($0) }
        lsof.waitUntilExit()
        return pid
    }

    /// Ligne de commande d'un processus.
    public static func command(of pid: pid_t) -> String? {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "command=", "-p", "\(pid)"]
        let o2 = Pipe(); ps.standardOutput = o2; ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return nil }
        let cmd = String(decoding: o2.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        let t = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// Ligne de commande du programme qui écoute sur ce port (pour savoir si c'est notre Privoxy).
    public static func listenerCommand(port: Int) -> String? {
        listenerPID(port: port).flatMap(command(of:))
    }

    public static func isListening(host: String, port: Int) -> Bool {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        guard inet_pton(AF_INET, host == "localhost" ? "127.0.0.1" : host, &addr.sin_addr) == 1 else { return false }
        // Une connexion interrompue par un signal (fin d'un processus enfant, par exemple) n'est pas un refus :
        // on réessaie, pour ne pas déclarer libre un port qui écoute.
        for _ in 0..<3 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            let r = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            let interrupted = r != 0 && errno == EINTR
            close(fd)
            if r == 0 { return true }
            if !interrupted { return false }
        }
        return false
    }

    private func waitUntil(listening: Bool, timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if isListening == listening { return true }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < end
        return isListening == listening
    }

    /// Service launchd de Privoxy de l'utilisateur (libellé, fichier plist).
    private func launchAgent() -> (String, URL)? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        guard let f = files.first(where: { $0.lowercased().contains("privoxy") && $0.hasSuffix(".plist") }) else { return nil }
        return (String(f.dropLast(".plist".count)), dir.appendingPathComponent(f))
    }

    private func loadedLabel() -> String? {
        guard let out = run("/bin/launchctl", ["list"]) else { return nil }
        for line in out.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            guard cols.count == 3, let label = cols.last.map(String.init), label.lowercased().contains("privoxy"),
                  Int(cols[0]) != nil else { continue }   // colonne PID renseignée : en cours d'exécution
            return label
        }
        return nil
    }

    private func run(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
