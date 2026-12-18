import AppKit
import Combine
import SwiftUI

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = IslandModel()
    private var panel: NSPanel!
    private var subscriptions: Set<AnyCancellable> = []
    private var metrics = NotchMetrics()
    private var islandRect: CGRect = .zero
    private var pollTimer: Timer?
    private var outsideClicks: Any?
    private var pollInterval: TimeInterval = 0
    private var pendingHover: (value: Bool, since: Date)?
    private var idleDragCount = NSPasteboard(name: .drag).changeCount
    private var lastInside: Bool?
    private var dragFromIsland: Bool?
    private var wasButtonDown = false
    private var server: HookServer?
    private var media: MediaWatcher?
    private var volume: VolumeWatcher?
    private var brightness: BrightnessWatcher?
    private var battery: BatteryWatcher?
    private var downloads: DownloadsWatcher?
    private var lastBatteryPercent: Int?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { self?.model.frontmost = bundle }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPreferences() }
        }
        model.$pinned.removeDuplicates().sink { [weak self] pinned in
            guard let self, self.panel != nil else { return }
            if pinned {
                self.panel.makeKey()
                self.watchOutsideClicks()
            } else {
                self.stopWatchingOutsideClicks()
                if self.panel.isKeyWindow {
                    self.panel.orderOut(nil)
                    self.panel.orderFrontRegardless()
                }
            }
        }.store(in: &subscriptions)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.model.pinned, event.window === self.panel else { return event }
            self.model.pinned = false
            return nil
        }
        SettingsController.shared.onShow = { [weak self] in self?.model.pinned = false }
        buildPanel()
        layout()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        trackMouse()
        startServices()
        guard ProcessInfo.processInfo.environment["ISLE_DEBUG"] == "1" else { return }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.isle.capture"), object: nil, queue: .main) { [weak self] note in
            let tab = (note.object as? String).flatMap(HubTab.init(rawValue:))
            MainActor.assumeIsolated {
                guard let self else { return }
                if let pane = (note.object as? String)?.split(separator: ":").dropFirst().first, (note.object as? String)?.hasPrefix("settings:") == true {
                    SettingsController.shared.capture(pane: String(pane))
                } else if note.object as? String == "close" {
                    self.model.pinned = false
                } else if let tab {
                    self.model.hubTab = tab
                    self.model.pinned = true
                } else {
                    self.captureWindow()
                }
            }
        }
    }

    private func buildPanel() {
        panel = IslandPanel(contentRect: CGRect(x: 0, y: 0, width: 900, height: 640), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.acceptsMouseMovedEvents = true
    }

    private func layout() {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            metrics = NotchMetrics(width: screen.frame.width - left.width - right.width, height: screen.safeAreaInsets.top)
        } else {
            metrics = NotchMetrics(width: 185, height: max(24, NSStatusBar.system.thickness))
        }
        let size = panel.frame.size
        panel.setFrame(CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height, width: size.width, height: size.height), display: true)
        let root = VStack(spacing: 0) {
            IslandView(model: model, metrics: metrics)
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height)
        .ignoresSafeArea()
        .onPreferenceChange(IslandFrameKey.self) { [weak self] rect in
            MainActor.assumeIsolated {
                self?.islandRect = rect
                Log.write("island \(rect)")
            }
        }
        let hosting = NSHostingView(rootView: root)
        hosting.safeAreaRegions = []
        panel.contentView = hosting
        panel.orderFrontRegardless()
        Log.write("screen \(screen.frame) notch \(metrics.width)x\(metrics.height) panel \(panel.frame)")
    }

    private func captureWindow() {
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/isle-window.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        Log.write("captured \(url.path)")
    }

    private func watchOutsideClicks() {
        guard outsideClicks == nil else { return }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.pinned, self.dragFromIsland != true else { return }
                let frame = self.panel.frame
                let island = CGRect(x: frame.minX + self.islandRect.minX, y: frame.maxY - self.islandRect.maxY, width: self.islandRect.width, height: self.islandRect.height)
                if !island.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) { self.model.pinned = false }
            }
        }
    }

    private func stopWatchingOutsideClicks() {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }

    private func applyPreferences() {
        guard panel != nil else { return }
        let sharing: NSWindow.SharingType = Preferences.bool("hideFromCapture") ? .none : .readOnly
        if panel.sharingType != sharing { panel.sharingType = sharing }
    }

    private func trackMouse() {
        schedulePoll(every: 0.25)
    }

    private func schedulePoll(every interval: TimeInterval) {
        guard interval != pollInterval else { return }
        pollInterval = interval
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func poll() {
        let mouse = NSEvent.mouseLocation
        let frame = panel.frame
        let island = CGRect(x: frame.minX + islandRect.minX, y: frame.maxY - islandRect.maxY, width: islandRect.width, height: islandRect.height)
        let buttonDown = NSEvent.pressedMouseButtons & 1 != 0
        let dragCount = NSPasteboard(name: .drag).changeCount
        if !buttonDown { idleDragCount = dragCount }
        let dragging = buttonDown && dragCount != idleDragCount
        if !dragging { dragFromIsland = nil } else if dragFromIsland == nil { dragFromIsland = lastInside == true }

        let dropZone = island.insetBy(dx: -120, dy: -60)
        let targeting = dragging && dragFromIsland == false && (dropZone.contains(mouse) || (model.dropTargeting && island.insetBy(dx: -8, dy: -8).contains(mouse)))
        if targeting != model.dropTargeting {
            model.dropTargeting = targeting
            Log.write("drop targeting \(targeting) mouse \(mouse)")
        }

        let inside = !dragging && island.insetBy(dx: -4, dy: -4).contains(mouse)
        let passThrough = !(inside || targeting)
        if panel.ignoresMouseEvents != passThrough { panel.ignoresMouseEvents = passThrough }
        let near = island.insetBy(dx: -160, dy: -160).contains(mouse)
        schedulePoll(every: near || buttonDown || model.hovering || model.pinned || model.dropTargeting ? 0.05 : 0.25)
        if inside != lastInside {
            lastInside = inside
            Log.write("inside \(inside) mouse \(mouse) island \(island)")
        }

        let outside = !island.insetBy(dx: -8, dy: -8).contains(mouse)
        if model.pinned, buttonDown, outside, dragFromIsland != true, !wasButtonDown { model.pinned = false }
        wasButtonDown = buttonDown
        guard !(buttonDown && model.hovering && !inside) else { return }
        if inside == model.hovering {
            pendingHover = nil
        } else {
            if pendingHover?.value != inside { pendingHover = (inside, Date()) }
            if let pending = pendingHover, Date().timeIntervalSince(pending.since) >= (inside ? 0.06 : 0.24) {
                model.hovering = inside
                pendingHover = nil
            }
        }
    }

    private func startServices() {
        applyPreferences()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            SettingsController.shared.prepare()
        }
        Shelf.prune(olderThan: Preferences.int("shelf.keepDays"))
        model.reloadShelf()
        Sections.clipboard.start(model: model)
        let env = ProcessInfo.processInfo.environment
        let port = UInt16(env["ISLE_PORT"] ?? "") ?? 47431
        let tokens = env["ISLE_TOKEN"].map { Set([$0]) } ?? HookTokens.accepted
        server = HookServer(port: port, tokens: tokens) { [weak self] body, exchange in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return exchange.respond(Data()) }
                    AgentCenter.handle(body, model: model, exchange: exchange)
                }
            }
        }
        server?.start()

        media = MediaWatcher { [weak self] playing in
            MainActor.assumeIsolated {
                let hidden = Preferences.bool("music.hideBrowsers") && Preferences.browsers.contains(playing?.sourceBundleID ?? "")
                self?.model.music = hidden ? nil : playing
            }
        }
        media?.start()
        volume = VolumeWatcher { [weak self] value, muted in
            MainActor.assumeIsolated { if Preferences.alert("levels") { self?.model.show(.volume(value, muted: muted)) } }
        }
        volume?.onDeviceChange = { [weak self] name, bluetooth in
            MainActor.assumeIsolated { self?.outputChanged(to: name, bluetooth: bluetooth) }
        }
        volume?.start()
        if Preferences.alert("downloads") {
            downloads = DownloadsWatcher { [weak self] url in
                MainActor.assumeIsolated { self?.model.show(.download(url), for: 4) }
            }
            downloads?.start()
        }
        brightness = BrightnessWatcher { [weak self] value in
            MainActor.assumeIsolated { if Preferences.alert("levels") { self?.model.show(.brightness(value)) } }
        }
        brightness?.start()
        battery = BatteryWatcher { [weak self] state, pluggedIn in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.battery = state
                if pluggedIn, Preferences.alert("charging") { self.model.show(.charging(state.percent), for: 2.4) }
                if let previous = self.lastBatteryPercent, !state.onAC, Preferences.alert("battery"),
                   [20, 10].contains(where: { previous > $0 && state.percent <= $0 }) {
                    self.model.show(.lowBattery(state.percent), for: 5)
                }
                self.lastBatteryPercent = state.percent
            }
        }
        battery?.start()

        Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshUsage()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                var wait = self?.model.timer.flatMap { $0.isPaused ? nil : min(30, max(0.2, $0.remaining(at: Date()))) } ?? 30
                if case .until(let end, _)? = self?.model.awake { wait = min(wait, max(0.2, end.timeIntervalSinceNow)) }
                try? await Task.sleep(for: .seconds(wait), tolerance: .milliseconds(100))
                guard let self else { return }
                self.model.expireSessions()
                Sections.checkUpcoming(self.model)
                if case .until(let end, _) = self.model.awake, end <= Date() { self.model.awake = .off }
                guard let timer = self.model.timer, !timer.isPaused, timer.remaining(at: Date()) <= 0 else { continue }
                self.model.timer = nil
                NSSound(named: Preferences.string("timer.sound"))?.play()
            }
        }
    }

    private func outputChanged(to name: String, bluetooth: Bool) {
        guard Preferences.alert("audio") else { return }
        guard bluetooth else { return model.show(.audioOutput(name), for: 3) }
        Task { @MainActor in
            let json = await Task.detached { Sections.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"]) }.value
            let devices = Sections.parseBluetooth(Data(json.utf8))
            self.model.devices = devices
            let match = devices.first { $0.name == name } ?? devices.first { name.contains($0.name) || $0.name.contains(name) }
            let symbol = match?.symbol == "airpods" || name.lowercased().contains("airpods") ? "airpods.pro" : "headphones"
            self.model.show(.headphones(name: name, symbol: symbol, parts: match?.parts.map(\.percent) ?? []), for: 4)
        }
    }

    private func refreshUsage() async {
        if !Preferences.bool("agents.limits") {
            model.usage.fiveHour = nil
            model.usage.week = nil
        } else if let limits = await Task.detached(operation: { await UsageSource.limits() }).value {
            model.usage.fiveHour = limits.0
            model.usage.week = limits.1
            model.usage.updatedAt = Date()
        }
        model.usage.days = await Task.detached { TokenLedger.shared.daily() }.value
    }

    func applicationWillTerminate(_ notification: Notification) {
        media?.stop()
        for request in model.requests { request.reply(.passThrough) }
        server?.drain(timeout: 0.3)
    }
}

@main
enum Main {
    static func main() {
        Preferences.register()
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--snapshot"), arguments.count > flag + 1 {
            MainActor.assumeIsolated { Snapshots.render(to: URL(fileURLWithPath: arguments[flag + 1])) }
            return
        }
        if let flag = arguments.firstIndex(of: "--host"), arguments.count > flag + 1, let pid = Int32(arguments[flag + 1]) {
            print(HostResolver.appBundle(of: pid) ?? "none")
            return
        }
        if arguments.contains("--tokens") {
            for day in TokenLedger.shared.daily() { print(day.day.formatted(date: .numeric, time: .omitted), day.tokens) }
            return
        }
        if arguments.contains("--selftest") {
            let ok = MainActor.assumeIsolated { SelfTest.run() }
            exit(ok ? 0 : 1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = MainActor.assumeIsolated { AppDelegate() }
        app.delegate = delegate
        app.run()
    }
}

enum Log {
    private static let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Isle.log")

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        guard let data = "\(stamp) \(line)\n".data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
