// Widget quote per la barra dei menu (e, a scelta, la scrivania) del Mac: quota rimanente di Claude, Codex e Antigravity.
// Stesse fonti, regole e colori di quote.mjs e widget.ps1 (Windows), in un solo eseguibile senza dipendenze.
//   --text                        legge le quote dal vivo, le stampa ed esce
//   --snapshot <png> [--light] [--compact | --bar]  come sopra, e salva l'immagine del pannello o della barra
//   --self-test <cartella>        controlla i parser sulle risposte reali in test/fixtures
import Cocoa

let refreshEvery: TimeInterval = 5 * 60
let commandTimeout: TimeInterval = 30

// MARK: - Dati

struct Quota { let label: String; let used: Int; let reset: Date?; let disabled: Bool
    var left: Int { 100 - used }

    /// Durata della finestra, dall'etichetta («5h», «7g», «7g Opus»).
    var length: TimeInterval? {
        guard let m = match(#"^(\d+)([hg])\b"#, label), let n = Double(m[1]!) else { return nil }
        return n * (m[2] == "h" ? 3600 : 86400)
    }
    /// Parte di tempo che manca all'azzeramento, da 0 a 1.
    func timeLeft(_ now: Date) -> Double? {
        guard !disabled, let reset = reset, let length = length, reset > now else { return nil }
        return min(1, reset.timeIntervalSince(now) / length)
    }
    /// Quando finisce la quota al ritmo medio tenuto finora, solo se prima dell'azzeramento.
    /// `read` è l'ora della lettura. Nel primo decimo della finestra la stima sarebbe troppo incerta.
    func runsOut(read: Date) -> Date? {
        guard let rest = timeLeft(read), let length = length, let reset = reset, used > 0, left > 0, rest <= 0.9 else { return nil }
        let end = read + (1 - rest) * length * Double(left) / Double(used)
        return end < reset ? end : nil
    }
}
struct Group { let name: String; let quotas: [Quota] }
struct Failure: Error { let text: String; var stop = false }
typealias Object = [String: Any]
typealias Reading = Result<[Group], Failure>

let unexpected = Failure(text: "formato inatteso")
func need<T>(_ value: T?) throws -> T { guard let value = value else { throw unexpected }; return value }
func check(_ ok: Bool) throws { if !ok { throw unexpected } }

/// Numero JSON vero: `as? Double` accetterebbe anche true/false.
func number(_ value: Any?) -> Double? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    return n.doubleValue
}

func quota(_ label: String, _ used: Double, _ reset: Date?, disabled: Bool = false) throws -> Quota {
    try check(used >= 0 && used <= 100)
    // 100 solo se è davvero esaurita: 99,6% usato non deve diventare «finita»
    return Quota(label: label, used: used < 100 ? min(99, Int(used.rounded())) : 100, reset: reset, disabled: disabled)
}

func title(_ value: Any?) throws -> String {
    let text = try need(value as? String)
    try check(!text.trimmingCharacters(in: .whitespaces).isEmpty && text.count <= 40 && !text.contains("@") && !text.contains("\n"))
    return text
}

func match(_ pattern: String, _ text: String) -> [String?]? {
    let regex = try! NSRegularExpression(pattern: pattern)
    guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } }
}

/// «resets Dec 27, 1:50pm (Europe/Rome)»: l'anno manca, si sceglie quello più vicino a oggi.
func claudeReset(_ line: String, now: Date) -> Date? {
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    guard let m = match(#"resets\s+([A-Z][a-z]{2}) (\d{1,2}), (\d{1,2})(?::(\d{2}))?\s*(am|pm) \(([^)]+)\)"#, line),
          let index = months.firstIndex(of: m[1]!), let day = Int(m[2]!), let hour = Int(m[3]!), (1...12).contains(hour),
          let zone = TimeZone(identifier: m[6]!) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let today = calendar.dateComponents([.year, .month], from: now)
    let year = today.year! + Int((Double(today.month! - index - 1) / 12).rounded())
    let parts = DateComponents(year: year, month: index + 1, day: day,
                               hour: hour % 12 + (m[5] == "pm" ? 12 : 0), minute: Int(m[4] ?? "0"))
    guard let date = calendar.date(from: parts), calendar.component(.day, from: date) == day else { return nil }
    return date
}

func parseClaude(_ obj: Object, now: Date = Date()) throws -> [Group] {
    // Serve la conferma esplicita del consumo nullo: un campo mancante vale come un dubbio
    guard obj["local_command"] as? String == "usage", number(obj["num_turns"]) == 0, number(obj["total_cost_usd"]) == 0
    else { throw Failure(text: "possibile chiamata al modello, letture sospese", stop: true) }
    try check(obj["is_error"] as? Bool != true)
    var quotas: [Quota] = []
    for line in try need(obj["result"] as? String).components(separatedBy: .newlines)
    where match(#"^\s*Current (session|week)\b"#, line) != nil {
        let m = try need(match(#"^\s*Current (?:session|week \((.+?)\)):\s*(\d+(?:\.\d+)?)% used\b"#, line))
        let label = try m[1].map { $0 == "all models" ? "7g" : "7g " + (try title($0)) } ?? "5h"
        quotas.append(try quota(label, Double(m[2]!)!, claudeReset(line, now: now)))
    }
    return [Group(name: "", quotas: quotas)]
}

func parseCodex(_ result: Object) throws -> [Group] {
    var limits = result["rateLimitsByLimitId"] as? [String: Object] ?? [:]
    if limits.isEmpty {
        let only = try need(result["rateLimits"] as? Object)
        limits = [only["limitId"] as? String ?? "codex": only]
    }
    // Prima il limite principale, poi gli altri: l'ordine di un dizionario Swift non è stabile
    return try limits.sorted { ($0.key == "codex" ? "" : $0.key) < ($1.key == "codex" ? "" : $1.key) }.map { id, limit in
        let quotas: [Quota] = try ["primary", "secondary"].compactMap { limit[$0] as? Object }.map { w in
            let minutes = Int(try need(number(w["windowDurationMins"])))
            try check(minutes > 0)
            return try quota(minutes % 1440 == 0 ? "\(minutes / 1440)g" : "\(minutes / 60)h",
                             need(number(w["usedPercent"])), number(w["resetsAt"]).map { Date(timeIntervalSince1970: $0) })
        }
        return Group(name: id == "codex" ? "" : try title(limit["limitName"] as? String ?? id), quotas: quotas)
    }
}

func parseAgy(_ obj: Object) throws -> [Group] {
    try check(obj["status"] == nil || obj["status"] as? String == "SUCCESS")
    let data = (obj["command"] as? Object)?["data"] as? Object
    return try need(data?["groups"] as? [Object]).map { group in
        let name = try title(group["name"])
        let quotas: [Quota] = try need(group["buckets"] as? [Object]).map { b in
            let window = try title(b["window"])
            return try quota(window == "weekly" ? "7g" : window, (1 - need(number(b["remaining_fraction"]))) * 100,
                             (b["reset_time"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
                             disabled: b["disabled"] as? Bool ?? false)
        }
        return Group(name: ["Gemini Models": "Gemini", "Claude and GPT models": "Claude/GPT"][name] ?? name, quotas: quotas)
    }
}

func parsed(_ read: () throws -> [Group]) -> Reading {
    do {
        let groups = try read()
        try check(!groups.isEmpty && groups.allSatisfy { !$0.quotas.isEmpty })
        return .success(groups)
    } catch { return .failure(error as? Failure ?? unexpected) }
}

// MARK: - Lettura dai tre CLI

let home = FileManager.default.homeDirectoryForCurrentUser.path
let cache = home + "/Library/Caches/it.gdc410.quote-widget"

/// Un'app avviata al login non eredita il PATH del terminale: si cercano le cartelle note, nvm compreso.
func searchPath() -> [String] {
    let nvm = home + "/.nvm/versions/node"
    let versions = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? [])
        .sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
    return [home + "/.local/bin"] + versions + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
}

/// Esegue un CLI (bloccante, fuori dal thread principale). `reply` riceve ogni riga completa: restituisce
/// true quando la risposta è arrivata, e può scrivere sullo stdin. Senza `reply` si legge fino alla fine.
func run(_ name: String, _ args: [String], first: String? = nil,
         reply: ((Data, FileHandle) -> Bool)? = nil) throws -> Data {
    let path = searchPath()
    guard let exe = path.map({ "\($0)/\(name)" }).first(where: FileManager.default.isExecutableFile)
    else { throw Failure(text: "comando \(name) non trovato") }
    try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)

    let process = Process(), out = Pipe(), input = Pipe()
    process.executableURL = URL(fileURLWithPath: exe)
    process.arguments = args
    process.currentDirectoryURL = URL(fileURLWithPath: cache)
    process.environment = ProcessInfo.processInfo.environment.merging(["PATH": path.joined(separator: ":")]) { $1 }
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    process.standardInput = first == nil ? FileHandle.nullDevice : input

    let done = DispatchSemaphore(value: 0), lock = NSLock()
    var output = Data(), scanned = 0, finished = false
    out.fileHandleForReading.readabilityHandler = { handle in
        let chunk = handle.availableData
        lock.lock(); defer { lock.unlock() }
        if finished { return }
        output.append(chunk)
        var end = chunk.isEmpty
        while !end, let reply = reply, let newline = output[scanned...].firstIndex(of: 10) {
            end = reply(output[scanned..<newline], input.fileHandleForWriting)
            scanned = newline + 1
        }
        if end { finished = true; handle.readabilityHandler = nil; done.signal() }
    }
    do { try process.run() } catch {
        out.fileHandleForReading.readabilityHandler = nil
        throw Failure(text: "\(name) non si avvia")
    }
    if let first = first { try? input.fileHandleForWriting.write(contentsOf: Data((first + "\n").utf8)) }
    let late = done.wait(timeout: .now() + commandTimeout) == .timedOut
    out.fileHandleForReading.readabilityHandler = nil
    if first != nil { try? input.fileHandleForWriting.close() } // codex app-server esce da solo quando lo stdin si chiude

    // Mai lasciare processi in giro: qualche istante per uscire, poi SIGTERM, infine SIGKILL
    func wait(_ seconds: Double) {
        let limit = Date() + seconds
        while process.isRunning && Date() < limit { usleep(50_000) }
    }
    if !late { wait(2) }
    if process.isRunning { process.terminate(); wait(2) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    if late { throw Failure(text: "tempo scaduto") }
    lock.lock(); defer { lock.unlock() }
    return output
}

func json(_ data: Data) throws -> Object {
    guard !data.isEmpty else { throw Failure(text: "nessuna risposta") }
    return try need(try? JSONSerialization.jsonObject(with: data) as? Object)
}

func readCodex() throws -> [Group] {
    var result: Object?
    _ = try run("codex", ["app-server"],
                first: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"quote_widget","version":"1.0.0"}}}"#) { line, input in
        guard let message = try? JSONSerialization.jsonObject(with: line) as? Object, let id = number(message["id"]) else { return false }
        if id == 1, message["result"] != nil {
            let next = #"{"jsonrpc":"2.0","method":"initialized"}"# + "\n" + #"{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":{}}"# + "\n"
            return (try? input.write(contentsOf: Data(next.utf8))) == nil
        }
        result = message["result"] as? Object
        return true
    }
    guard let answer = result else { throw Failure(text: "interrogazione fallita") }
    return try parseCodex(answer)
}

struct Source { let name: String; let read: () throws -> [Group] }
let sources = [
    // Opzioni leggere: niente impostazioni, hook, server MCP o sessioni salvate. /usage non chiama il modello.
    Source(name: "Claude") { try parseClaude(json(run("claude", ["-p", "/usage", "--output-format", "json", "--no-session-persistence",
        "--strict-mcp-config", "--setting-sources", "", "--model", "haiku", "--max-budget-usd", "0.01"]))) },
    Source(name: "Codex", read: readCodex),
    Source(name: "Antigravity") { try parseAgy(json(run("agy", ["usage", "--json"]))) },
]

/// Legge le fonti in parallelo e consegna i risultati sul thread principale.
func collect(skip: Set<String>, then: @escaping ([String: Reading]) -> Void) {
    let group = DispatchGroup(), lock = NSLock()
    var results: [String: Reading] = [:]
    for source in sources where !skip.contains(source.name) {
        DispatchQueue.global(qos: .utility).async(group: group) {
            let reading = parsed(source.read)
            lock.lock(); results[source.name] = reading; lock.unlock()
        }
    }
    group.notify(queue: .main) { then(results) }
}

// MARK: - Testi

func italian(_ format: String, _ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "it_IT"); f.dateFormat = format
    return f.string(from: date)
}
/// Quando si azzera: l'ora, con il giorno oltre le 20 ore e la data oltre i 6 giorni («dom» sarebbe ambiguo).
func when(_ date: Date?) -> String {
    guard let date = date else { return "" }
    let gap = date.timeIntervalSinceNow
    return gap <= 0 ? "azzerata" : italian(gap > 6 * 86400 ? "d MMM HH:mm" : gap > 20 * 3600 ? "EEE HH:mm" : "HH:mm", date)
}
/// Tempo che manca: «45 min», «3 h 40 min», «6 g 16 h».
func remaining(_ date: Date) -> String {
    let m = max(1, Int(date.timeIntervalSinceNow / 60))
    return m < 60 ? "\(m) min" : m < 1440 ? "\(m / 60) h \(m % 60) min" : "\(m / 1440) g \(m % 1440 / 60) h"
}
func dayTime(_ date: Date) -> String { italian(Calendar.current.isDateInToday(date) ? "HH:mm" : "EEE HH:mm", date) }

func longLabel(_ label: String) -> String {
    label.replacingOccurrences(of: "5h", with: "5 ore").replacingOccurrences(of: "7g", with: "7 giorni")
}

struct Tile {
    let name: String, full: String, quotas: [Quota], readAt: Date?, problem: String?
    var five: Quota? { quotas.first { $0.label == "5h" } }
    var week: Quota? { quotas.first { $0.label == "7g" } }
    /// Il numero grande: i 7 giorni, altrimenti la prima quota attiva.
    var main: Quota? { [week].compactMap { $0 }.first { !$0.disabled } ?? quotas.first { !$0.disabled } }

    /// Le quote in ordine di lettura: prima le 5 ore, poi il resto.
    var ordered: [Quota] { [five].compactMap { $0 } + quotas.filter { $0.label != "5h" } }
    /// Avviso di ritmo per la quota che finirebbe per prima; tace se una è già finita o la lettura è fallita.
    var warning: String? {
        guard problem == nil, let readAt = readAt, !quotas.contains(where: { !$0.disabled && $0.left == 0 }) else { return nil }
        let ends = ordered.compactMap { q in q.runsOut(read: readAt).map { (q, $0) } }.filter { $0.1 > Date() }
        return ends.min { $0.1 < $1.1 }.map { "A questo ritmo \(longLabel($0.0.label)) finite: \(when($0.1)) (stima)" }
    }

    var tip: String {
        var lines = [full]
        for q in ordered {
            let l = longLabel(q.label)
            lines.append(q.disabled ? "\(l): sospesa finché i 7 giorni sono esauriti"
                : "\(l): \(q.left)% rimasto" + (q.reset.map { ", si azzera " + italian("EEEE d MMMM, HH:mm", $0) } ?? ""))
        }
        if let warning = warning { lines.append(warning) }
        if let problem = problem { lines.append("Ultima lettura non riuscita: \(problem)") }
        if let readAt = readAt { lines.append("Letto: \(dayTime(readAt))") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Grafica

struct Palette {
    let bg, line, text, dim, track, ok, warn, bad: NSColor
    static func hex(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    init(_ v: [Int]) {
        let c = v.map(Palette.hex)
        (bg, line, text, dim, track, ok, warn, bad) = (c[0].withAlphaComponent(0.92), c[1], c[2], c[3], c[4], c[5], c[6], c[7])
    }
    static let dark = Palette([0x202020, 0x3A3A3A, 0xFFFFFF, 0xA8A8A8, 0x505050, 0x6CB8F0, 0xF0C35A, 0xFF8F85])
    static let light = Palette([0xF9F9F9, 0xDADADA, 0x1B1B1B, 0x5F5F5F, 0xE0E0E0, 0x0067C0, 0x9A6700, 0xC42B1C])
    /// Soglie delle statusline: giallo quando resta il 65% o meno, rosso dal 50% in giù.
    func level(_ left: Int) -> NSColor { left <= 50 ? bad : left <= 65 ? warn : ok }
}

func ring(_ q: Quota?, _ center: NSPoint, _ radius: CGFloat, _ width: CGFloat, _ c: Palette, track: NSColor? = nil, flipped: Bool = true) {
    func arc(_ percent: Int, _ color: NSColor) {
        let path = NSBezierPath(), sweep = 3.6 * CGFloat(percent)
        // In senso orario dall'alto; in una vista capovolta gli angoli crescono già in senso orario
        if flipped { path.appendArc(withCenter: center, radius: radius, startAngle: -90, endAngle: -90 + sweep) }
        else { path.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - sweep, clockwise: true) }
        path.lineWidth = width; path.lineCapStyle = .round
        color.setStroke(); path.stroke()
    }
    arc(100, track ?? c.track)
    if let q = q, !q.disabled, q.left > 0 { arc(q.left, c.level(q.left)) }
}

/// Immagine per la barra dei menu: per ogni servizio anelli (fuori 7 giorni, dentro 5 ore), nome e numero dei 7 giorni.
func barImage(_ tiles: [Tile]) -> NSImage {
    let nameFont = NSFont.systemFont(ofSize: 8, weight: .medium), numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    let cells: [(tile: Tile, name: String, value: String, width: CGFloat)] = tiles.map { t in
        let name = t.name == "Claude/GPT" ? "C/GPT" : t.name == "Antigravity" ? "Agy" : t.name
        let fiveOver = t.five.map { !$0.disabled && $0.left == 0 } ?? false
        let value = t.main.map { fiveOver && $0.left > 0 ? "5h: 0" : "\($0.left)%" } ?? "?"
        let width = max((name as NSString).size(withAttributes: [.font: nameFont]).width, (value as NSString).size(withAttributes: [.font: numberFont]).width)
        return (t, name, value, ceil(width))
    }
    let gap: CGFloat = 9, text: CGFloat = 21
    let width = cells.map { text + $0.width }.reduce(0, +) + gap * CGFloat(max(0, cells.count - 1))
    return NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
        // La barra segue lo sfondo della scrivania, non il tema: conta l'aspetto con cui viene disegnata
        let c = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? Palette.dark : .light
        let track = c.text.withAlphaComponent(0.25)
        var x: CGFloat = 0
        for cell in cells {
            let t = cell.tile, center = NSPoint(x: x + 9, y: 11)
            ring(t.week, center, 7.5, 2.5, c, track: track, flipped: false)
            ring(t.five, center, 3.75, 2.5, c, track: track, flipped: false)
            (cell.name as NSString).draw(at: NSPoint(x: x + text, y: 11), withAttributes: [.font: nameFont, .foregroundColor: c.text])
            let color = t.problem != nil ? c.warn : cell.value == "0%" || cell.value == "5h: 0" ? c.bad : c.text
            (cell.value as NSString).draw(at: NSPoint(x: x + text, y: 0), withAttributes: [.font: numberFont, .foregroundColor: color])
            x += text + cell.width + gap
        }
        return true
    }
}

final class PanelView: NSView {
    static let tile = NSSize(width: 88, height: 116), pad = NSSize(width: 14, height: 12)
    static let margin: CGFloat = 16, inner: CGFloat = 348, heading: CGFloat = 32 // vista dettagliata
    var tiles: [Tile] = [] { didSet { reload() } }
    var compact = false { didSet { reload() } }
    var inMenu = false // nel menu lo sfondo lo mette il sistema

    func reload() { layoutTips(); needsDisplay = true }

    var fitting: NSSize {
        if !compact {
            return NSSize(width: Self.inner + 2 * Self.margin, height: tiles.indices.last.map { frame($0).maxY } ?? Self.heading)
        }
        return NSSize(width: CGFloat(max(1, tiles.count)) * Self.tile.width + 2 * Self.pad.width, height: Self.tile.height + 2 * Self.pad.height)
    }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    private func height(_ t: Tile) -> CGFloat { 30 + 19 * CGFloat(t.quotas.count) + (t.warning == nil ? 0 : 17) + 7 }
    private func frame(_ i: Int) -> NSRect {
        if !compact {
            return NSRect(x: Self.margin, y: Self.heading + tiles[..<i].map(height).reduce(0, +), width: Self.inner, height: height(tiles[i]))
        }
        return NSRect(origin: NSPoint(x: Self.pad.width + CGFloat(i) * Self.tile.width, y: Self.pad.height), size: Self.tile)
    }
    private func layoutTips() {
        removeAllToolTips()
        for i in tiles.indices { addToolTip(frame(i), owner: self, userData: nil) }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(tiles.map(\.tip).joined(separator: "\n\n"))
    }
    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        tiles.indices.first { frame($0).contains(point) }.map { tiles[$0].tip } ?? ""
    }

    override func draw(_ dirty: NSRect) {
        let c = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? Palette.dark : .light
        if !inMenu {
            let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
            c.bg.setFill(); card.fill()
            c.line.setStroke(); card.stroke()
        }
        if !compact {
            let r = NSRect(x: Self.margin, y: 0, width: Self.inner, height: Self.heading)
            text("Quota rimanente", 19, r, .systemFont(ofSize: 11, weight: .medium), c.dim, .left)
            text(tiles.compactMap(\.readAt).max().map { "letta \(dayTime($0))" } ?? "lettura…", 19, r, .systemFont(ofSize: 11), c.dim, .right)
        }
        for (i, tile) in tiles.enumerated() { compact ? draw(tile, in: frame(i), c) : detail(tile, in: frame(i), c) }
    }

    /// Un blocco della vista dettagliata: nome, una riga per quota ed eventuale avviso di ritmo.
    private func detail(_ t: Tile, in r: NSRect, _ c: Palette) {
        c.line.setFill()
        NSRect(x: r.minX, y: r.minY, width: r.width, height: 1).fill()
        text(t.full, r.minY + 17, r, .systemFont(ofSize: 13, weight: .semibold), c.text, .left)
        if t.problem != nil {
            text(t.readAt.map { "dati \(dayTime($0))" } ?? "non letta", r.minY + 17, r, .systemFont(ofSize: 11), c.warn, .right)
        }
        let small = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        var y = r.minY + 37
        func column(_ x: CGFloat, _ width: CGFloat) -> NSRect { NSRect(x: r.minX + x, y: 0, width: width, height: 0) }
        for q in t.ordered {
            let ended = !q.disabled && q.left == 0
            text(longLabel(q.label), y, column(0, 62), small, c.dim, .left)
            bar(q, NSRect(x: r.minX + 64, y: y - 3, width: 100, height: 6), c)
            if !q.disabled {
                text("\(q.left)%", y, column(166, 40), .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), ended ? c.bad : c.text, .right)
            }
            let live = (q.reset ?? .distantPast) > Date()
            let reset = q.disabled ? "sospesa" : live ? "\(when(q.reset)) · \(remaining(q.reset!))" : when(q.reset)
            text(reset, y, column(210, Self.inner - 210), small, ended ? c.bad : c.dim, .right)
            y += 19
        }
        if let warning = t.warning { text(warning, y, r, .systemFont(ofSize: 11), c.warn, .left) }
    }

    /// Barra di quanto resta; la tacca segna il tempo che manca all'azzeramento.
    private func bar(_ q: Quota, _ r: NSRect, _ c: Palette) {
        c.track.setFill()
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
        guard !q.disabled else { return }
        if q.left > 0 {
            c.level(q.left).setFill()
            NSBezierPath(roundedRect: NSRect(x: r.minX, y: r.minY, width: max(6, r.width * CGFloat(q.left) / 100), height: r.height), xRadius: 3, yRadius: 3).fill()
        }
        if let time = q.timeLeft(Date()) {
            c.text.setFill()
            NSRect(x: r.minX + (r.width - 2) * CGFloat(time), y: r.minY - 3, width: 2, height: r.height + 6).fill()
        }
    }

    private func draw(_ t: Tile, in r: NSRect, _ c: Palette) {
        let center = NSPoint(x: r.midX, y: r.minY + 38)
        ring(t.week, center, 33, 6, c)
        ring(t.five, center, 24, 4, c)
        let empty = t.main?.left == 0
        text(t.main.map { String($0.left) } ?? "?", center.y, r, .monospacedDigitSystemFont(ofSize: 17, weight: .semibold), empty ? c.bad : c.text)
        text(t.name, r.minY + 90, r, .systemFont(ofSize: 13), c.text)
        let (sub, color) = subtitle(t, c)
        text(sub, r.minY + 107, r, .systemFont(ofSize: 11), color)
    }

    /// Sotto il nome: un problema di lettura, le 5 ore finite, altrimenti quando si azzera il numero mostrato.
    private func subtitle(_ t: Tile, _ c: Palette) -> (String, NSColor) {
        if t.problem != nil { return (t.readAt.map { "dati \(dayTime($0))" } ?? "non letta", c.warn) }
        if t.readAt == nil { return ("lettura…", c.dim) }
        if let five = t.five, !five.disabled, five.left == 0 { return ("5h: \(when(five.reset))", c.bad) }
        guard let main = t.main else { return ("sospesa", c.warn) }
        return ((main.label == "7g" ? "" : main.label + ": ") + when(main.reset), c.dim)
    }

    private func text(_ s: String, _ midY: CGFloat, _ r: NSRect, _ font: NSFont, _ color: NSColor,
                      _ align: NSTextAlignment = .center) {
        let style = NSMutableParagraphStyle()
        style.alignment = align; style.lineBreakMode = .byTruncatingTail
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let h = a.size().height
        a.draw(in: NSRect(x: r.minX, y: midY - h / 2, width: r.width, height: h))
    }
}

/// Unisce le nuove letture alle ultime buone: se una fonte fallisce il dato vecchio resta, segnato come tale.
struct Board {
    private var last: [String: (groups: [Group], at: Date)] = [:]
    private var problems: [String: Failure] = [:]
    var stopped: Set<String> { Set(problems.filter { $0.value.stop }.keys) }

    mutating func update(_ results: [String: Reading], at: Date) {
        for (name, reading) in results {
            switch reading {
            case .success(let groups): last[name] = (groups, at); problems[name] = nil
            case .failure(let failure): problems[name] = failure
            }
        }
    }
    var tiles: [Tile] {
        sources.flatMap { s -> [Tile] in
            let problem = problems[s.name]?.text
            guard let old = last[s.name] else { return [Tile(name: s.name, full: s.name, quotas: [], readAt: nil, problem: problem)] }
            return old.groups.map { Tile(name: $0.name.isEmpty ? s.name : $0.name, full: $0.name.isEmpty ? s.name : "\(s.name), \($0.name)",
                                         quotas: $0.quotas, readAt: old.at, problem: problem) }
        }
    }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menuView = PanelView() // pannello nel menu della barra
    private let view = PanelView()     // riquadro sulla scrivania, facoltativo
    private var appearanceWatch: NSKeyValueObservation?
    private var window: NSWindow!
    private var board = Board()
    private var timer: Timer?
    private var reading = false
    private var lastRead = Date.distantPast
    private let settings = UserDefaults.standard

    func applicationDidFinishLaunching(_ note: Notification) {
        view.compact = settings.bool(forKey: "compact")
        window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fitting), styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.allowsToolTipsWhenApplicationIsInactive = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = view
        window.delegate = self
        let menu = NSMenu()
        menu.delegate = self
        view.menu = menu
        let barMenu = NSMenu()
        barMenu.delegate = self
        barMenu.autoenablesItems = false
        item.menu = barMenu
        menuView.inMenu = true
        item.button?.imagePosition = .imageOnly
        appearanceWatch = item.button?.observe(\.effectiveAppearance) { [weak self] button, _ in
            // Solo se cambia davvero: assegnare l'immagine può notificare di nuovo lo stesso aspetto
            guard let self = self, self.barLook != button.effectiveAppearance.name else { return }
            DispatchQueue.main.async { self.drawBar() }
        }
        applyLevel()
        redraw()
        showDesktop()
        if let bar = item.button?.window {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: bar)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        visibilityChanged()
    }

    private var barLook: NSAppearance.Name?
    private func drawBar() {
        guard let button = item.button else { return }
        barLook = button.effectiveAppearance.name
        button.image = barImage(board.tiles)
        button.setAccessibilityLabel(board.tiles.map { "\($0.full): \($0.main.map { "\($0.left)%" } ?? "non letta")" }.joined(separator: ", "))
    }
    private func showDesktop() {
        if settings.bool(forKey: "desktop") { place(); window.orderFrontRegardless() } else { window.orderOut(nil) }
    }

    // Sulla scrivania: appena sopra le icone, sotto tutte le finestre.
    private func applyLevel() {
        window.level = settings.bool(forKey: "front") ? .floating : NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }

    /// Adatta la finestra al contenuto tenendo fermo l'angolo in alto a sinistra, sempre dentro uno schermo.
    @objc private func place() {
        let size = view.fitting
        let saved = settings.string(forKey: "topLeft").map(NSPointFromString)
        let screen = NSScreen.screens.first { s in saved.map { s.frame.contains($0) } ?? false } ?? NSScreen.screens.first
        guard let area = screen?.visibleFrame else { return }
        let corner = saved ?? NSPoint(x: area.maxX - size.width - 20, y: area.maxY - 20)
        let x = max(area.minX, min(corner.x, area.maxX - size.width))
        let y = max(area.minY, min(corner.y - size.height, area.maxY - size.height))
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }
    func windowDidMove(_ note: Notification) {
        guard NSEvent.pressedMouseButtons & 1 == 1 else { return } // solo se lo sposta l'utente
        settings.set(NSStringFromPoint(NSPoint(x: window.frame.minX, y: window.frame.maxY)), forKey: "topLeft")
    }

    // Se barra e riquadro sono nascosti (app a schermo intero, schermo spento) non gira nessun timer e non parte nessun CLI.
    func windowDidChangeOcclusionState(_ note: Notification) { visibilityChanged() }
    @objc private func visibilityChanged() {
        timer?.invalidate(); timer = nil
        guard [window, item.button?.window].contains(where: { $0?.occlusionState.contains(.visible) ?? false }) else { return }
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }
    private func tick() {
        redraw() // tempi mancanti e avvisi cambiano anche senza nuove letture
        if Date().timeIntervalSince(lastRead) >= refreshEvery - 5 { refresh(skip: board.stopped) }
    }
    private func redraw() {
        drawBar()
        for v in [view, menuView] { v.tiles = board.tiles }
        menuView.setFrameSize(menuView.fitting)
        if view.fitting != window.frame.size { place() }
    }
    private func refresh(skip: Set<String>) {
        if reading { return }
        reading = true
        let start = Date()
        lastRead = start
        collect(skip: skip) { [self] results in
            reading = false
            board.update(results, at: start)
            redraw()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === item.menu {
            redraw()
            let panel = NSMenuItem()
            panel.view = menuView
            menu.addItem(panel)
            menu.addItem(.separator())
        }
        let update = menu.addItem(withTitle: reading ? "Aggiornamento in corso…" : "Aggiorna ora", action: reading ? nil : #selector(refreshNow), keyEquivalent: "")
        update.target = self
        update.isEnabled = !reading
        func toggle(_ title: String, _ action: Selector, _ on: Bool) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.state = on ? .on : .off
        }
        let desktop = settings.bool(forKey: "desktop")
        toggle("Riquadro sulla scrivania", #selector(toggleDesktop), desktop)
        if desktop {
            toggle("Riquadro sempre in primo piano", #selector(toggleFront), settings.bool(forKey: "front"))
            toggle("Riquadro compatto", #selector(toggleCompact), view.compact)
        }
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Esci", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
    }
    @objc private func refreshNow() { refresh(skip: []) }
    @objc private func toggleDesktop() {
        settings.set(!settings.bool(forKey: "desktop"), forKey: "desktop")
        showDesktop()
    }
    @objc private func toggleCompact() {
        view.compact.toggle()
        settings.set(view.compact, forKey: "compact")
        redraw()
    }
    @objc private func toggleFront() {
        settings.set(!settings.bool(forKey: "front"), forKey: "front")
        applyLevel()
        showDesktop()
    }
}

// MARK: - Prove

func selfTest(_ dir: String) throws {
    func load(_ name: String) throws -> Object { try json(Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(name).json"))) }
    func expect(_ ok: Bool, _ what: String) { if !ok { print("ERRORE: \(what)"); exit(1) } }
    func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    var claude = try load("claude")
    let q = try parseClaude(claude, now: iso("2026-12-16T12:00:00Z"))[0].quotas
    expect(q.map(\.label) == ["5h", "7g"] && q.map(\.used) == [25, 65], "Claude: quote")
    expect(q[0].reset == iso("2026-12-16T14:00:00Z") && q[1].reset == iso("2026-12-20T20:00:00Z"), "Claude: azzeramento")
    expect(claudeReset("resets Jan 2, 12am (Europe/Rome)", now: iso("2026-12-30T12:00:00Z")) == iso("2027-01-01T23:00:00Z"), "Claude: cambio d'anno")
    expect(claudeReset("resets Feb 30, 1pm (Europe/Rome)", now: iso("2026-02-20T12:00:00Z")) == nil, "Claude: data impossibile")
    claude["num_turns"] = 1
    if case .failure(let f) = parsed({ try parseClaude(claude) }) { expect(f.stop, "Claude: sospensione") } else { expect(false, "Claude: consumo") }

    let codex = try parseCodex(need(load("codex")["result"] as? Object))[0].quotas
    expect(codex.map(\.label) == ["5h", "7g"] && codex.map(\.used) == [5, 45], "Codex: quote")
    expect(codex[0].reset == Date(timeIntervalSince1970: 1797444763), "Codex: azzeramento")

    let agy = try parseAgy(load("agy"))
    expect(agy.map(\.name) == ["Gemini", "Claude/GPT"] && agy.allSatisfy { $0.quotas.contains { $0.label == "7g" } }, "Antigravity: gruppi")

    expect(try quota("5h", 99.6, nil).used == 99, "99,6% non è finita")
    if case .success = parsed({ try parseAgy([:]) }) { expect(false, "risposta vuota accettata") }

    var board = Board()
    board.update(["Codex": .success([Group(name: "", quotas: codex)])], at: Date())
    board.update(["Codex": .failure(unexpected)], at: Date())
    let kept = board.tiles.first { $0.name == "Codex" }!
    expect(kept.main?.used == 45 && kept.problem != nil, "il dato vecchio resta, segnalato")
    // Ritmo: a metà delle 5 ore con l'80% usato finisce fra 37,5 minuti; con il 40% arriva in fondo
    let now = Date(), half = now + 2.5 * 3600
    let end = try quota("5h", 80, half).runsOut(read: now)
    expect(end.map { abs($0.timeIntervalSince(now) - 2250) < 1 } ?? false, "ritmo: fine prevista")
    expect(try quota("5h", 40, half).runsOut(read: now) == nil, "ritmo sostenibile")
    expect(try quota("7g Opus", 9, now + 6.9 * 86400).runsOut(read: now) == nil, "ritmo: troppo presto")
    print("self-test ok")
}

signal(SIGPIPE, SIG_IGN)
let args = CommandLine.arguments
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

if let dir = option("--self-test") {
    do { try selfTest(dir) } catch { print("ERRORE: \(error)"); exit(1) }
} else if args.contains("--text") || args.contains("--snapshot") {
    let start = Date()
    collect(skip: []) { results in
        var board = Board()
        board.update(results, at: start)
        board.tiles.forEach { print($0.tip + "\n") }
        if let path = option("--snapshot") {
            let view = PanelView()
            view.appearance = NSAppearance(named: args.contains("--light") ? .aqua : .darkAqua)
            view.compact = args.contains("--compact")
            view.tiles = board.tiles
            view.frame.size = view.fitting
            let bar = NSImageView(image: barImage(board.tiles))
            bar.appearance = view.appearance
            bar.frame.size = bar.image!.size
            let shown = args.contains("--bar") ? bar : view
            let image = shown.bitmapImageRepForCachingDisplay(in: shown.bounds)!
            shown.cacheDisplay(in: shown.bounds, to: image)
            try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
        exit(0)
    }
    RunLoop.main.run()
} else {
    let app = NSApplication.shared, delegate = App()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    app.run()
}
