import SwiftUI
import MapKit
import AppKit
import UniformTypeIdentifiers

// MARK: - Paths
let supportDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/WiGLE Viewer")
let cacheDir = supportDir.appendingPathComponent("cache")

// MARK: - Model
enum Security: String, CaseIterable {
    case open, wep, wpa, unknown
    init(_ enc: String) {
        let e = enc.lowercased()
        if e == "none" || e == "open" { self = .open }
        else if e.contains("wep") { self = .wep }
        else if e.contains("wpa") { self = .wpa }
        else { self = .unknown }
    }
    var color: Color {
        switch self { case .open: .green; case .wep: .orange; case .wpa: .blue; case .unknown: .gray }
    }
    var title: String {
        switch self { case .open: "Открытая"; case .wep: "WEP"; case .wpa: "WPA/WPA2/WPA3"; case .unknown: "Неизвестно" }
    }
}

struct Net: Identifiable, Codable, Hashable {
    var ssid: String
    var bssid: String
    var lat: Double
    var lon: Double
    var enc: String
    var channel: Int?
    var last: String
    var dist: Double = 0
    var id: String { bssid }
    var ssidDisp: String { ssid.isEmpty ? "(скрытая сеть)" : ssid }
    var chanVal: Int { channel ?? -1 }
    var sec: Security { Security(enc) }
    var coord: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
    var year: Int? { Int(last.prefix(4)) }
    var lastShort: String { String(last.prefix(10)) }
}

struct CacheEntry: Codable { var nets: [Net]; var total: Int; var date: Date }

struct WError: Error { let message: String }

// MARK: - Config file (no Keychain)
enum Keychain {
    static var url: URL { supportDir.appendingPathComponent("config.json") }
    static let keys = ["apiName": "WIGLE_API_NAME", "apiToken": "WIGLE_API_TOKEN"]
    static func read() -> [String: String] {
        guard let d = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return j
    }
    static func get(_ a: String) -> String? { read()[keys[a] ?? a] }
    @discardableResult static func set(_ a: String, _ v: String) -> Bool {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        var j = read(); j[keys[a] ?? a] = v
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]) else { return false }
        let ok = FileManager.default.createFile(atPath: url.path, contents: d, attributes: [.posixPermissions: 0o600])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return ok
    }
    static func creds() -> (String, String)? {
        let j = read()
        guard let n = j["WIGLE_API_NAME"], let t = j["WIGLE_API_TOKEN"], !n.isEmpty, !t.isEmpty else { return nil }
        return (n, t)
    }
}

// MARK: - WiGLE API
enum WiGLE {
    static func session(proxy: Bool) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 25
        if proxy {
            c.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
                "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7890,
            ]
        }
        return URLSession(configuration: c)
    }

    static func search(_ c: CLLocationCoordinate2D, radius r: Double, force: Bool) async throws -> (CacheEntry, String) {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let file = cacheDir.appendingPathComponent(String(format: "%.4f_%.4f_%d.json", c.latitude, c.longitude, Int(r)))
        if !force, let d = try? Data(contentsOf: file), let e = try? JSONDecoder().decode(CacheEntry.self, from: d) {
            return (e, "из кэша")
        }
        guard let (name, token) = Keychain.creds() else {
            throw WError(message: "Не задан ключ WiGLE. Откройте «Настройки» (⌘,) и введите API Name и API Token.")
        }
        let dLat = r / 111_320
        let dLon = r / (111_320 * max(cos(c.latitude * .pi / 180), 0.01))
        var comps = URLComponents(string: "https://api.wigle.net/api/v2/network/search")!
        comps.queryItems = [
            .init(name: "latrange1", value: String(c.latitude - dLat)),
            .init(name: "latrange2", value: String(c.latitude + dLat)),
            .init(name: "longrange1", value: String(c.longitude - dLon)),
            .init(name: "longrange2", value: String(c.longitude + dLon)),
            .init(name: "resultsPerPage", value: "100"),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("Basic " + Data("\(name):\(token)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        var data = Data(); var resp: URLResponse?; var via = "напрямую"
        do { (data, resp) = try await session(proxy: false).data(for: req) }
        catch is CancellationError { throw CancellationError() }
        catch let e as URLError where e.code == .cancelled { throw CancellationError() }
        catch {            do { (data, resp) = try await session(proxy: true).data(for: req); via = "через прокси" }
            catch { throw WError(message: "Нет связи с WiGLE ни напрямую, ни через прокси 127.0.0.1:7890.") }
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let msg = (j["message"] as? String) ?? (j["error"] as? String) ?? ""
        if code == 200, (j["success"] as? Bool) ?? true, let results = j["results"] as? [[String: Any]] {
            let nets = results.map { n in
                Net(ssid: n["ssid"] as? String ?? "", bssid: n["netid"] as? String ?? UUID().uuidString,
                    lat: n["trilat"] as? Double ?? 0, lon: n["trilong"] as? Double ?? 0,
                    enc: n["encryption"] as? String ?? "unknown", channel: n["channel"] as? Int,
                    last: n["lastupdt"] as? String ?? n["lasttime"] as? String ?? "")
            }
            let e = CacheEntry(nets: nets, total: j["totalResults"] as? Int ?? nets.count, date: Date())
            if let d = try? JSONEncoder().encode(e) { try? d.write(to: file, options: .atomic) }
            return (e, via)
        }
        if msg.lowercased().contains("too many") || code == 429 {
            throw WError(message: "Дневной лимит WiGLE исчерпан, попробуйте позже.")
        }
        if code == 401 || code == 403 {
            throw WError(message: "WiGLE не принял ключ (код \(code)). Проверьте «Настройки».")
        }
        throw WError(message: "Ошибка WiGLE (код \(code))" + (msg.isEmpty ? "." : ": \(msg)"))
    }
}

// MARK: - Store
enum MapKind: String, CaseIterable, Identifiable {
    case standard, hybrid, satellite
    var id: String { rawValue }
    var title: String { switch self { case .standard: "Карта"; case .hybrid: "Гибрид"; case .satellite: "Спутник" } }
}
enum SecFilter: String, CaseIterable, Identifiable {
    case all, open, wep, wpa
    var id: String { rawValue }
    var title: String { switch self { case .all: "Любая защита"; case .open: "Открытые"; case .wep: "WEP"; case .wpa: "WPA" } }
}
struct Cluster: Identifiable { let id: String; let coord: CLLocationCoordinate2D; let nets: [Net] }

@MainActor final class Store: ObservableObject {
    @Published var center: CLLocationCoordinate2D?
    @Published var radius: Double = 300
    @Published var nets: [Net] = []
    @Published var selectedID: String?
    @Published var search = ""
    @Published var secFilter: SecFilter = .all
    @Published var yearFilter = 0
    @Published var sortOrder = [KeyPathComparator(\Net.dist)]
    @Published var loading = false
    @Published var status = ""
    @Published var statusIsError = false
    @Published var errorText: String?
    @Published var position: MapCameraPosition = .region(MKCoordinateRegion(
        center: .init(latitude: 51.5074, longitude: -0.1278), latitudinalMeters: 5000, longitudinalMeters: 5000))
    @Published var span = MKCoordinateSpan(latitudeDelta: 0.045, longitudeDelta: 0.08)
    @Published var kind: MapKind = .standard
    @Published var heat = false
    var lastAnnotationTap = Date.distantPast
    var task: Task<Void, Never>?

    var filtered: [Net] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return nets.filter { n in
            (q.isEmpty || n.ssid.lowercased().contains(q)) &&
            (yearFilter == 0 || n.year == yearFilter) &&
            (secFilter == .all || n.sec.rawValue == secFilter.rawValue)
        }.sorted(using: sortOrder)
    }
    var years: [Int] { Array(Set(nets.compactMap(\.year))).sorted(by: >) }
    var selected: Net? { nets.first { $0.id == selectedID } }

    var clusters: [Cluster] {
        let cy = max(span.latitudeDelta / 22, 1e-6), cx = max(span.longitudeDelta / 22, 1e-6)
        var g: [String: [Net]] = [:]
        for n in filtered { g["\(Int(floor(n.lat / cy)))_\(Int(floor(n.lon / cx)))", default: []].append(n) }
        return g.map { k, v in
            Cluster(id: v.count == 1 ? v[0].id : "c" + k,
                    coord: .init(latitude: v.map(\.lat).reduce(0, +) / Double(v.count),
                                 longitude: v.map(\.lon).reduce(0, +) / Double(v.count)), nets: v)
        }
    }
    var heatCells: [(id: String, coord: CLLocationCoordinate2D, r: Double, a: Double)] {
        let m = max(radius / 6, 25), cy = m / 111_320
        var g: [String: [Net]] = [:]
        for n in filtered {
            let cx = m / (111_320 * max(cos(n.lat * .pi / 180), 0.01))
            g["\(Int(floor(n.lat / cy)))_\(Int(floor(n.lon / cx)))", default: []].append(n)
        }
        let mx = Double(g.values.map(\.count).max() ?? 1)
        return g.map { k, v in
            (k, CLLocationCoordinate2D(latitude: v.map(\.lat).reduce(0, +) / Double(v.count),
                                        longitude: v.map(\.lon).reduce(0, +) / Double(v.count)),
             m * 0.9, 0.12 + 0.45 * Double(v.count) / mx)
        }
    }
    var handleCoord: CLLocationCoordinate2D? {
        guard let c = center else { return nil }
        return .init(latitude: c.latitude, longitude: c.longitude + radius / (111_320 * max(cos(c.latitude * .pi / 180), 0.01)))
    }

    func tap(_ c: CLLocationCoordinate2D) { center = c; load(force: false) }

    func load(force: Bool) {
        guard let c = center else { return }
        task?.cancel()
        let r = radius
        task = Task { await run(c, r, force) }
    }

    private func run(_ c: CLLocationCoordinate2D, _ r: Double, _ force: Bool) async {
        loading = true; statusIsError = false; status = "Запрос к WiGLE…"
        defer { loading = false }
        do {
            let (e, via) = try await WiGLE.search(c, radius: r, force: force)
            let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
            nets = e.nets.map { var n = $0; n.dist = here.distance(from: .init(latitude: n.lat, longitude: n.lon)); return n }
                .filter { $0.dist <= r }
            selectedID = nil
            status = "В круге: \(nets.count) · получено \(e.nets.count) из \(e.total) · \(via)"
                + (e.nets.count >= 100 ? " · показаны первые 100" : "")
        } catch is CancellationError {        } catch let e as WError {            nets = []; status = e.message; statusIsError = true; errorText = e.message
        } catch {
            nets = []; status = error.localizedDescription; statusIsError = true; errorText = status
        }
    }

    func exportCSV() {
        let rows = filtered
        guard !rows.isEmpty else { errorText = "Нечего экспортировать: список пуст."; return }
        let q: (Any?) -> String = { "\"" + String(describing: $0 ?? "").replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var csv = "SSID,BSSID,Защита,Канал,Обновлено,Широта,Долгота,Расстояние_м\n"
        for n in rows {
            csv += [q(n.ssid), q(n.bssid), q(n.enc), q(n.channel.map(String.init) ?? ""), q(n.last),
                    q(n.lat), q(n.lon), q(Int(n.dist))].joined(separator: ",") + "\n"
        }
        let p = NSSavePanel()
        p.allowedContentTypes = [.commaSeparatedText]
        p.nameFieldStringValue = "wigle-\(Int(Date().timeIntervalSince1970)).csv"
        if p.runModal() == .OK, let u = p.url { try? ("\u{FEFF}" + csv).write(to: u, atomically: true, encoding: .utf8) }
    }

    func focus(_ n: Net) {
        withAnimation(.easeInOut) { position = .camera(MapCamera(centerCoordinate: n.coord, distance: 900)) }
    }

    func snapshot(_ name: String) {
        if let w = NSApp.windows.first(where: { $0.isVisible && $0.title.contains("WiGLE") }) ?? NSApp.windows.first,
           let v = w.contentView?.superview ?? w.contentView,
           let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            let out = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("wigle-app-src/" + name)
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
        }
    }

    // Self-test: --selftest LAT LON  (one tap, then self-captures window)
    func selfTest() async {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--selftest") else { return }
        try? await Task.sleep(for: .seconds(2))
        if a.count > i + 2, let la = Double(a[i + 1]), let lo = Double(a[i + 2]) {
            let c = CLLocationCoordinate2D(latitude: la, longitude: lo)
            position = .region(MKCoordinateRegion(center: c, latitudinalMeters: 1600, longitudinalMeters: 1600))
            try? await Task.sleep(for: .seconds(2))
            tap(c)
            try? await Task.sleep(for: .milliseconds(300))
            await task?.value
            errorText = nil
            if let f = filtered.first { selectedID = f.id }
        }
        if let j = a.firstIndex(of: "--placetest") {
            for (k, q) in a[(j + 1)...].filter({ !$0.hasPrefix("--") }).enumerated() {
                sharedPlaces.query = q
                try? await Task.sleep(for: .seconds(3))
                snapshot("place\(k)_suggest.png")
                let names = sharedPlaces.suggestions.prefix(3).map { $0.title + " / " + $0.subtitle }.joined(separator: " | ")
                sharedPlaces.pickFirst(self)
                try? await Task.sleep(for: .seconds(8))
                snapshot("place\(k)_result.png")
                var line = "Q=\(q) sugg=[\(names)] center="
                if let r = position.region { line += String(format: "%.4f,%.4f span=%.3f", r.center.latitude, r.center.longitude, r.span.latitudeDelta) }
                line += " wigleCache=\((try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path).count) ?? 0) center_set=\(center != nil)\n"
                if let h = FileHandle(forWritingAtPath: "/tmp/wigle_placetest.txt") { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
                else { try? line.write(toFile: "/tmp/wigle_placetest.txt", atomically: true, encoding: .utf8) }
            }
        }
        try? await Task.sleep(for: .seconds(4))
        try? "\(status) | nets=\(nets.count) creds=\(Keychain.creds() != nil)".write(toFile: "/tmp/wigle_selftest.txt", atomically: true, encoding: .utf8)
        snapshot("screenshot2.png")
    }
}

// MARK: - Place search
@MainActor final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = "" { didSet { if query != oldValue && !suppress { update() } } }
    private var suppress = false
    @Published var suggestions: [MKLocalSearchCompletion] = []
    @Published var showList = false
    @Published var busy = false
    private let completer = MKLocalSearchCompleter()
    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }
    private func update() {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { suggestions = []; showList = false; completer.cancel() }
        else { completer.queryFragment = q; showList = true }
    }
    nonisolated func completerDidUpdateResults(_ c: MKLocalSearchCompleter) {
        let r = Array(c.results.prefix(8))
        Task { @MainActor in self.suggestions = r }
    }
    nonisolated func completer(_ c: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.suggestions = [] }
    }
    func pickFirst(_ store: Store) {
        if let f = suggestions.first { pick(f, store) } else { search(MKLocalSearch.Request(), text: query, store) }
    }
    func pick(_ c: MKLocalSearchCompletion, _ store: Store) {
        search(MKLocalSearch.Request(completion: c), text: nil, store)
        suppress = true
        query = [c.title, c.subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
        suppress = false
        suggestions = []; showList = false; completer.cancel()
    }
    private func search(_ req: MKLocalSearch.Request, text: String?, _ store: Store) {
        if let text { req.naturalLanguageQuery = text }
        busy = true; showList = false
        // Only moves the map. Never triggers a WiGLE query.
        MKLocalSearch(request: req).start { resp, _ in
            Task { @MainActor in
                self.busy = false
                guard let resp, !resp.mapItems.isEmpty else { store.status = "Место не найдено"; store.statusIsError = true; return }
                var reg = resp.boundingRegion
                if resp.mapItems.count == 1 || reg.span.latitudeDelta < 0.004 {
                    let it = resp.mapItems[0]
                    let c = it.location.coordinate
                    let m: Double = reg.span.latitudeDelta > 0.05 ? reg.span.latitudeDelta * 111_000 : 1500
                    reg = MKCoordinateRegion(center: c, latitudinalMeters: max(m, 1200), longitudinalMeters: max(m, 1200))
                }
                withAnimation(.easeInOut(duration: 1.2)) { store.position = .region(reg) }
            }
        }
    }
}
@MainActor let sharedPlaces = PlaceSearch()

struct PlaceSearchField: View {
    @EnvironmentObject var store: Store
    @ObservedObject var ps = sharedPlaces
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Город или адрес", text: $ps.query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { ps.pickFirst(store) }
                    .onExitCommand { ps.showList = false; focused = false }
                if ps.busy { ProgressView().controlSize(.small) }
                else if !ps.query.isEmpty {
                    Button { ps.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 2))
            if ps.showList && !ps.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(ps.suggestions.enumerated()), id: \.offset) { i, s in
                        Button { ps.pick(s, store); focused = false } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "mappin.circle.fill").foregroundStyle(.red).font(.title3)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.title).font(.callout).lineLimit(1)
                                    if !s.subtitle.isEmpty { Text(s.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer()
                                if i == 0 { Text("↩").font(.caption).foregroundStyle(.secondary) }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if i < ps.suggestions.count - 1 { Divider().padding(.leading, 38) }
                    }
                }
                .padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
            }
        }
        .frame(width: 320)
        .background {
            Button("") { focused = true }.keyboardShortcut("f").opacity(0).allowsHitTesting(false)
        }
    }
}

// MARK: - Views
struct SidebarView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let rows = store.filtered
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Защита", selection: $store.secFilter) {
                    ForEach(SecFilter.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().fixedSize()
                Picker("Год", selection: $store.yearFilter) {
                    Text("Любой год").tag(0)
                    ForEach(store.years, id: \.self) { Text(String($0)).tag($0) }
                }.labelsHidden().fixedSize()
                Spacer()
                Text("\(rows.count)")
                    .font(.callout.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(.tint.opacity(0.18), in: Capsule())
                    .foregroundStyle(.tint)
                    .help("Сетей в списке")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            Table(rows, selection: $store.selectedID, sortOrder: $store.sortOrder) {
                TableColumn("SSID", value: \.ssidDisp) { n in
                    Label { Text(n.ssidDisp).foregroundStyle(n.ssid.isEmpty ? .secondary : .primary) }
                    icon: { Image(systemName: "wifi").foregroundStyle(n.sec.color) }
                }.width(min: 120, ideal: 160)
                TableColumn("BSSID", value: \.bssid) { n in
                    Text(n.bssid).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                }.width(min: 110, ideal: 130)
                TableColumn("Защита", value: \.enc).width(min: 50, ideal: 60)
                TableColumn("Канал", value: \.chanVal) { n in
                    Text(n.channel.map(String.init) ?? "—").monospacedDigit()
                }.width(min: 40, ideal: 45)
                TableColumn("Обновлено", value: \.last) { n in Text(n.lastShort).monospacedDigit() }
                    .width(min: 72, ideal: 80)
                TableColumn("Расст.", value: \.dist) { n in Text("\(Int(n.dist)) м").monospacedDigit() }
                    .width(min: 50, ideal: 60)
            }
            .overlay {
                if store.nets.isEmpty && !store.loading {
                    ContentUnavailableView("Нет сетей", systemImage: "wifi.slash",
                        description: Text("Щёлкните по карте, чтобы найти сети Wi‑Fi в выбранном радиусе."))
                }
            }
        }
        .searchable(text: $store.search, placement: .sidebar, prompt: "Поиск по SSID")
        .navigationSplitViewColumnWidth(min: 460, ideal: 560, max: 800)
    }
}

struct NetPin: View {
    let net: Net; let selected: Bool
    var body: some View {
        Image(systemName: "wifi")
            .font(.system(size: selected ? 15 : 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: selected ? 32 : 24, height: selected ? 32 : 24)
            .background(net.sec.color.gradient, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: selected ? 3 : 2))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .animation(.spring(duration: 0.25), value: selected)
    }
}

struct MapPane: View {
    @EnvironmentObject var store: Store
    @State private var dragging = false

    var mapStyle: MapStyle {
        switch store.kind {
        case .standard: .standard(elevation: .realistic, pointsOfInterest: .excludingAll)
        case .hybrid: .hybrid(elevation: .realistic)
        case .satellite: .imagery(elevation: .realistic)
        }
    }

    var body: some View {
        MapReader { proxy in
            Map(position: $store.position) {
                if let c = store.center {
                    MapCircle(center: c, radius: store.radius)
                        .foregroundStyle(Color.accentColor.opacity(0.13))
                        .stroke(Color.accentColor, lineWidth: 2)
                    Annotation("", coordinate: c) {
                        Circle().fill(Color.accentColor).frame(width: 10, height: 10)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                    }.annotationTitles(.hidden)
                }
                if store.heat {
                    ForEach(store.heatCells, id: \.id) { h in
                        MapCircle(center: h.coord, radius: h.r)
                            .foregroundStyle(Color.red.opacity(h.a))
                    }
                }
                ForEach(store.clusters) { cl in
                    if cl.nets.count == 1, let n = cl.nets.first {
                        Annotation(n.ssidDisp, coordinate: n.coord) {
                            NetPin(net: n, selected: store.selectedID == n.id)
                                .onTapGesture {
                                    store.lastAnnotationTap = Date()
                                    store.selectedID = n.id
                                }
                        }
                    } else {
                        Annotation("", coordinate: cl.coord) {
                            Text("\(cl.nets.count)")
                                .font(.system(size: 12, weight: .bold)).monospacedDigit()
                                .foregroundStyle(.white)
                                .frame(minWidth: 30, minHeight: 30)
                                .background(Color.indigo.gradient, in: Circle())
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                                .onTapGesture {
                                    store.lastAnnotationTap = Date()
                                    withAnimation {
                                        store.position = .region(MKCoordinateRegion(center: cl.coord,
                                            span: .init(latitudeDelta: store.span.latitudeDelta / 4,
                                                        longitudeDelta: store.span.longitudeDelta / 4)))
                                    }
                                }
                        }.annotationTitles(.hidden)
                    }
                }
                if let h = store.handleCoord {
                    Annotation("", coordinate: h) {
                        Circle().fill(.white).frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.accentColor, lineWidth: 3))
                            .overlay(Image(systemName: "arrow.left.and.right").font(.system(size: 8, weight: .heavy)).foregroundStyle(Color.accentColor))
                            .shadow(radius: 2)
                            .scaleEffect(dragging ? 1.25 : 1)
                            .help("Потяните, чтобы изменить радиус")
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { v in
                                    dragging = true
                                    store.lastAnnotationTap = Date()
                                    if let c = store.center, let p = proxy.convert(v.location, from: .global) {
                                        let d = CLLocation(latitude: c.latitude, longitude: c.longitude)
                                            .distance(from: .init(latitude: p.latitude, longitude: p.longitude))
                                        store.radius = min(2000, max(50, (d / 10).rounded() * 10))
                                    }
                                }
                                .onEnded { _ in
                                    dragging = false
                                    store.lastAnnotationTap = Date()
                                    store.load(force: false)
                                })
                    }.annotationTitles(.hidden)
                }
            }
            .mapStyle(mapStyle)
            .mapControls { MapCompass(); MapScaleView(); MapZoomStepper(); MapPitchToggle() }
            .onMapCameraChange(frequency: .onEnd) { ctx in store.span = ctx.region.span }
            .onTapGesture { pt in
                guard let c = proxy.convert(pt, from: .local) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if Date().timeIntervalSince(store.lastAnnotationTap) > 0.35 { store.tap(c) }
                }
            }
        }
        .overlay(alignment: .top) {
            if store.loading || !store.status.isEmpty {
                HStack(spacing: 8) {
                    if store.loading { ProgressView().controlSize(.small) }
                    else if store.statusIsError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    else { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                    Text(store.status).font(.callout)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                .padding(.top, 60)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .topLeading) {
            PlaceSearchField().padding(.top, 12).padding(.leading, 12)
        }
        .overlay(alignment: .bottomLeading) {
            if store.center == nil {
                Label("Щёлкните по карте, чтобы выбрать место поиска", systemImage: "hand.tap")
                    .font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule()).padding(16)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.status)
    }
}

struct CopyRow: View {
    let title: String; let value: String
    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Text(value).textSelection(.enabled).multilineTextAlignment(.trailing)
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless).help("Скопировать")
            }
        }
    }
}

struct InspectorView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if let n = store.selected {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "wifi").font(.title2.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(n.sec.color.gradient, in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading) {
                            Text(n.ssidDisp).font(.headline)
                            Text(n.sec.title).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                }
                Section("Сеть") {
                    CopyRow(title: "SSID", value: n.ssidDisp)
                    CopyRow(title: "BSSID", value: n.bssid)
                    LabeledContent("Шифрование", value: n.enc)
                    LabeledContent("Канал", value: n.channel.map(String.init) ?? "—")
                    LabeledContent("Обновлено", value: n.last.isEmpty ? "—" : n.last)
                }
                Section("Местоположение") {
                    CopyRow(title: "Координаты", value: String(format: "%.6f, %.6f", n.lat, n.lon))
                    LabeledContent("Расстояние", value: "\(Int(n.dist)) м от центра")
                }
                Section {
                    Button {
                        let q = n.ssidDisp.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                        if let u = URL(string: "maps://?ll=\(n.lat),\(n.lon)&q=\(q)") { NSWorkspace.shared.open(u) }
                    } label: { Label("Открыть в Картах", systemImage: "map") }
                    Button { store.focus(n) } label: { Label("Показать на карте", systemImage: "scope") }
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("Сеть не выбрана", systemImage: "wifi",
                                   description: Text("Выберите сеть в списке или на карте."))
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        NavigationSplitView {
            SidebarView()
        } detail: {
            MapPane()
                .inspector(isPresented: Binding(get: { store.selectedID != nil },
                                                set: { if !$0 { store.selectedID = nil } })) {
                    InspectorView().inspectorColumnWidth(min: 280, ideal: 320, max: 420)
                }
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        HStack(spacing: 2) {
                            ForEach(MapKind.allCases) { k in
                                if store.kind == k {
                                    Button(k.title) { store.kind = k }.buttonStyle(.borderedProminent)
                                } else {
                                    Button(k.title) { store.kind = k }.buttonStyle(.borderless)
                                        .padding(.horizontal, 8)
                                }
                            }
                        }.controlSize(.regular).fixedSize().help("Вид карты")
                    }
                    ToolbarItem {
                        HStack(spacing: 6) {
                            Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                            Slider(value: $store.radius, in: 50...2000, step: 50,
                                   onEditingChanged: { if !$0 { store.load(force: false) } })
                                .frame(width: 150)
                            Text("\(Int(store.radius)) м").monospacedDigit().frame(width: 58, alignment: .leading)
                        }.help("Радиус поиска")
                    }
                    ToolbarItem {
                        Toggle(isOn: $store.heat) { Label("Плотность", systemImage: "flame") }
                            .help("Показать плотность сетей")
                    }
                    ToolbarItem {
                        Button { store.load(force: true) } label: { Label("Обновить из WiGLE", systemImage: "arrow.clockwise") }
                            .help("Запросить заново (мимо кэша)").disabled(store.center == nil || store.loading)
                            .keyboardShortcut("r")
                    }
                    ToolbarItem {
                        Button { store.exportCSV() } label: { Label("Экспорт CSV", systemImage: "square.and.arrow.up") }
                            .help("Экспорт списка в CSV").disabled(store.filtered.isEmpty)
                    }
                    ToolbarItem {
                        SettingsLink { Label("Настройки", systemImage: "gearshape") }.help("Ключ WiGLE")
                    }
                }
        }
        .navigationTitle("WiGLE Viewer")
        .navigationSubtitle(store.center == nil ? "Поиск сетей Wi‑Fi" : "Радиус \(Int(store.radius)) м")
        .onChange(of: store.selectedID) { _, id in
            if let n = store.selected, Date().timeIntervalSince(store.lastAnnotationTap) > 0.5 { store.focus(n) }
        }
        .alert("WiGLE", isPresented: Binding(get: { store.errorText != nil && !CommandLine.arguments.contains("--selftest") },
                                             set: { if !$0 { store.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.errorText ?? "") }
        .task { await store.selfTest() }
    }
}

struct SettingsView: View {
    @State private var name = Keychain.get("apiName") ?? ""
    @State private var token = Keychain.get("apiToken") ?? ""
    @State private var saved = false
    var body: some View {
        Form {
            Section {
                TextField("API Name", text: $name)
                SecureField("API Token", text: $token)
            } header: { Text("Ключ WiGLE") } footer: {
                Text("Хранится в файле ~/Library/Application Support/WiGLE Viewer/config.json (доступ только у вас). Получить ключ: wigle.net → Account → API Token.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                if saved { Label("Сохранено", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Spacer()
                Button("Сохранить") {
                    saved = Keychain.set("apiName", name.trimmingCharacters(in: .whitespaces))
                        && Keychain.set("apiToken", token.trimmingCharacters(in: .whitespaces))
                }.keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || token.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor let sharedStore = Store()

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow?
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillFinishLaunching(_ n: Notification) {
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        openMain()
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool {
        openMain(); return true
    }
    @MainActor func openMain() {
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let host = NSHostingController(rootView: ContentView().environmentObject(sharedStore)
            .frame(minWidth: 1000, minHeight: 620))
        host.sceneBridgingOptions = [.toolbars, .title]
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.contentViewController = host
        w.title = "WiGLE Viewer"
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 1440, height: 900))
        w.center()
        w.setFrameAutosaveName("WiGLEMainWindow")
        w.makeKeyAndOrderFront(nil)
        window = w
    }
}

@main
struct WiGLEViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Settings { SettingsView() }
            .commands {
                CommandGroup(replacing: .newItem) {}
                CommandGroup(after: .importExport) {
                    Button("Экспорт CSV…") { sharedStore.exportCSV() }.keyboardShortcut("e")
                }
            }
    }
}
