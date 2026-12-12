// Multitunnel: menu bar switch for several WireGuard split tunnels at once.
// All work is done by "sudo -n /opt/wg-multitunnel/bin/wgctl list|up|down|down-all|renew" (see install.sh);
// importing profiles runs "wgctl import" with the administrator password.
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

let wgctl = "/opt/wg-multitunnel/bin/wgctl"
let repo = "https://github.com/cnbhl/wg-multitunnel"
let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
let german = Locale.preferredLanguages.first?.hasPrefix("de") == true
func L(_ en: String, _ de: String) -> String { german ? de : en }

/// True if version a is higher than b, e.g. "v0.10" > "0.9.1"
func newer(_ a: String, than b: String) -> Bool {
    func n(_ v: String) -> [Int] { v.drop { $0 == "v" }.split(separator: ".").map { Int($0) ?? 0 } }
    var x = n(a), y = n(b)
    let len = max(x.count, y.count)
    x += Array(repeating: 0, count: len - x.count)
    y += Array(repeating: 0, count: len - y.count)
    return y.lexicographicallyPrecedes(x)
}

struct Tunnel {
    let name: String, up: Bool, title: String, routes: [String], handshake: Int?, upFor: Int
    /// "NETWORK INTERFACE": a route sends traffic for this network past the tunnel (checked by wgctl list)
    let bypass: String
    /// Up, but the peer has not answered for 3 minutes. wgctl sets a keepalive, so a reachable peer
    /// answers at least every 2 minutes.
    var silent: Bool { up && (handshake ?? upFor) > 180 }
    var rerouted: Bool { up && !bypass.isEmpty }
}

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
        return f.count >= 6 ? Tunnel(name: f[0], up: f[1] == "up", title: f[2],
                                     routes: f[3].split(separator: ",").map(String.init),
                                     handshake: Int(f[4]), upFor: Int(f[5]) ?? 0,
                                     bypass: f.count > 6 ? f[6] : "") : nil
    }
}

/// "answered 20 s ago", "connecting …", "no answer for 4 min" or "10.5.0.0/24 bypasses the tunnel (en0)"
func status(_ t: Tunnel) -> String? {
    guard t.up else { return nil }
    if t.rerouted {
        let b = t.bypass.split(separator: " "), net = b.first ?? "", via = b.last ?? ""
        return L("\(net) bypasses the tunnel (\(via))", "\(net) umgeht den Tunnel (\(via))")
    }
    func ago(_ s: Int) -> String { s < 120 ? "\(s) s" : L("\(s / 60) min", "\(s / 60) Min.") }
    if t.silent { return L("no answer for \(ago(t.handshake ?? t.upFor))", "seit \(ago(t.handshake ?? t.upFor)) keine Antwort") }
    guard let h = t.handshake else { return L("connecting …", "verbindet …") }
    return L("answered \(ago(h)) ago", "Antwort vor \(ago(h))")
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
    var current: [Tunnel] = []
    var autoRenew: Bool {
        get { UserDefaults.standard.bool(forKey: "autoRenew") }
        set { UserDefaults.standard.set(newValue, forKey: "autoRenew") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        setIcon(tunnels())
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.poll() }
    }

    func setIcon(_ list: [Tunnel]) {
        if !busy { current = list }
        let active = list.filter(\.up), rerouted = !busy && active.contains(where: \.rerouted)
        let image = NSImage(systemSymbolName: busy ? "arrow.triangle.2.circlepath"
                            : active.contains(where: { $0.silent || $0.rerouted }) ? "exclamationmark.shield.fill"
                            : active.isEmpty ? "shield" : "lock.shield.fill",
                            accessibilityDescription: "WireGuard")
        // orange while traffic for a tunnel's network goes past it (a colored symbol is no template image)
        item.button?.image = rerouted ? image?.withSymbolConfiguration(.init(paletteColors: [.systemOrange])) : image
        item.button?.title = active.count > 1 ? "\(active.count)" : ""
    }

    /// While a tunnel is up: update the icon every minute and, if enabled, look up the addresses
    /// of silent servers again (wgctl renew changes nothing if a name does not resolve).
    func poll() {
        guard !busy, current.contains(where: \.up) else { return }
        let renew = autoRenew
        DispatchQueue.global().async {
            var list = tunnels()
            if renew, list.contains(where: \.silent) {
                for t in list where t.silent { run("/usr/bin/sudo", ["-n", wgctl, "renew", t.name]) }
                list = tunnels()
            }
            DispatchQueue.main.async { if !self.busy { self.setIcon(list) } }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let list = tunnels(), inApp = wireGuardAppConnected()
        setIcon(list)
        menu.removeAllItems()
        if list.isEmpty {
            menu.addItem(withTitle: L("No tunnels yet", "Noch keine Tunnel"), action: nil, keyEquivalent: "").isEnabled = false
        }
        for t in list {
            let mi = menu.addItem(withTitle: t.title, action: #selector(toggle), keyEquivalent: "")
            mi.target = self
            mi.representedObject = t
            mi.state = t.up ? .on : .off
            mi.isEnabled = !busy
            mi.toolTip = t.routes.joined(separator: ", ")
            if let s = status(t) {
                let a = NSMutableAttributedString(string: t.title + "   ", attributes: [.font: NSFont.menuFont(ofSize: 0)])
                a.append(NSAttributedString(string: s, attributes: [
                    .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: t.silent || t.rerouted ? NSColor.systemOrange : NSColor.secondaryLabelColor]))
                mi.attributedTitle = a
            }
            if !t.up, inApp.contains(where: { t.title.hasPrefix($0) }) {
                mi.isEnabled = false
                mi.toolTip = L("Connected in the WireGuard app", "In der WireGuard-App verbunden")
            }
        }
        menu.addItem(.separator())
        add(menu, L("Import Tunnels …", "Tunnel importieren …"), #selector(importTunnels)).isEnabled = !busy
        add(menu, L("Disconnect All", "Alle trennen"), #selector(downAll)).isEnabled = !busy && list.contains(where: \.up)
        menu.addItem(.separator())
        let renew = add(menu, L("Reconnect Automatically", "Automatisch neu verbinden"), #selector(toggleRenew))
        renew.state = autoRenew ? .on : .off
        renew.toolTip = L("If a server stops answering, look up its address again (for dynamic IP addresses)",
                          "Antwortet ein Server nicht mehr, seine Adresse neu nachschlagen (für wechselnde IP-Adressen)")
        add(menu, L("Open at Login", "Beim Anmelden öffnen"), #selector(toggleLogin)).state =
            SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        add(menu, L("Check for Updates …", "Nach Updates suchen …"), #selector(checkForUpdates))
        add(menu, L("About Multitunnel", "Über Multitunnel"), #selector(about))
        // own action: macOS 26 puts an icon in front of the standard "terminate:" item, which indents the section
        add(menu, L("Quit", "Beenden"), #selector(quit)).keyEquivalent = "q"
    }

    @discardableResult
    func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let mi = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        mi.target = self
        return mi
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

    /// Copies .conf files or the .conf files in a WireGuard export (.zip) to /etc/wireguard. macOS asks
    /// for the administrator password: the passwordless sudo rule does not allow "wgctl import".
    @objc func importTunnels() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.zip] + [UTType(filenameExtension: "conf")].compactMap { $0 }
        panel.message = L("WireGuard profiles (.conf) or an export from the WireGuard app (.zip)",
                          "WireGuard-Profile (.conf) oder ein Export aus der WireGuard-App (.zip)")
        guard panel.runModal() == .OK else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var files: [String] = [], zip = false
        for (n, url) in panel.urls.enumerated() {
            guard url.pathExtension.lowercased() == "zip" else { files.append(url.path); continue }
            let dir = tmp.appendingPathComponent("\(n)").path
            run("/usr/bin/ditto", ["-x", "-k", url.path, dir])
            let found = FileManager.default.enumerator(atPath: dir)?.compactMap { $0 as? String } ?? []
            files += found.filter { $0.hasSuffix(".conf") }.map { dir + "/" + $0 }
            zip = true
        }
        guard !files.isEmpty else {
            try? FileManager.default.removeItem(at: tmp)
            return alert(L("No WireGuard profiles found.", "Keine WireGuard-Profile gefunden."))
        }
        let prompt = L("Multitunnel wants to import WireGuard tunnels.", "Multitunnel möchte WireGuard-Tunnel importieren.")
        let script = ["on run argv", "set c to \"\(wgctl) import\"",
                      "repeat with f in argv", "set c to c & \" \" & quoted form of (f as text)", "end repeat",
                      "do shell script c with prompt \"\(prompt)\" with administrator privileges without altering line endings",
                      "end run"]
        DispatchQueue.global().async {
            let r = run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + files)
            try? FileManager.default.removeItem(at: tmp)
            let list = tunnels()
            DispatchQueue.main.async {
                self.setIcon(list)
                if r.out.contains("(-128)") { return }  // cancelled
                self.alert(r.out + (zip && r.ok ? "\n\n" + L("Delete the zip file now: it contains your private keys.",
                                                             "Lösche jetzt die ZIP-Datei: Sie enthält deine privaten Schlüssel.") : ""))
            }
        }
    }

    /// Standard About panel: version, a short description and a link to the README.
    @objc func about() {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let text = NSMutableAttributedString(
            string: L("Several WireGuard tunnels at the same time.\nNo warranty: use at your own risk.\n",
                      "Mehrere WireGuard-Tunnel gleichzeitig.\nOhne Gewähr: Nutzung auf eigenes Risiko.\n"),
            attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: center])
        text.append(NSAttributedString(string: L("Instructions on GitHub", "Anleitung auf GitHub"), attributes: [
            .font: font, .paragraphStyle: center,
            .link: URL(string: repo + "#readme")!]))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: text])
    }

    /// Asks GitHub for the latest release, only when the user clicks. Installs nothing: updating means
    /// running install.sh again, which asks for the administrator password.
    @objc func checkForUpdates() {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/cnbhl/wg-multitunnel/releases/latest")!,
                             timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, response, error in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let code = (response as? HTTPURLResponse)?.statusCode
            DispatchQueue.main.async {
                guard code == 200, let tag = json?["tag_name"] as? String else {
                    return self.alert(L("Could not check for updates: ", "Konnte nicht nach Updates suchen: ")
                                      + (error?.localizedDescription ?? "GitHub HTTP \(code ?? 0)"))
                }
                guard newer(tag, than: appVersion) else {
                    return self.alert(L("Multitunnel \(appVersion) is up to date.", "Multitunnel \(appVersion) ist aktuell."))
                }
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = L("Multitunnel \(tag.drop { $0 == "v" }) is available", "Multitunnel \(tag.drop { $0 == "v" }) ist verfügbar")
                a.informativeText = L("You have \(appVersion). To update, run in the project folder:",
                                      "Du hast \(appVersion). Zum Aktualisieren im Projektordner ausführen:")
                    + "\n\ngit pull && ./install.sh"
                a.addButton(withTitle: L("Show Release", "Release anzeigen"))
                a.addButton(withTitle: L("Later", "Später"))
                if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: repo + "/releases/latest")!) }
            }
        }.resume()
    }

    @objc func quit() { NSApp.terminate(nil) }

    @objc func toggleRenew() { autoRenew.toggle() }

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

/// The app icon, 1024 units: a white shield on a blue rounded square in the macOS icon grid.
func drawIcon() {
    let path = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    let blue = NSColor(srgbRed: 0.04, green: 0.36, blue: 0.86, alpha: 1)
    NSGradient(starting: NSColor(srgbRed: 0.33, green: 0.64, blue: 1, alpha: 1), ending: blue)?.draw(in: path, angle: -90)
    guard let s = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 470, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [blue, .white]))) else { return }
    s.draw(in: NSRect(x: 512 - s.size.width / 2, y: 512 - s.size.height / 2, width: s.size.width, height: s.size.height))
}

/// "Multitunnel --iconset DIR" writes the PNG files for iconutil; install.sh builds AppIcon.icns from them.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--iconset" {
    let dir = CommandLine.arguments[2]
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = base * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current?.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
            drawIcon()
            NSGraphicsContext.restoreGraphicsState()
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: "\(dir)/icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"))
        }
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
