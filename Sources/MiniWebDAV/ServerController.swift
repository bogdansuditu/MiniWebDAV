import AppKit
import Darwin
import Observation

/// UI state, validation, start/stop and LAN address lookup.
@MainActor
@Observable
final class ServerController {
    var folderPath: String { didSet { Settings.folderPath = folderPath; refresh() } }
    var username: String { didSet { Settings.username = username } }
    var password: String { didSet { Keychain.savePassword(password) } }
    var port: Int { didSet { Settings.port = port } }
    var autoStart: Bool { didSet { Settings.autoStart = autoStart } }

    private(set) var isRunning = false
    private(set) var isBusy = false
    private(set) var address: String?
    var errorMessage: String?
    private(set) var folderWarning: String?

    @ObservationIgnored private let server = WebDAVServer()

    init() {
        folderPath = Settings.folderPath
        username = Settings.username
        password = Keychain.loadPassword()
        port = Settings.port
        autoStart = Settings.autoStart
        if autoStart && canStart {
            Task { await start() }
        }
    }

    var portIsValid: Bool { (1024...65535).contains(port) }

    var canStart: Bool {
        !folderPath.isEmpty && !username.isEmpty && !password.isEmpty && portIsValid && !isBusy
    }

    var folderDisplayName: String {
        folderPath.isEmpty ? "No folder selected" : (folderPath as NSString).abbreviatingWithTildeInPath
    }

    func toggle() {
        Task { isRunning ? await stop() : await start() }
    }

    func start() async {
        guard canStart, !isRunning else { return }
        refresh()
        if folderWarning != nil { return }
        isBusy = true
        errorMessage = nil
        let handler = WebDAVHandler(root: URL(fileURLWithPath: folderPath, isDirectory: true),
                                    username: username, password: password)
        do {
            try await server.start(port: UInt16(port), handler: handler)
            isRunning = true
            address = Self.primaryIPv4().map { "http://\($0):\(port)/" }
        } catch {
            errorMessage = "Could not start on port \(port): \(error.localizedDescription)"
        }
        isBusy = false
    }

    func stop() async {
        isBusy = true
        await server.stop()
        isRunning = false
        address = nil
        isBusy = false
    }

    /// Re-checks the shared folder and the LAN address (called when the window opens).
    func refresh() {
        var dir: ObjCBool = false
        if !folderPath.isEmpty && !(FileManager.default.fileExists(atPath: folderPath, isDirectory: &dir) && dir.boolValue) {
            folderWarning = "The shared folder no longer exists."
        } else {
            folderWarning = nil
        }
        if isRunning { address = Self.primaryIPv4().map { "http://\($0):\(port)/" } }
    }

    /// Closes the menu bar window first, then shows a standalone open panel. Running the panel
    /// from inside the MenuBarExtra window fails: the window closes on focus loss and takes the panel with it.
    func chooseFolder() {
        NSApp.keyWindow?.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = "Share"
            panel.level = .floating
            if !self.folderPath.isEmpty { panel.directoryURL = URL(fileURLWithPath: self.folderPath) }
            NSApp.activate()
            panel.begin { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                self?.folderPath = url.path
            }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func copyAddress() {
        guard let address else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
    }

    /// Primary IPv4 LAN address, preferring en0 then en1.
    nonisolated static func primaryIPv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var found: [String: String] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let name = String(cString: ifa.pointee.ifa_name)
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if found[name] == nil { found[name] = ip }
        }
        if let ip = found["en0"] ?? found["en1"] { return ip }
        return found.filter { !$0.value.hasPrefix("169.254.") }.sorted { $0.key < $1.key }.first?.value
    }
}
