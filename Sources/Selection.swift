import Cocoa

func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &value)
    return value
}



// Accept attached names, punctuation, market prefixes and exchange suffixes.
// Never take six digits out of a longer identifier or decimal price.
private let tickerPattern = try! NSRegularExpression(
    pattern: #"(?i)(?<![a-z0-9])(?<![0-9]\.)(?:(hk|sh|sz|bj)[. :：-]*)?([0-9]{1,6})(?:\.(hk|sh|sz|bj))?(?![a-z0-9]|\.[0-9])"#
)

func symbol(_ text: String) -> String? {
    let string = text as NSString
    for match in tickerPattern.matches(in: text, range: NSRange(location: 0, length: string.length)) {
        func group(_ i: Int) -> String {
            let range = match.range(at: i)
            return range.location == NSNotFound ? "" : string.substring(with: range).lowercased()
        }
        let digits = group(2)
        let market = group(1).isEmpty ? group(3) : group(1)
        if market == "hk", digits.count <= 5, let n = Int(digits), n > 0 {
            return String(format: "hk%05d", n)
        }
        guard digits.count == 6, let first = digits.first else { continue }
        if ["sh", "sz", "bj"].contains(market) { return market + digits }
        guard market.isEmpty else { continue }
        if "65".contains(first) { return "sh" + digits }
        if "031".contains(first) { return "sz" + digits }
        if "84".contains(first) || digits.hasPrefix("920") { return "bj" + digits }
    }
    return nil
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
