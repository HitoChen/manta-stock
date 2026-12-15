import Cocoa

func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &value)
    return value
}

private let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/Chan.log")

private func appendLog(_ message: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    if FileManager.default.fileExists(atPath: logURL.path) {
        if let fh = try? FileHandle(forWritingTo: logURL) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        }
    } else {
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: logURL)
    }
}

private func isTonghuashunApp(_ app: NSRunningApplication) -> Bool {
    if let bid = app.bundleIdentifier?.lowercased() {
        if bid.contains("10jqka") || bid.contains("hexin") { return true }
    }
    if let name = app.localizedName, name.contains("同花顺") {
        return true
    }
    return false
}

/// Reads the currently displayed or selected stock code from Tonghuashun Mac (any edition, even if not frontmost).
@MainActor
func detectTonghuashunCode() async -> (code: String?, reason: String) {
    let candidates = NSWorkspace.shared.runningApplications.filter(isTonghuashunApp)
    // Prefer frontmost Tonghuashun if multiple exist.
    guard let app = candidates.first(where: { $0.isActive }) ?? candidates.first else {
        return (nil, "同花顺未运行")
    }
    return await readSelection(pid: app.processIdentifier)
}

// Nonisolated async work keeps synchronous Accessibility IPC off the UI thread.
private func readSelection(pid: pid_t) async -> (code: String?, reason: String) {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.4)
    let winObj = attr(root, "AXFocusedWindow") ?? attr(root, "AXMainWindow") ?? (attr(root, "AXWindows") as? [AXUIElement])?.first
    guard let winObj, CFGetTypeID(winObj) == AXUIElementGetTypeID() else {
        return (nil, "未找到同花顺窗口")
    }

    let window = winObj as! AXUIElement
    let titleCode = (attr(window, "AXTitle") as? String).flatMap(symbol)
    var focusedCode: String?
    var code: String?
    var tableCode: String?

    func extractSymbolFromElement(_ e: AXUIElement, _ depth: Int) -> String? {
        if depth > 5 { return nil }
        for key in ["AXValue", "AXTitle", "AXDescription"] {
            if let s = attr(e, key) as? String, let ticker = symbol(s) {
                return ticker
            }
        }
        for child in attr(e, "AXChildren") as? [AXUIElement] ?? [] {
            if let ticker = extractSymbolFromElement(child, depth + 1) {
                return ticker
            }
        }
        return nil
    }

    func visit(_ e: AXUIElement, _ depth: Int) {
        if depth > 11 || focusedCode != nil { return }
        let role = attr(e, "AXRole") as? String
        if role == "AXToolbar" { return }

        if role == "AXTable" || role == "AXOutline" {
            if let row = (attr(e, "AXSelectedRows") as? [AXUIElement])?.first,
               let selected = extractSymbolFromElement(row, 0) {
                if attr(e, "AXFocused") as? Bool == true { focusedCode = selected }
                if tableCode == nil { tableCode = selected }
            }
            return
        }

        if code == nil, role == "AXStaticText",
           let t = attr(e, "AXValue") as? String,
           let ticker = symbol(t) {
            code = ticker
        }

        if role == "AXScrollArea" {
            // Only inspect tables inside scroll areas for selected watchlist rows.
            for child in attr(e, "AXChildren") as? [AXUIElement] ?? [] {
                let childRole = attr(child, "AXRole") as? String
                if childRole == "AXTable" || childRole == "AXOutline" {
                    visit(child, depth + 1)
                }
            }
            return
        }

        for child in attr(e, "AXChildren") as? [AXUIElement] ?? [] {
            visit(child, depth + 1)
        }
    }
    visit(window, 0)
    if let finalCode = focusedCode ?? titleCode ?? code ?? tableCode {
        return (finalCode, "ok")
    }
    return (nil, "请切换到个股页或选中自选股")
}

@MainActor
class App: NSObject, NSApplicationDelegate {
    let status = NSMenuItem()
    let pinMenuItem = NSMenuItem(title: "置顶悬浮窗", action: #selector(togglePinned(_:)), keyEquivalent: "")
    lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let appMenu = NSMenu()
    let chartWindow = ChartWindowController()
    private lazy var onboarding = OnboardingWindowController()

    var autoFollow = true
    var period: KlinePeriod = .day
    var strictMode = false
    private var currentCode: String?
    private let loader = SeriesLoader()
    private var displayed: (key: SeriesKey, series: FeedSeries)?
    private var misses = 0
    private var selectionGeneration = 0

    private func configureMenus() {
        item.autosaveName = "MantaStockChart"
        item.isVisible = true
        if let button = item.button {
            if let icon = NSImage(systemSymbolName: "chart.xyaxis.line", accessibilityDescription: "MantaStock") {
                icon.isTemplate = true
                button.image = icon
            } else {
                button.title = "K"
            }
            button.toolTip = "MantaStock · 缠论悬浮窗"
        }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
        let aboutTitle = "关于 MantaStock  \(version)"
        let app = NSMenu()
        for menu in [app, appMenu] {
            menu.addItem(withTitle: aboutTitle, action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "").target = NSApp
            menu.addItem(.separator())
        }
        let main = NSMenu()
        main.addItem(withTitle: "MantaStock", action: nil, keyEquivalent: "").submenu = app
        app.addItem(withTitle: "在当前屏幕居中显示 K 线", action: #selector(showChart), keyEquivalent: "1").target = self
        app.addItem(withTitle: "权限引导…", action: #selector(showOnboarding), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 MantaStock", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出 MantaStock", action: #selector(quit), keyEquivalent: "q").target = self
        let windows = NSMenu(title: "窗口")
        main.addItem(withTitle: "窗口", action: nil, keyEquivalent: "").submenu = windows
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }

    private func promptMoveToApplicationsIfNeeded() -> Bool {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") else { return false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "建议将 MantaStock 移至「应用程序」文件夹"
        alert.informativeText = "当前正在从安装包磁盘映像中运行。移入 /Applications 后可避免推出安装包后失效，并保持辅助功能权限长期有效。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "移入应用程序并重启")
        alert.addButton(withTitle: "暂不移动")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        let dst = URL(fileURLWithPath: "/Applications").appendingPathComponent(Bundle.main.bundleURL.lastPathComponent)
        let fm = FileManager.default
        do {
            try fm.copyItem(at: Bundle.main.bundleURL, to: dst)
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            task.arguments = ["-n", dst.path]
            try task.run()
            NSApp.terminate(nil)
            return true
        } catch {
            let errAlert = NSAlert(error: error)
            errAlert.runModal()
            return false
        }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        if promptMoveToApplicationsIfNeeded() { return }
        configureMenus()
        loader.onEvent = { [weak self] event in self?.handleSeries(event) }
        appMenu.addItem(status)
        appMenu.addItem(.separator())

        pinMenuItem.target = self
        pinMenuItem.state = chartWindow.isPinned ? .on : .off
        appMenu.addItem(pinMenuItem)
        appMenu.addItem(.separator())

        let items: [(String, Selector)] = [
            ("在当前屏幕居中显示 K 线", #selector(showChart)),
            ("隐藏 K 线窗口", #selector(hideChart)),
            ("暂停跟随同花顺", #selector(toggleFollow(_:))),
            ("刷新当前股票", #selector(forceRefresh)),
            ("权限引导…", #selector(showOnboarding)),
            ("退出", #selector(quit))
        ]
        for (label, sel) in items {
            let mi = appMenu.addItem(withTitle: label, action: sel, keyEquivalent: "")
            mi.target = self
        }
        item.menu = appMenu

        chartWindow.onPinChanged = { [weak self] pinned in
            self?.pinMenuItem.state = pinned ? .on : .off
        }

        chartWindow.onMoreClicked = { [weak self] anchor in
            guard let self else { return }
            self.appMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleAppActivated),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        chartWindow.onPeriodChanged = { [weak self] newPeriod in
            guard let self else { return }
            self.period = newPeriod
            self.loadCurrent()
        }
        chartWindow.onStrictChanged = { [weak self] newStrict in
            guard let self else { return }
            self.strictMode = newStrict
            if let displayed = self.displayed {
                let message = self.chartWindow.chartView.statusMessage
                self.render(displayed.key, displayed.series)
                if let message { self.chartWindow.setStatus(message) }
            }
        }

        chartWindow.show()

        if !AXIsProcessTrusted() {
            onboarding.present()
        }

        Task {
            while true {
                await tick()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func setStatus(_ text: String) {
        if status.title != text {
            status.title = text
            appendLog(text)
        }
    }

    @objc func handleAppActivated() {
        chartWindow.ensureOnTopIfPinned()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        chartWindow.show()
        return true
    }

    @objc func togglePinned(_ sender: NSMenuItem) {
        chartWindow.setAlwaysOnTop(!chartWindow.isPinned)
        chartWindow.show()
    }

    @objc func showChart() {
        // Let the status menu finish tracking before ordering windows.
        DispatchQueue.main.async { [weak self] in
            self?.chartWindow.show(centerOnCurrentScreen: true)
        }
    }

    @objc func hideChart() {
        chartWindow.window?.orderOut(nil)
    }

    @objc func toggleFollow(_ sender: NSMenuItem) {
        autoFollow.toggle()
        sender.title = autoFollow ? "暂停跟随同花顺" : "恢复跟随同花顺"
        selectionGeneration += 1
        loader.stop()
        if !autoFollow {
            showStatus("已暂停跟随同花顺")
        } else {
            misses = 0
            showStatus("正在识别同花顺股票…")
        }
    }

    @objc func forceRefresh() {
        loadCurrent(force: true)
    }

    @objc func showOnboarding() {
        onboarding.present()
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }

    private func showStatus(_ text: String, clear: Bool = false) {
        if clear { displayed = nil }
        setStatus(text)
        chartWindow.setStatus(text, clearChart: clear)
    }

    private func loadCurrent(force: Bool = false) {
        guard let code = currentCode else { return }
        loader.select(SeriesKey(code: code, period: period), force: force)
    }

    private func handleSeries(_ event: SeriesLoader.Event) {
        switch event {
        case let .loading(key, clear):
            let message = "正在加载 \(key.code.uppercased()) \(key.period.label)…"
            if clear || displayed == nil { showStatus(message, clear: clear) }
        case let .ready(key, series):
            displayed = (key, series)
            render(key, series)
        case let .failed(key, delay, error):
            let next = autoFollow ? "\(delay) 秒后重试" : "请手动刷新"
            let reason = error is Failure ? "行情数据异常" : "行情请求失败"
            showStatus("\(key.code.uppercased()) \(key.period.label) \(reason) · \(next)")
        }
    }

    private func render(_ key: SeriesKey, _ entry: FeedSeries) {
        let code = key.code, period = key.period
        let pivots = pens(entry.bars, strict: strictMode)
        let zoneList = zones(Array(pivots.dropLast()))
        let signalList = signals(pivots, zoneList, bars: entry.bars)
        let alert = liveAlert(bars: entry.bars, pivots: pivots, zones: zoneList, signals: signalList)
        chartWindow.render(
            code: code,
            name: entry.name,
            period: period,
            adjusted: entry.adjusted,
            bars: entry.bars,
            pivots: pivots,
            zones: zoneList,
            signals: signalList,
            alert: alert
        )
        let adjTag = entry.adjusted ? "前复权" : "未复权"
        let modeTag = strictMode ? "严" : "简"
        let title = entry.name.isEmpty ? code.uppercased() : "\(entry.name)(\(code.uppercased()))"
        let alertTag = alert.map { " · \($0.tag)" } ?? ""
        if !autoFollow { showStatus("已暂停跟随同花顺"); return }
        setStatus("\(title) · \(period.label)(\(adjTag)/\(modeTag)) · \(entry.bars.count)根 · \(pivots.count)笔 · \(zoneList.count)中枢\(alertTag)")
    }

    func tick() async {
        guard autoFollow else { return }
        guard AXIsProcessTrusted() else {
            loader.stop()
            showStatus("请在「权限引导」中开启辅助功能权限")
            return
        }
        let generation = selectionGeneration
        let res = await detectTonghuashunCode()
        guard generation == selectionGeneration else { return }
        guard let code = res.code else {
            misses += 1
            // Ignore momentary gaps during navigation, flag longer ones.
            if currentCode == nil || misses >= 3 {
                loader.stop()
                showStatus("等待同花顺 · \(res.reason)")
            }
            return
        }
        misses = 0
        currentCode = code
        loadCurrent()
    }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = App()
    application.setActivationPolicy(.regular)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
