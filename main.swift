import AppKit
import Security
import ServiceManagement
import SwiftUI
import SystemConfiguration

// Ustawienia zapisuje formularz przy pierwszym uruchomieniu (Model.configure).
let prefs = UserDefaults.standard
var server: String? { prefs.string(forKey: "server") }        // np. http://192.168.1.10:9091
var routerMAC: String? { prefs.string(forKey: "routerMAC") }  // router w sieci domowej
let smallestSize = NSSize(width: 240, height: 190)
let defaultSize = NSSize(width: 320, height: 400)

// MARK: - Czy jesteśmy w domu?

/// MAC routera z konfiguracji systemu (`pattern` wybiera usługi sieciowe). Niczego nie wysyła do sieci.
func routerMACs(_ pattern: String) -> [String] {
    guard let store = SCDynamicStoreCreate(nil, "TransmissionWidget" as CFString, nil, nil),
          let services = SCDynamicStoreCopyMultiple(
            store, nil, ["State:/Network/Service/\(pattern)/IPv4"] as CFArray) as? [String: [String: Any]]
    else { return [] }
    return services.values.compactMap { ($0["ARPResolvedHardwareAddress"] as? String)?.lowercased() }
}

func isHome(_ mac: String) -> Bool { routerMACs("[^/]+").contains(mac.lowercased()) }

/// Router głównego połączenia, zapamiętywany jako domowy.
func currentRouterMAC() -> String? {
    let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
    guard let id = global?["PrimaryService"] as? String else { return nil }
    return routerMACs(id).first
}

/// "192.168.1.10" lub wklejony adres strony WWW -> "http://192.168.1.10:9091"
func normalizedServer(_ text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespaces)
    guard let c = URLComponents(string: t.contains("://") ? t : "http://" + t),
          let scheme = c.scheme, ["http", "https"].contains(scheme), let host = c.host, !host.isEmpty
    else { return nil }
    let port = c.port ?? (scheme == "http" ? 9091 : 443)
    return "\(scheme)://\(host):\(port)"
}

// MARK: - Hasło w Pęku kluczy

enum Keychain {
    static let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword,
                                        kSecAttrService: "TransmissionWidget"]
    /// "użytkownik:hasło"
    static func load() -> String? {
        var q = base
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
    static func delete() { SecItemDelete(base as CFDictionary) }
    static func save(_ value: String) {
        delete()
        var q = base
        q[kSecValueData] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
}

// MARK: - Transmission

struct Torrent: Decodable, Identifiable {
    let id: Int
    let name: String
    let percentDone: Double
    let eta: Int
    let status: Int
    let error: Int

    var done: Bool { percentDone >= 1 }
    /// Kolejność na liście: pobierane, inne nieukończone, gotowe.
    var rank: Int { done ? 2 : status == 4 ? 0 : 1 }
    var percent: String { "\(Int(percentDone * 100))%" }
    var detail: String {
        if error != 0 { return "błąd" }
        switch status {
        case 0: return done ? "gotowe" : "wstrzymany"
        case 1, 2: return "sprawdzanie"
        case 3: return "w kolejce"
        case 4: return eta >= 0 ? Self.time(eta) : "czas nieznany"
        default: return "gotowe"
        }
    }
    static func time(_ s: Int) -> String {
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) godz. \(s % 3600 / 60) min" }
        return "\(s / 86400) d \(s % 86400 / 3600) godz."
    }
}

struct Reply: Decodable {
    struct Args: Decodable { let torrents: [Torrent] }
    let arguments: Args
}

enum RPCError: Error { case unauthorized, http(Int) }

@MainActor final class Model: ObservableObject {
    enum State { case setup(String?), checking, away, login(String?), offline, list([Torrent]) }
    @Published var state = State.checking

    private var credentials = Keychain.load()
    private var unsaved = false
    private var sessionID = ""
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 5
        c.connectionProxyDictionary = [:]
        return URLSession(configuration: c)
    }()

    func run() async {
        while true {
            await refresh()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func showSetup() { state = .setup(nil) }

    /// Zapamiętuje adres Transmission i bieżącą sieć jako domową.
    func configure(_ address: String) {
        guard let new = normalizedServer(address) else { state = .setup("Niepoprawny adres"); return }
        guard let mac = currentRouterMAC() else { state = .setup("Nie widzę routera. Wyłącz VPN i spróbuj ponownie."); return }
        if new != server {  // hasło do starego serwera nie może trafić do nowego
            credentials = nil
            Keychain.delete()
        }
        prefs.set(new, forKey: "server")
        prefs.set(mac, forKey: "routerMAC")
        state = .checking
        Task { await refresh() }
    }

    func login(_ user: String, _ password: String) {
        credentials = "\(user):\(password)"
        unsaved = true
        state = .checking
        Task { await refresh() }
    }

    private func refresh() async {
        if case .setup = state { return }
        guard let server, let routerMAC, let url = URL(string: server + "/transmission/rpc") else {
            state = .setup(nil)
            return
        }
        guard isHome(routerMAC) else { state = .away; return }
        // Po odrzuceniu hasła nie ponawiamy: Transmission blokuje po wielu błędnych próbach.
        if case .login = state { return }
        let used = credentials
        do {
            let torrents = try await fetch(url)
            if unsaved, let c = credentials { Keychain.save(c); unsaved = false }
            state = .list(torrents.sorted {
                $0.rank != $1.rank ? $0.rank < $1.rank : $0.name.localizedCompare($1.name) == .orderedAscending
            })
        } catch RPCError.unauthorized {
            // Odpowiedź na stare zapytanie nie może skasować świeżo wpisanego hasła.
            guard used == credentials else { return }
            state = .login(credentials == nil ? nil : "Zły login lub hasło")
            credentials = nil
        } catch {
            state = .offline
        }
    }

    private func fetch(_ url: URL) async throws -> [Torrent] {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = Data(#"{"method":"torrent-get","arguments":{"fields":["id","name","percentDone","eta","status","error"]}}"#.utf8)
        if let c = credentials {
            r.setValue("Basic " + Data(c.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        }
        for _ in 0..<2 {
            r.setValue(sessionID, forHTTPHeaderField: "X-Transmission-Session-Id")
            let (data, resp) = try await session.data(for: r)
            let http = resp as! HTTPURLResponse
            switch http.statusCode {
            case 200: return try JSONDecoder().decode(Reply.self, from: data).arguments.torrents
            case 401: throw RPCError.unauthorized
            case 409: sessionID = http.value(forHTTPHeaderField: "X-Transmission-Session-Id") ?? ""
            default: throw RPCError.http(http.statusCode)
            }
        }
        throw RPCError.http(409)
    }
}

// MARK: - Widok

struct WidgetView: View {
    @ObservedObject var model: Model
    @State private var address = server ?? ""
    @State private var user = ""
    @State private var password = ""
    @State private var autostart = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Transmission", systemImage: "arrow.down.circle.fill").font(.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {  // uchwyt zmiany rozmiaru
            Circle().trim(from: 0.03, to: 0.22)
                .stroke(Color.primary.opacity(0.4), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 28, height: 28).padding(6)
        }
        .modifier(GlassBackground())
        .contentShape(Rectangle())
        .contextMenu {
            Button("Otwórz Transmission") {
                if let server, let url = URL(string: server + "/transmission/web/") { NSWorkspace.shared.open(url) }
            }
            Button("Zmień adres i sieć domową…") { model.showSetup() }
            Toggle("Uruchamiaj przy logowaniu", isOn: $autostart)
            Divider()
            Button("Zakończ") { NSApp.terminate(nil) }
        }
        .onChange(of: autostart) { _, on in
            if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        }
    }

    @ViewBuilder var content: some View {
        switch model.state {
        case .setup(let message):
            if let message { Text(message).font(.caption).foregroundStyle(.red) }
            TextField("Adres, np. 192.168.1.10:9091", text: $address).onSubmit { model.configure(address) }
            Text("Obecna sieć zostanie zapamiętana jako domowa.").font(.caption).foregroundStyle(Color.primary.opacity(0.7))
            Button("Zapisz") { model.configure(address) }.disabled(address.isEmpty)
        case .checking: note("Łączenie…")
        case .away: note("Poza siecią domową")
        case .offline: note("Transmission nie odpowiada")
        case .login(let message):
            if let message { Text(message).font(.caption).foregroundStyle(.red) }
            TextField("Login", text: $user)
            SecureField("Hasło", text: $password).onSubmit(submit)
            Button("Połącz", action: submit).disabled(user.isEmpty)
        case .list(let torrents):
            if torrents.isEmpty { note("Brak torrentów") }
            GeometryReader { g in
                let n = visibleRows(torrents.count, height: g.size.height)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(torrents.prefix(n)) { row($0) }
                    if torrents.count > n { note("i jeszcze \(torrents.count - n)") }
                }
            }
        }
    }

    /// Ile wierszy (42 pkt + 10 odstępu) mieści się w podanej wysokości, z miejscem na "i jeszcze N".
    func visibleRows(_ count: Int, height: CGFloat) -> Int {
        let fits = Int((height + 10) / 52)
        return count <= fits ? count : max(1, Int((height - 16) / 52))
    }

    func submit() {
        guard !user.isEmpty else { return }
        model.login(user, password)
        password = ""
    }

    func note(_ s: String) -> some View { Text(s).font(.callout).foregroundStyle(Color.primary.opacity(0.7)) }

    func row(_ t: Torrent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(t.name).font(.callout).lineLimit(1).truncationMode(.middle).help(t.name)
            // Własny pasek: systemowy szarzeje w nieaktywnym oknie, a to okno zwykle takie jest.
            Capsule().fill(.quaternary).frame(height: 6)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(t.error != 0 ? Color.red : t.done ? .green : .blue)
                            .frame(width: g.size.width * min(max(t.percentDone, 0), 1))
                    }
                }
            HStack {
                Text(t.percent)
                Spacer()
                Text(t.detail)
            }
            .font(.caption).monospacedDigit().foregroundStyle(Color.primary.opacity(0.7))
        }
        .frame(height: 42)
    }
}

/// Liquid Glass, zgodne z ustawieniami wyglądu w systemie. Przed macOS 26 zwykłe rozmyte tło.
/// Zawsze ciemne: jasny wariant na ciemnej tapecie wygląda jak szara kartka, a widgety systemowe nie.
struct GlassBackground: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28)
        Group {
            if #available(macOS 26, *) { content.glassEffect(.regular, in: shape) }
            else { content.background(.regularMaterial, in: shape) }
        }
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Okno na poziomie pulpitu

final class DesktopWindow: NSWindow {
    override var canBecomeKey: Bool { true }  // potrzebne do wpisania hasła

    private var drag: (mouse: NSPoint, frame: NSRect, resize: Bool)?
    private var dragging = false

    /// Przesuwanie i zmiana rozmiaru. Obsługa jest tutaj, a nie w widoku, bo okno zwykle jest
    /// nieaktywne i pierwsze kliknięcie nie dociera wtedy do widoku.
    override func sendEvent(_ e: NSEvent) {
        let mouse = NSEvent.mouseLocation
        switch e.type {
        case .leftMouseDown:
            dragging = false
            let p = e.locationInWindow
            let hit = contentView?.hitTest(p)
            let inText = hit is NSTextField || hit is NSText
            drag = inText ? nil : (mouse, frame, p.x > frame.width - 28 && p.y < 28)
        case .leftMouseDragged:
            guard let drag else { break }
            let dx = mouse.x - drag.mouse.x, dy = mouse.y - drag.mouse.y
            guard dragging || hypot(dx, dy) > 3 else { return }
            dragging = true
            var f = drag.frame
            if drag.resize {
                f.size = NSSize(width: max(smallestSize.width, f.width + dx), height: max(smallestSize.height, f.height - dy))
                f.origin.y = drag.frame.maxY - f.height  // górny róg zostaje w miejscu
            } else {
                f.origin.x += dx
                f.origin.y += dy
            }
            setFrame(f, display: true)
            return
        case .leftMouseUp:
            if dragging { prefs.set(NSStringFromRect(frame), forKey: "frame") }
            drag = nil
            dragging = false
        default: break
        }
        super.sendEvent(e)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var window: DesktopWindow!

    func applicationDidFinishLaunching(_ n: Notification) {
        let host = NSHostingController(rootView: WidgetView(model: model))
        host.sizingOptions = []
        window = DesktopWindow(contentViewController: host)
        window.styleMask = .borderless
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let screen = NSScreen.main!.visibleFrame
        var f = NSRect(x: screen.maxX - defaultSize.width - 20, y: screen.maxY - defaultSize.height - 20,
                       width: defaultSize.width, height: defaultSize.height)
        if let saved = prefs.string(forKey: "frame").map(NSRectFromString),
           saved.width >= smallestSize.width, saved.height >= smallestSize.height,
           NSScreen.screens.contains(where: { $0.visibleFrame.intersects(saved) }) { f = saved }
        window.setFrame(f, display: true)
        window.orderFront(nil)
        addEditMenu()
        Task { await model.run() }
    }

    /// Niewidoczne menu, dzięki któremu w polach logowania działa ⌘V, ⌘C, ⌘X i ⌘A.
    func addEditMenu() {
        let edit = NSMenu(title: "Edycja")
        edit.addItem(withTitle: "Wytnij", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopiuj", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Wklej", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Zaznacz wszystko", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem()
        item.submenu = edit
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu?.addItem(item)
    }
}

MainActor.assumeIsolated {
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { NSApplication.shared.run() }
}
