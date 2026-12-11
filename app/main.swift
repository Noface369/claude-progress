// Claude Progress: a menu bar app that shows how far along each of Claude's jobs is.
// It reads the job files that `cprog` writes to ~/.claude-progress/projects and works out
// the percentage and time left live. Build with ../build.sh.

import AppKit
import SwiftUI
@preconcurrency import UserNotifications

// MARK: - Job files

struct Step: Decodable, Hashable {
    let name: String
    let adj: Double?
    let status: String
    let started: Double?
    let ended: Double?
    let paused: Double?
    let pct: Double?
    let skipped: Bool?
}

struct JobAlert: Decodable, Hashable {
    let seq: Double
    let kind: String
    let text: String
}

struct Job: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let state: String
    let note: String?
    let ask: String?
    let waitingSince: Double?
    let bg: Bool?
    let created: Double
    let updated: Double
    let finished: Double?
    let steps: [Step]
    let alert: JobAlert?

    var isOpen: Bool { state != "done" }
}

// MARK: - Percentage and time left

struct Reading {
    var percent: Double = 0      // 0...1
    var remaining: Double? = nil // seconds of work left
    var stepNumber = 0
    var current: String? = nil
    var workedSeconds: Double = 0
}

func reading(_ job: Job, now: Double) -> Reading {
    var r = Reading()
    let weights = job.steps.map { max($0.adj ?? 5, 0.5) }
    let total = weights.reduce(0, +)
    var doneWeight = 0.0

    // How this job's finished steps compared with their estimates.
    var actual = 0.0, planned = 0.0
    for (i, s) in job.steps.enumerated() where s.status == "done" {
        doneWeight += weights[i]
        if let a = s.started, let e = s.ended, s.skipped != true {
            let took = max(e - a - (s.paused ?? 0), 0)
            r.workedSeconds += took
            actual += took
            planned += weights[i] * 60
        }
    }
    r.stepNumber = job.steps.filter { $0.status == "done" }.count
    if job.state == "done" {
        r.percent = 1
        return r
    }
    let pace = planned > 120 ? min(max(actual / planned, 0.5), 2.5) : 1.0

    var left = 0.0
    if let i = job.steps.firstIndex(where: { $0.status == "active" }) {
        let s = job.steps[i]
        r.stepNumber = i + 1
        r.current = s.name
        var elapsed = now - (s.started ?? now) - (s.paused ?? 0)
        if job.state == "waiting", let since = job.waitingSince { elapsed -= now - since }
        elapsed = max(elapsed, 0)
        r.workedSeconds += elapsed
        let expected = weights[i] * 60 * pace
        var fraction: Double
        if let p = s.pct, p > 0 {
            fraction = min(p / 100, 0.99)
            left += (p >= 3 && elapsed > 20) ? elapsed * (100 - p) / p : max(expected - elapsed, 0)
        } else {
            fraction = min(elapsed / expected, 0.95)
            left += max(expected - elapsed, expected * 0.15)
        }
        doneWeight += weights[i] * fraction
    }
    for (i, s) in job.steps.enumerated() where s.status == "todo" {
        left += weights[i] * 60 * pace
    }
    r.percent = total > 0 ? min(doneWeight / total, 0.99) : 0
    r.remaining = left
    return r
}

/// Estimates round to 5 minutes; `exact` is for time already spent.
func duration(_ seconds: Double, exact: Bool = false) -> String {
    let m = Int((seconds / 60).rounded(exact ? .toNearestOrAwayFromZero : .up))
    if seconds < 60 { return "under a minute" }
    if m < 60 { return "\(m >= 10 && !exact ? (m + 2) / 5 * 5 : m) min" }
    let h = m / 60, rest = (m % 60 + 4) / 5 * 5
    return rest == 0 || rest == 60 ? "\(rest == 60 ? h + 1 : h) h" : "\(h) h \(rest) min"
}

let clock: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "h:mm a"
    return f
}()

func clockTime(_ t: Double) -> String { clock.string(from: Date(timeIntervalSince1970: t)) }

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published var jobs: [Job] = []
    @Published var now = Date().timeIntervalSince1970
    var onChange: (() -> Void)?

    private let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CPROG_HOME"]
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude-progress").path)
        .appendingPathComponent("projects")
    private var shownAlerts: [String: Double] = [:]
    private var primed = false
    private var timer: Timer?

    init() {
        refresh()
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    var open: [Job] { jobs.filter(\.isOpen) }
    var finished: [Job] { jobs.filter { !$0.isOpen } }

    func refresh() {
        now = Date().timeIntervalSince1970
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var list: [Job] = []
        for f in files where f.pathExtension == "json" {
            if let data = try? Data(contentsOf: f), let job = try? decoder.decode(Job.self, from: data) {
                list.append(job)
            }
        }
        // Finished jobs stay for a day, then drop off the list (the file stays until cleared).
        list = list.filter { $0.isOpen || now - ($0.finished ?? $0.updated) < 86_400 }
        list.sort { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            return a.isOpen ? a.created > b.created : (a.finished ?? 0) > (b.finished ?? 0)
        }
        if list != jobs { jobs = list }

        for job in list {
            guard let a = job.alert, a.seq > (shownAlerts[job.id] ?? 0) else { continue }
            shownAlerts[job.id] = a.seq
            if primed && now - a.seq < 120 { notify(job, a) }
        }
        primed = true
        onChange?()
    }

    private func rank(_ j: Job) -> Int {
        switch j.state {
        case "waiting": return 0
        case "done": return 2
        default: return 1
        }
    }

    func remove(_ job: Job) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(job.id + ".json"))
        refresh()
    }

    func clearFinished() {
        for job in jobs where !job.isOpen { remove(job) }
    }

    private func notify(_ job: Job, _ a: JobAlert) {
        let title = a.kind == "done" ? "Done: \(job.name)" : "Needs you: \(job.name)"
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else {
                appleScriptNotification(title: title, body: a.text)
                return
            }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = a.text
            c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(job.id)-\(a.seq)", content: c, trigger: nil)) { error in
                if error != nil { appleScriptNotification(title: title, body: a.text) }
            }
        }
    }
}

/// Backup when the app isn't allowed to post its own notifications.
nonisolated func appleScriptNotification(title: String, body: String) {
    func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "display notification \(q(body)) with title \(q(title)) sound name \"Glass\""]
    try? p.run()
}

// MARK: - Views

struct StateChip: View {
    let job: Job
    var body: some View {
        let (text, color): (String, Color) = {
            switch job.state {
            case "waiting": return ("Needs you", .orange)
            case "done": return ("Done", .green)
            default: return job.bg == true ? ("Running", .purple) : ("Working", .blue)
            }
        }()
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
    }
}

struct JobRow: View {
    let job: Job
    let now: Double
    let remove: () -> Void
    @State private var showSteps = expandSteps

    var body: some View {
        let r = reading(job, now: now)
        let tint: Color = job.state == "waiting" ? .orange : (job.bg == true ? .purple : .blue)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(job.name).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                StateChip(job: job)
            }
            HStack(spacing: 8) {
                Bar(value: r.percent, color: tint)
                Text("\(Int(r.percent * 100))%")
                    .font(.callout.monospacedDigit().weight(.medium))
                    .frame(width: 38, alignment: .trailing)
            }
            Text(stepLine(r)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                Text(timeLine(r)).font(.callout)
                    .foregroundStyle(job.state == "waiting" ? Color.orange : Color.primary)
                    .lineLimit(2)
                Spacer()
                Button(showSteps ? "Hide steps" : "Steps") { showSteps.toggle() }
                    .buttonStyle(.link).font(.callout)
            }
            if showSteps { StepList(job: job, now: now) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu { Button("Remove from list", action: remove) }
    }

    private func stepLine(_ r: Reading) -> String {
        var s = "Step \(r.stepNumber) of \(job.steps.count)"
        if let c = r.current { s += ": \(c)" }
        if let n = job.note, !n.isEmpty { s += " · \(n)" }
        return s
    }

    private func timeLine(_ r: Reading) -> String {
        if job.state == "waiting" {
            let since = job.waitingSince.map { " since \(clockTime($0))" } ?? ""
            if let ask = job.ask, !ask.isEmpty { return "Waiting on you\(since): \(ask)" }
            return "Waiting on you\(since)"
        }
        guard let left = r.remaining else { return "" }
        var s = "About \(duration(left)) left · done around \(clockTime(now + left))"
        if now - job.updated > 1800 { s += " · no update for \(duration(now - job.updated))" }
        return s
    }
}

struct Bar: View {
    let value: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(color).frame(width: value > 0 ? max(g.size.width * value, 6) : 0)
            }
        }
        .frame(height: 7)
    }
}

struct StepList: View {
    let job: Job
    let now: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(job.steps.enumerated()), id: \.offset) { _, s in
                HStack(spacing: 6) {
                    Image(systemName: s.status == "done" ? "checkmark.circle.fill"
                          : s.status == "active" ? "circle.inset.filled" : "circle")
                        .foregroundStyle(s.status == "done" ? Color.green : s.status == "active" ? Color.blue : Color.secondary)
                    Text(s.name).lineLimit(1)
                    Spacer()
                    Text(minutes(s)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.callout)
            }
        }
        .padding(.top, 2)
    }

    private func minutes(_ s: Step) -> String {
        if s.status == "done", s.skipped != true, let a = s.started, let e = s.ended {
            return "took " + duration(max(e - a - (s.paused ?? 0), 0), exact: true)
        }
        if s.status == "active", let p = s.pct { return "\(Int(p))%" }
        if s.status == "todo", let m = s.adj { return "~" + duration(m * 60) }
        return ""
    }
}

struct DoneRow: View {
    let job: Job
    let now: Double
    let remove: () -> Void
    var body: some View {
        let r = reading(job, now: now)
        HStack {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(job.name).lineLimit(1)
            Spacer()
            Text("\(job.finished.map(clockTime) ?? "") · took \(duration(r.workedSeconds, exact: true))")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .contextMenu { Button("Remove from list", action: remove) }
    }
}

struct Panel: View {
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Claude Progress").font(.title3.weight(.semibold))
                Spacer()
                Text(headline).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()

            if store.jobs.isEmpty {
                Text("Nothing running. When Claude starts a job, it shows up here.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(14)
            }
            ForEach(store.open.prefix(8)) { job in
                JobRow(job: job, now: store.now) { store.remove(job) }
                Divider()
            }
            if !store.finished.isEmpty {
                Text("Done today").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 2)
                ForEach(store.finished.prefix(6)) { job in
                    DoneRow(job: job, now: store.now) { store.remove(job) }
                }
                Spacer().frame(height: 6)
                Divider()
            }

            HStack {
                Button("Clear finished") { store.clearFinished() }
                    .disabled(store.finished.isEmpty)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 400)
    }

    private var headline: String {
        let waiting = store.open.filter { $0.state == "waiting" }.count
        let running = store.open.count - waiting
        var parts: [String] = []
        if running > 0 { parts.append("\(running) running") }
        if waiting > 0 { parts.append("\(waiting) need\(waiting == 1 ? "s" : "") you") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Menu bar

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let store = Store()
    var item: NSStatusItem!
    let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading

        let host = NSHostingController(rootView: Panel().environmentObject(store))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient

        store.onChange = { [weak self] in self?.updateButton() }
        updateButton()

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func updateButton() {
        guard let button = item?.button else { return }
        let open = store.open
        let waiting = open.filter { $0.state == "waiting" }
        let symbol: String
        var title = ""
        if !waiting.isEmpty {
            symbol = "hand.raised.fill"
            title = waiting.count == 1 ? "Needs you" : "\(waiting.count) need you"
        } else if open.count == 1 {
            symbol = "hammer.fill"
            title = "\(Int(reading(open[0], now: store.now).percent * 100))%"
        } else if open.count > 1 {
            symbol = "hammer.fill"
            title = "\(open.count) jobs"
        } else {
            symbol = "hammer"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Claude Progress")
        image?.isTemplate = true
        button.image = image
        let newTitle = title.isEmpty ? "" : " " + title
        if button.title != newTitle { button.title = newTitle }
    }

    @objc func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            store.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // Show notifications even while the panel is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

var expandSteps = false

/// `ClaudeProgress --snapshot out.png` saves a picture of the panel (for checking the layout).
@MainActor func snapshot(to path: String) {
    _ = NSApplication.shared
    let host = NSHostingView(rootView: Panel().environmentObject(Store())
        .background(Color(nsColor: .windowBackgroundColor)))
    host.appearance = NSAppearance(named: .darkAqua)
    host.frame.size = host.fittingSize
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

MainActor.assumeIsolated {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
        expandSteps = args.contains("--steps")
        snapshot(to: args[i + 1])
        exit(0)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
