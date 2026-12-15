import Cocoa

func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &value)
    return value
}

func symbol(_ text: String) -> String? {
    for raw in text.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" || $0 == "（" || $0 == "）" }) {
        let word = String(raw)
        if word.hasPrefix("HK"), let i = Int(word.dropFirst(2)), (1...99999).contains(i) {
            return String(format: "hk%05d", i)
        }
        if word.count == 6, word.allSatisfy(\.isNumber), let first = word.first {
            if "65".contains(first) { return "sh" + word }
            if "031".contains(first) { return "sz" + word }
            if "84".contains(first) || word.hasPrefix("920") { return "bj" + word }
        }
    }
    return nil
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
func detectTonghuashunCode() -> (code: String?, reason: String) {
    let candidates = NSWorkspace.shared.runningApplications.filter(isTonghuashunApp)
    // Prefer frontmost Tonghuashun if multiple exist.
    guard let app = candidates.first(where: { $0.isActive }) ?? candidates.first else {
        return (nil, "同花顺未运行")
    }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    let winObj = attr(root, "AXFocusedWindow") ?? attr(root, "AXMainWindow") ?? (attr(root, "AXWindows") as? [AXUIElement])?.first
    guard let winObj else {
        return (nil, "未找到同花顺窗口")
    }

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
        if depth > 11 { return }
        let role = attr(e, "AXRole") as? String
        if role == "AXToolbar" { return }

        if role == "AXTable" || role == "AXOutline" {
            if tableCode == nil, let selectedRows = attr(e, "AXSelectedRows") as? [AXUIElement], let row = selectedRows.first {
                tableCode = extractSymbolFromElement(row, 0)
            }
            return
        }

        if role == "AXStaticText",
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
    visit(winObj as! AXUIElement, 0)
    if let finalCode = code ?? tableCode {
        return (finalCode, "ok")
    }
    return (nil, "请切换到个股页或选中自选股")
}

private struct CacheKey: Hashable {
    let code: String
    let period: KlinePeriod
}

private struct CachedSeries {
    let fetchedAt: Date
    let name: String
    let bars: [Bar]
    let adjusted: Bool
    var strict: Bool
    var pivots: [Pivot]
    var zoneList: [Zone]
    var signalList: [Signal]
    var alert: LiveAlert?
}

@MainActor
class App: NSObject, NSApplicationDelegate {
    let status = NSMenuItem()
    let pinMenuItem = NSMenuItem(title: "允许被其他窗口覆盖", action: #selector(toggleAllowCover(_:)), keyEquivalent: "")
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let appMenu = NSMenu()
    let chartWindow = ChartWindowController()
    private lazy var onboarding = OnboardingWindowController()

    var autoFollow = true
    var period: KlinePeriod = .day
    var strictMode = false
    private var currentCode: String?
    private var lastRenderedKey: (code: String, period: KlinePeriod, strict: Bool, count: Int)?
    private var cache = [CacheKey: CachedSeries]()

    private func makeMenuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            var t = CGAffineTransform.identity
            t = t.translatedBy(x: rect.midX + 0.5, y: rect.midY + 0.5)
            t = t.rotated(by: -40.0 * .pi / 180.0)
            t = t.scaledBy(x: rect.width * 0.96, y: rect.height * 0.96)

            let body = CGMutablePath()
            body.move(to: CGPoint(x: -0.055, y: 0.265))
            body.addCurve(to: CGPoint(x: -0.095, y: 0.375), control1: CGPoint(x: -0.065, y: 0.32), control2: CGPoint(x: -0.085, y: 0.36))
            body.addCurve(to: CGPoint(x: -0.145, y: 0.255), control1: CGPoint(x: -0.125, y: 0.355), control2: CGPoint(x: -0.140, y: 0.30))
            body.addCurve(to: CGPoint(x: -0.455, y: 0.03), control1: CGPoint(x: -0.255, y: 0.21), control2: CGPoint(x: -0.395, y: 0.125))
            body.addCurve(to: CGPoint(x: 0.0, y: -0.185), control1: CGPoint(x: -0.30, y: -0.045), control2: CGPoint(x: -0.12, y: -0.095))
            body.addCurve(to: CGPoint(x: 0.455, y: 0.03), control1: CGPoint(x: 0.12, y: -0.095), control2: CGPoint(x: 0.30, y: -0.045))
            body.addCurve(to: CGPoint(x: 0.145, y: 0.255), control1: CGPoint(x: 0.395, y: 0.125), control2: CGPoint(x: 0.255, y: 0.21))
            body.addCurve(to: CGPoint(x: 0.095, y: 0.375), control1: CGPoint(x: 0.140, y: 0.30), control2: CGPoint(x: 0.125, y: 0.355))
            body.addCurve(to: CGPoint(x: 0.055, y: 0.265), control1: CGPoint(x: 0.085, y: 0.36), control2: CGPoint(x: 0.065, y: 0.32))
            body.addQuadCurve(to: CGPoint(x: -0.055, y: 0.265), control: CGPoint(x: 0.0, y: 0.245))
            body.closeSubpath()

            let tail = CGMutablePath()
            tail.move(to: CGPoint(x: 0.0, y: -0.185))
            tail.addCurve(to: CGPoint(x: 0.032, y: -0.46), control1: CGPoint(x: -0.006, y: -0.30), control2: CGPoint(x: 0.008, y: -0.39))

            if let b = body.copy(using: &t), let tl = tail.copy(using: &t) {
                ctx.addPath(b)
                ctx.addPath(tl)
                ctx.setStrokeColor(NSColor.black.cgColor)
                ctx.setLineWidth(1.35)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.strokePath()
            }
            return true
        }
        image.isTemplate = true
        return image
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

        let dst = URL(fileURLWithPath: "/Applications/MantaStock.app")
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: dst.path) {
                try fm.removeItem(at: dst)
            }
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
        if let btn = item.button {
            btn.image = makeMenuBarIcon()
            btn.title = ""
            btn.toolTip = "MantaStock · 缠论悬浮窗"
        }
        appMenu.addItem(status)
        appMenu.addItem(.separator())

        pinMenuItem.target = self
        pinMenuItem.state = chartWindow.isPinned ? .off : .on
        appMenu.addItem(pinMenuItem)
        appMenu.addItem(.separator())

        let items: [(String, Selector)] = [
            ("显示悬浮窗", #selector(showChart)),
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
            self?.pinMenuItem.state = pinned ? .off : .on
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
            self.lastRenderedKey = nil
            Task { await self.renderCurrentCode() }
        }
        chartWindow.onStrictChanged = { [weak self] newStrict in
            guard let self else { return }
            self.strictMode = newStrict
            self.lastRenderedKey = nil
            Task { await self.renderCurrentCode() }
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

    @objc func toggleAllowCover(_ sender: NSMenuItem) {
        let allowCover = (sender.state != .on)
        sender.state = allowCover ? .on : .off
        chartWindow.setAlwaysOnTop(!allowCover, notify: false)
    }

    @objc func showChart() {
        chartWindow.show()
    }

    @objc func toggleFollow(_ sender: NSMenuItem) {
        autoFollow.toggle()
        sender.title = autoFollow ? "暂停跟随同花顺" : "恢复跟随同花顺"
        if !autoFollow { setStatus("已暂停跟随同花顺") }
    }

    @objc func forceRefresh() {
        if let code = currentCode {
            cache.removeValue(forKey: CacheKey(code: code, period: period))
            lastRenderedKey = nil
            Task { await renderCurrentCode() }
        }
    }

    @objc func showOnboarding() {
        onboarding.present()
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }

    private func ensureAnalysis(for code: String, period: KlinePeriod) async -> CachedSeries? {
        let key = CacheKey(code: code, period: period)
        let ttl: TimeInterval = period.isIntraday ? 15 : 60
        if var cached = cache[key],
           Date().timeIntervalSince(cached.fetchedAt) < (cached.bars.isEmpty ? 15 : ttl) {
            if cached.bars.isEmpty {
                setStatus("行情不可用 · \(code)")
                return nil
            }
            if cached.strict != strictMode {
                let p = pens(cached.bars, strict: strictMode)
                let z = zones(Array(p.dropLast()))
                let sig = signals(p, z, bars: cached.bars)
                let al = liveAlert(bars: cached.bars, pivots: p, zones: z, signals: sig)
                cached.strict = strictMode
                cached.pivots = p
                cached.zoneList = z
                cached.signalList = sig
                cached.alert = al
                cache[key] = cached
            }
            return cached
        }

        setStatus("读取 \(code) \(period.label)…")
        chartWindow.setStatus("正在加载 \(code.uppercased()) \(period.label)…")
        do {
            let series = try await fetchSeries(code, period: period)
            let p = pens(series.bars, strict: strictMode)
            let z = zones(Array(p.dropLast()))
            let sig = signals(p, z, bars: series.bars)
            let al = liveAlert(bars: series.bars, pivots: p, zones: z, signals: sig)
            let entry = CachedSeries(
                fetchedAt: Date(),
                name: series.name,
                bars: series.bars,
                adjusted: series.adjusted,
                strict: strictMode,
                pivots: p,
                zoneList: z,
                signalList: sig,
                alert: al
            )
            cache[key] = entry
            return entry
        } catch {
            cache[key] = CachedSeries(
                fetchedAt: Date(),
                name: "",
                bars: [],
                adjusted: false,
                strict: strictMode,
                pivots: [],
                zoneList: [],
                signalList: [],
                alert: nil
            )
            setStatus("行情请求失败 · \(code) \(period.label)")
            chartWindow.setStatus("行情请求失败：\(code.uppercased()) \(period.label)")
            return nil
        }
    }

    private func renderCurrentCode() async {
        guard let code = currentCode else { return }
        guard let entry = await ensureAnalysis(for: code, period: period) else { return }
        if let last = lastRenderedKey,
           last.code == code && last.period == period && last.strict == strictMode && last.count == entry.bars.count {
            return
        }
        chartWindow.render(
            code: code,
            name: entry.name,
            period: period,
            adjusted: entry.adjusted,
            bars: entry.bars,
            pivots: entry.pivots,
            zones: entry.zoneList,
            signals: entry.signalList,
            alert: entry.alert
        )
        lastRenderedKey = (code, period, strictMode, entry.bars.count)
        let adjTag = entry.adjusted ? "前复权" : "未复权"
        let modeTag = strictMode ? "严" : "简"
        let title = entry.name.isEmpty ? code.uppercased() : "\(entry.name)(\(code.uppercased()))"
        let alertTag = entry.alert.map { " · \($0.tag)" } ?? ""
        setStatus("\(title) · \(period.label)(\(adjTag)/\(modeTag)) · \(entry.bars.count)根 · \(entry.pivots.count)笔 · \(entry.zoneList.count)中枢\(alertTag)")
    }

    func tick() async {
        guard AXIsProcessTrusted() else {
            setStatus("需要辅助功能权限")
            chartWindow.setStatus("请在「权限引导」中开启辅助功能权限")
            return
        }
        guard autoFollow else { return }
        let res = detectTonghuashunCode()
        guard let code = res.code else {
            if currentCode == nil {
                setStatus("等待同花顺 · \(res.reason)")
                chartWindow.setStatus("等待同花顺股票（\(res.reason)）")
            }
            return
        }
        if currentCode != code {
            currentCode = code
            lastRenderedKey = nil
        }
        await renderCurrentCode()
    }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = App()
    application.setActivationPolicy(.accessory)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
