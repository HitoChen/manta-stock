import Cocoa

@MainActor
final class OnboardingWindowController: NSWindowController {
    private let headerLabel = NSTextField(labelWithString: "MantaStock 权限引导")
    private let subLabel = NSTextField(wrappingLabelWithString: "仅需开启「辅助功能」权限，即可自动跟随同花顺当前股票并在独立悬浮窗中渲染缠论 K 线。")

    private let axBadge = NSTextField(labelWithString: "")
    private let axBtn = NSButton(title: "去开启辅助功能", target: nil, action: nil)
    private let primaryBtn = NSButton(title: "重启 Chan 使权限生效", target: nil, action: nil)

    private var timer: Timer?

    init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 290),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "MantaStock · 权限引导"
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        buildUI(in: win)
        refreshStatus()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        refreshStatus()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        startPolling()
    }

    private func startPolling() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.window?.isVisible == true {
                    self.refreshStatus()
                } else {
                    self.timer?.invalidate()
                    self.timer = nil
                }
            }
        }
    }

    private func buildUI(in win: NSWindow) {
        let root = NSView(frame: win.contentRect(forFrameRect: win.frame))
        root.translatesAutoresizingMaskIntoConstraints = false
        win.contentView = root

        headerLabel.font = .systemFont(ofSize: 20, weight: .bold)
        subLabel.font = .systemFont(ofSize: 12.5)
        subLabel.textColor = .secondaryLabelColor

        let axCard = makeCard(
            title: "辅助功能权限",
            desc: "读取同花顺当前选中的股票代码（不再需要屏幕录制权限）。",
            badge: axBadge,
            button: axBtn,
            action: #selector(openAccessibility)
        )

        let tipBox = NSBox()
        tipBox.boxType = .custom
        tipBox.cornerRadius = 8
        tipBox.borderWidth = 0
        tipBox.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.08)
        tipBox.contentViewMargins = NSSize(width: 12, height: 10)

        let tipText = NSTextField(wrappingLabelWithString: "提示：授权后悬浮窗会自动跟随同花顺切换股票，无需截屏或匹配屏幕像素。")
        tipText.font = .systemFont(ofSize: 11.5)
        tipText.textColor = .secondaryLabelColor
        tipText.translatesAutoresizingMaskIntoConstraints = false
        tipBox.contentView?.addSubview(tipText)
        if let cv = tipBox.contentView {
            NSLayoutConstraint.activate([
                tipText.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                tipText.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                tipText.topAnchor.constraint(equalTo: cv.topAnchor),
                tipText.bottomAnchor.constraint(equalTo: cv.bottomAnchor)
            ])
        }

        let revealBtn = NSButton(title: "在访达中显示 Chan.app", target: self, action: #selector(revealApp))
        revealBtn.bezelStyle = .rounded

        let refreshBtn = NSButton(title: "重新检测", target: self, action: #selector(refreshStatus))
        refreshBtn.bezelStyle = .rounded

        primaryBtn.target = self
        primaryBtn.action = #selector(primaryAction)
        primaryBtn.bezelStyle = .rounded
        primaryBtn.keyEquivalent = "\r"

        let bottomBar = NSStackView(views: [revealBtn, NSView(), refreshBtn, primaryBtn])
        bottomBar.orientation = .horizontal
        bottomBar.spacing = 8
        bottomBar.alignment = .centerY

        let stack = NSStackView(views: [headerLabel, subLabel, axCard, tipBox, bottomBar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -18),
            axCard.widthAnchor.constraint(equalTo: stack.widthAnchor),
            tipBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bottomBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            subLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func makeCard(
        title: String,
        desc: String,
        badge: NSTextField,
        button: NSButton,
        action: Selector
    ) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderWidth = 1
        box.borderColor = NSColor.separatorColor
        box.fillColor = NSColor.controlBackgroundColor
        box.contentViewMargins = NSSize(width: 14, height: 12)

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13.5, weight: .semibold)
        badge.font = .systemFont(ofSize: 11.5, weight: .semibold)

        let topRow = NSStackView(views: [titleLbl, badge])
        topRow.orientation = .horizontal
        topRow.spacing = 8
        topRow.alignment = .centerY

        let descLbl = NSTextField(wrappingLabelWithString: desc)
        descLbl.font = .systemFont(ofSize: 11.5)
        descLbl.textColor = .secondaryLabelColor

        let leftStack = NSStackView(views: [topRow, descLbl])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 4

        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [leftStack, button])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false

        box.contentView?.addSubview(row)
        if let cv = box.contentView {
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                row.topAnchor.constraint(equalTo: cv.topAnchor),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor)
            ])
        }
        return box
    }

    @objc func refreshStatus() {
        let axOK = AXIsProcessTrusted()
        axBadge.stringValue = axOK ? "✓ 已授权" : "✗ 未授权"
        axBadge.textColor = axOK ? .systemGreen : .systemOrange
        axBtn.isEnabled = !axOK

        if axOK {
            headerLabel.stringValue = "权限已就绪"
            subLabel.stringValue = "悬浮窗已开始自动跟随同花顺当前股票渲染缠论 K 线。"
            primaryBtn.title = "完成并关闭"
        } else {
            headerLabel.stringValue = "Chan 权限引导"
            subLabel.stringValue = "仅需开启「辅助功能」权限，即可自动跟随同花顺当前股票并在独立悬浮窗中渲染缠论 K 线。"
            primaryBtn.title = "重启 Chan 使权限生效"
        }
    }

    @objc private func openAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    @objc private func primaryAction() {
        if AXIsProcessTrusted() {
            window?.close()
            return
        }
        let bundlePath = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
}
