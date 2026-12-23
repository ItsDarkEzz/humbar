import AppKit
import EventKit

struct ClipItem: Identifiable, Equatable {
    enum Content {
        case text(String)
        case image(NSImage)
    }

    let id = UUID()
    let content: Content
    let date: Date
    let sourceBundleID: String?

    static func == (a: ClipItem, b: ClipItem) -> Bool { a.id == b.id }

    var text: String? {
        if case .text(let value) = content { return value }
        return nil
    }
}

struct CalendarSnapshot: Equatable {
    enum Access: Equatable { case unknown, granted, denied }

    struct Event: Equatable, Identifiable {
        let id: String
        let title: String
        let start: Date
        var end: Date = .distantFuture
        let allDay: Bool
        var color: CGColor? = nil
    }

    struct Reminder: Equatable, Identifiable {
        let id: String
        let title: String
        let due: Date?
    }

    var access: Access = .unknown
    var events: [Event] = []
    var reminders: [Reminder] = []
}

struct DeviceBattery: Equatable, Identifiable {
    let name: String
    let symbol: String
    let parts: [(label: String, percent: Int)]
    var charging = false

    var id: String { name }

    static func == (a: DeviceBattery, b: DeviceBattery) -> Bool {
        a.name == b.name && a.charging == b.charging && a.parts.map(\.percent) == b.parts.map(\.percent)
    }
}

@MainActor
enum Sections {
    static let clipboard = ClipboardWatcher()
    static let store = EKEventStore()

    static func refresh(_ tab: HubTab, model: IslandModel) {
        guard !Snapshots.active else { return }
        switch tab {
        case .calendar: refreshCalendar(model)
        case .shortcuts: refreshShortcuts(model)
        case .power: refreshDevices(model)
        default: break
        }
    }

    static func refreshCalendar(_ model: IslandModel) {
        Task { @MainActor in
            let events = (try? await store.requestFullAccessToEvents()) ?? false
            let reminders = (try? await store.requestFullAccessToReminders()) ?? false
            guard events || reminders else {
                model.calendar = CalendarSnapshot(access: .denied)
                return
            }
            var snapshot = CalendarSnapshot(access: .granted)
            if events {
                let now = Date()
                let end = Calendar.current.date(byAdding: .day, value: 2, to: Calendar.current.startOfDay(for: now)) ?? now
                let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
                snapshot.events = store.events(matching: predicate)
                    .sorted { $0.startDate < $1.startDate }
                    .prefix(5)
                    .map { .init(id: $0.eventIdentifier ?? UUID().uuidString, title: $0.title ?? "", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay, color: $0.calendar.cgColor) }
            }
            if reminders {
                let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
                let found: [CalendarSnapshot.Reminder] = await withCheckedContinuation { continuation in
                    store.fetchReminders(matching: predicate) { items in
                        let mapped = (items ?? []).map { item in
                            CalendarSnapshot.Reminder(id: item.calendarItemIdentifier, title: item.title ?? "", due: item.dueDateComponents?.date)
                        }
                        continuation.resume(returning: mapped)
                    }
                }
                snapshot.reminders = Array(found.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }.prefix(5))
            }
            model.calendar = snapshot
        }
    }

    private static var announced = Set<String>()

    private struct Upcoming { let id: String; let title: String; let start: Date }
    private static var upcoming: [Upcoming] = []
    private static var upcomingUntil = Date.distantPast
    private static var storeObserver: NSObjectProtocol?

    /// Runs every 30 s, so it reads a one-hour cache; EventKit is asked again only hourly or when a calendar changes.
    static func checkUpcoming(_ model: IslandModel) {
        guard Preferences.alert("calendar"), EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        let now = Date()
        if storeObserver == nil {
            storeObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
                MainActor.assumeIsolated { upcomingUntil = .distantPast }
            }
        }
        if now.addingTimeInterval(5 * 60) > upcomingUntil {
            let until = now.addingTimeInterval(65 * 60)
            let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-60), end: until, calendars: nil)
            upcoming = store.events(matching: predicate).filter { !$0.isAllDay }.map {
                Upcoming(id: ($0.eventIdentifier ?? $0.title ?? "") + "\($0.startDate.timeIntervalSince1970)", title: $0.title ?? "Событие", start: $0.startDate)
            }
            upcomingUntil = until
        }
        for event in upcoming where event.start >= now.addingTimeInterval(-60) && event.start <= now.addingTimeInterval(5 * 60) {
            guard announced.insert(event.id).inserted else { continue }
            let minutes = max(0, Int((event.start.timeIntervalSince(now) / 60).rounded()))
            model.show(.eventSoon(title: event.title, minutes: minutes), for: 6)
            return
        }
    }

    static func complete(_ reminder: CalendarSnapshot.Reminder, model: IslandModel) {
        guard let item = store.calendarItem(withIdentifier: reminder.id) as? EKReminder else { return }
        item.isCompleted = true
        try? store.save(item, commit: true)
        refreshCalendar(model)
    }

    static func refreshShortcuts(_ model: IslandModel) {
        Task.detached {
            let names = run("/usr/bin/shortcuts", ["list"]).split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            await MainActor.run { model.shortcutNames = names }
        }
    }

    static func runShortcut(_ name: String, model: IslandModel) {
        model.runningShortcut = name
        Task.detached {
            _ = run("/usr/bin/shortcuts", ["run", name])
            await MainActor.run { if model.runningShortcut == name { model.runningShortcut = nil } }
        }
    }

    static func refreshDevices(_ model: IslandModel) {
        Task.detached {
            let json = run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])
            let devices = parseBluetooth(Data(json.utf8))
            await MainActor.run { model.devices = devices }
        }
    }

    nonisolated static func parseBluetooth(_ data: Data) -> [DeviceBattery] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var result: [DeviceBattery] = []
        for controller in controllers {
            for entry in controller["device_connected"] as? [[String: Any]] ?? [] {
                for (name, raw) in entry {
                    guard let info = raw as? [String: Any] else { continue }
                    let fields: [(String, String)] = [("device_batteryLevelLeft", "Л"), ("device_batteryLevelRight", "П"), ("device_batteryLevelCase", "Кейс"), ("device_batteryLevelMain", "")]
                    let parts = fields.compactMap { key, label -> (label: String, percent: Int)? in
                        guard let text = info[key] as? String, let value = Int(text.filter(\.isNumber)) else { return nil }
                        return (label, value)
                    }
                    guard !parts.isEmpty else { continue }
                    let kind = (info["device_minorType"] as? String ?? "").lowercased()
                    let symbol = kind.contains("headphone") || name.lowercased().contains("airpods") ? "airpods"
                        : kind.contains("keyboard") ? "keyboard"
                        : kind.contains("mouse") ? "magicmouse"
                        : kind.contains("trackpad") ? "rectangle.and.hand.point.up.left"
                        : "dot.radiowaves.left.and.right"
                    result.append(DeviceBattery(name: name, symbol: symbol, parts: parts))
                }
            }
        }
        return result
    }

    nonisolated static func run(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

@MainActor
final class ClipboardWatcher {
    private var lastCount = NSPasteboard.general.changeCount
    private var timer: Timer?
    private static let skipped: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"]

    func start(model: IslandModel) {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self, weak model] _ in
            MainActor.assumeIsolated {
                guard let self, let model else { return }
                self.poll(model)
            }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll(_ model: IslandModel) {
        let board = NSPasteboard.general
        guard board.changeCount != lastCount else { return }
        guard Preferences.bool("clipboard.enabled") else { lastCount = board.changeCount; return }
        lastCount = board.changeCount
        let types = Set((board.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: Self.skipped) else { return }
        let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let content: ClipItem.Content
        if let text = board.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content = .text(text)
        } else if let image = NSImage(pasteboard: board) {
            content = .image(image)
        } else {
            return
        }
        let item = ClipItem(content: content, date: Date(), sourceBundleID: source)
        if let text = item.text { model.clips.removeAll { $0.text == text } }
        model.clips.insert(item, at: 0)
        let limit = max(5, Preferences.int("clipboard.limit"))
        if model.clips.count > limit { model.clips.removeLast(model.clips.count - limit) }
    }

    func copy(_ item: ClipItem, model: IslandModel) {
        let board = NSPasteboard.general
        board.clearContents()
        switch item.content {
        case .text(let text): board.setString(text, forType: .string)
        case .image(let image): board.writeObjects([image])
        }
        lastCount = board.changeCount
        model.clips.removeAll { $0.id == item.id }
        model.clips.insert(item, at: 0)
    }
}
