// Multitunnel: menu bar switch for several WireGuard split tunnels at once.
// All work is done by "sudo -n /opt/wg-multitunnel/bin/wgctl list|up|down|down-all" (see install.sh).
import AppKit
import ServiceManagement

let wgctl = "/opt/wg-multitunnel/bin/wgctl"
let german = Locale.preferredLanguages.first?.hasPrefix("de") == true
func L(_ en: String, _ de: String) -> String { german ? de : en }

struct Tunnel { let name: String, up: Bool, title: String, routes: [String] }

@discardableResult
func run(_ path: String, _ args: [String]) -> (ok: Bool, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    guard (try? p.run()) != nil else { return (false, "cannot run \(path)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
}

func tunnels() -> [Tunnel] {
    run("/usr/bin/sudo", ["-n", wgctl, "list"]).out.split(separator: "\n").compactMap {
        let f = $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        return f.count == 4 ? Tunnel(name: f[0], up: f[1] == "up", title: f[2],
                                     routes: f[3].split(separator: ",").map(String.init)) : nil
    }
}

/// Profiles connected in the official WireGuard app (scutil shortens long names).
func wireGuardAppConnected() -> [String] {
    run("/usr/sbin/scutil", ["--nc", "list"]).out.split(separator: "\n").compactMap { line in
        guard line.contains("com.wireguard"), line.contains("(Connected)") else { return nil }
        let parts = line.split(separator: "\"")
        return parts.count > 1 ? String(parts[1]) : nil
    }
}

/// True if two route lists share an IPv4 range.
func overlaps(_ a: [String], _ b: [String]) -> Bool {
    func net(_ cidr: String) -> (UInt32, UInt32)? {
        guard let ip = cidr.split(separator: "/").first else { return nil }
        let p = cidr.split(separator: "/"), o = ip.split(separator: ".").compactMap { UInt32($0) }
        guard o.count == 4, let bits = p.count > 1 ? UInt32(p[1]) : 32, bits <= 32 else { return nil }
        let mask: UInt32 = bits == 0 ? 0 : ~0 << (32 - bits)
        return (o.reduce(0) { $0 << 8 | $1 }, mask)
    }
    return a.contains { x in b.contains { y in
        guard let (ax, am) = net(x), let (bx, bm) = net(y) else { return false }
        return ax & am & bm == bx & am & bm
    } }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var busy = false

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        setIcon(tunnels())
    }

    func setIcon(_ list: [Tunnel]) {
        let active = list.filter(\.up)
        item.button?.image = NSImage(systemSymbolName: busy ? "arrow.triangle.2.circlepath"
                                     : active.isEmpty ? "shield" : "lock.shield.fill",
                                     accessibilityDescription: "WireGuard")
        item.button?.title = active.count > 1 ? "\(active.count)" : ""
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let list = tunnels(), inApp = wireGuardAppConnected()
        setIcon(list)
        menu.removeAllItems()
        if list.isEmpty {
            menu.addItem(withTitle: L("No tunnels: run install.sh", "Keine Tunnel: install.sh ausführen"),
                         action: nil, keyEquivalent: "").isEnabled = false
        }
        for t in list {
            let mi = menu.addItem(withTitle: t.title, action: #selector(toggle), keyEquivalent: "")
            mi.target = self
            mi.representedObject = t
            mi.state = t.up ? .on : .off
            mi.isEnabled = !busy
            mi.toolTip = t.routes.joined(separator: ", ")
            if !t.up, inApp.contains(where: { t.title.hasPrefix($0) }) {
                mi.isEnabled = false
                mi.toolTip = L("Connected in the WireGuard app", "In der WireGuard-App verbunden")
            }
        }
        menu.addItem(.separator())
        let all = menu.addItem(withTitle: L("Disconnect all", "Alle trennen"), action: #selector(downAll), keyEquivalent: "")
        all.target = self
        all.isEnabled = !busy && list.contains(where: \.up)
        let login = menu.addItem(withTitle: L("Open at login", "Beim Anmelden öffnen"), action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quit", "Beenden"), action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    @objc func toggle(_ sender: NSMenuItem) {
        guard let t = sender.representedObject as? Tunnel else { return }
        // Before connecting, disconnect tunnels that route the same addresses.
        let steps = t.up ? [["down", t.name]]
            : tunnels().filter { $0.up && $0.name != t.name && overlaps($0.routes, t.routes) }.map { ["down", $0.name] }
              + [["up", t.name]]
        perform(steps)
    }

    @objc func downAll() { perform([["down-all"]]) }

    func perform(_ steps: [[String]]) {
        busy = true
        setIcon([])
        DispatchQueue.global().async {
            var error: String?
            for s in steps {
                let r = run("/usr/bin/sudo", ["-n", wgctl] + s)
                if !r.ok { error = r.out; break }
            }
            let list = tunnels()
            DispatchQueue.main.async {
                self.busy = false
                self.setIcon(list)
                if let error { self.alert(error) }
            }
        }
    }

    @objc func toggleLogin() {
        let s = SMAppService.mainApp
        do { try s.status == .enabled ? s.unregister() : s.register() } catch { alert(error.localizedDescription) }
    }

    func alert(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Multitunnel"
        a.informativeText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        a.runModal()
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
