import Cocoa

func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &value)
    return value
}

// Accept attached names, punctuation, market prefixes and exchange suffixes.
// Never take digits out of a longer identifier or decimal price.
private let tickerPattern = try! NSRegularExpression(
    pattern: #"(?i)(?<![a-z0-9])(?<![0-9]\.)(?:(hk|sh|sz|bj)[. :：-]*)?([0-9]{1,6})(?:\.(hk|sh|sz|bj))?(?![a-z0-9]|\.[0-9])"#
)

func symbol(_ text: String, allowLeadingZeroHK5: Bool = false) -> String? {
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
        if allowLeadingZeroHK5, market.isEmpty, digits.count == 5, digits.hasPrefix("0"), let n = Int(digits), n > 0 {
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

struct BrokerProfile {
    let displayName: String
    let bundleTokens: [String]
    let nameTokens: [String]
    let allowLeadingZeroHK5: Bool
}

private let supportedBrokers: [BrokerProfile] = [
    BrokerProfile(
        displayName: "同花顺",
        bundleTokens: ["10jqka", "hexin"],
        nameTokens: ["同花顺"],
        allowLeadingZeroHK5: false
    ),
    BrokerProfile(
        displayName: "富途牛牛",
        bundleTokens: ["futu", "moomoo"],
        nameTokens: ["富途", "moomoo"],
        allowLeadingZeroHK5: true
    ),
    BrokerProfile(
        displayName: "老虎证券",
        bundleTokens: ["itiger", "tigerbrokers", "tigertrade"],
        nameTokens: ["老虎", "tiger trade"],
        allowLeadingZeroHK5: true
    ),
    BrokerProfile(
        displayName: "东方财富",
        bundleTokens: ["eastmoney", "emstock"],
        nameTokens: ["东方财富"],
        allowLeadingZeroHK5: true
    ),
    BrokerProfile(
        displayName: "大智慧",
        bundleTokens: ["dzh", "com.gw."],
        nameTokens: ["大智慧"],
        allowLeadingZeroHK5: false
    ),
    BrokerProfile(
        displayName: "雪球",
        bundleTokens: ["xueqiu", "snowball"],
        nameTokens: ["雪球"],
        allowLeadingZeroHK5: true
    ),
]

private func matchBroker(_ app: NSRunningApplication) -> BrokerProfile? {
    let bid = app.bundleIdentifier?.lowercased() ?? ""
    let name = app.localizedName?.lowercased() ?? ""
    for profile in supportedBrokers {
        if profile.bundleTokens.contains(where: { bid.contains($0) }) ||
           profile.nameTokens.contains(where: { name.contains($0) }) {
            return profile
        }
    }
    return nil
}

@MainActor private var lastActiveBrokerPid: pid_t = 0

/// Reads the currently displayed or selected stock code from supported macOS trading apps
/// (同花顺、富途牛牛/moomoo、老虎证券、东方财富、大智慧、雪球).
@MainActor
func detectTonghuashunCode() async -> (code: String?, reason: String) {
    let candidates: [(app: NSRunningApplication, profile: BrokerProfile)] =
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let profile = matchBroker(app) else { return nil }
            return (app, profile)
        }

    guard !candidates.isEmpty else {
        lastActiveBrokerPid = 0
        return (nil, "未运行看盘软件（支持同花顺/富途/老虎/东财/大智慧/雪球）")
    }

    let chosen: (app: NSRunningApplication, profile: BrokerProfile)
    if let active = candidates.first(where: { $0.app.isActive }) {
        lastActiveBrokerPid = active.app.processIdentifier
        chosen = active
    } else if let remembered = candidates.first(where: { $0.app.processIdentifier == lastActiveBrokerPid }) {
        chosen = remembered
    } else {
        chosen = candidates[0]
        lastActiveBrokerPid = chosen.app.processIdentifier
    }

    return await readSelection(pid: chosen.app.processIdentifier, profile: chosen.profile)
}

// Nonisolated async work keeps synchronous Accessibility IPC off the UI thread.
private func readSelection(pid: pid_t, profile: BrokerProfile) async -> (code: String?, reason: String) {
    let hk5 = profile.allowLeadingZeroHK5
    func parse(_ text: String) -> String? { symbol(text, allowLeadingZeroHK5: hk5) }

    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.4)
    let winObj = attr(root, "AXFocusedWindow") ?? attr(root, "AXMainWindow") ?? (attr(root, "AXWindows") as? [AXUIElement])?.first
    guard let winObj, CFGetTypeID(winObj) == AXUIElementGetTypeID() else {
        return (nil, "未找到\(profile.displayName)窗口")
    }

    let window = winObj as! AXUIElement
    let titleCode = (attr(window, "AXTitle") as? String).flatMap(parse)
    var focusedCode: String?
    var code: String?
    var tableCode: String?

    func extractSymbolFromElement(_ e: AXUIElement, _ depth: Int) -> String? {
        if depth > 5 { return nil }
        let role = attr(e, "AXRole") as? String
        if role == "AXTable" || role == "AXOutline" {
            if let row = (attr(e, "AXSelectedRows") as? [AXUIElement])?.first {
                return extractSymbolFromElement(row, depth + 1)
            }
            return nil
        }
        if role == "AXList", let selected = (attr(e, "AXSelectedChildren") as? [AXUIElement])?.first {
            return extractSymbolFromElement(selected, depth + 1)
        }
        for key in ["AXValue", "AXTitle", "AXDescription"] {
            if let s = attr(e, key) as? String, let ticker = parse(s) {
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

    // Fast path: check currently focused element directly (works well for watchlists & Electron/Qt apps).
    if let focusedEl = attr(root, "AXFocusedUIElement"), CFGetTypeID(focusedEl) == AXUIElementGetTypeID() {
        focusedCode = extractSymbolFromElement(focusedEl as! AXUIElement, 0)
    }

    var visited = 0
    let maxNodes = 260

    func visit(_ e: AXUIElement, _ depth: Int) {
        if depth > 11 || focusedCode != nil || visited >= maxNodes { return }
        visited += 1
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

        if code == nil,
           role == "AXStaticText" || role == "AXHeading" || role == "AXTextField" || role == "AXLink" {
            for key in ["AXValue", "AXTitle"] {
                if let t = attr(e, key) as? String, let ticker = parse(t) {
                    code = ticker
                    break
                }
            }
        }

        if role == "AXScrollArea" {
            // Inspect tables and web areas inside scroll areas (supports both native tables & Electron views).
            for child in attr(e, "AXChildren") as? [AXUIElement] ?? [] {
                let childRole = attr(child, "AXRole") as? String
                if childRole == "AXTable" || childRole == "AXOutline" || childRole == "AXWebArea" {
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
        return (finalCode, "跟随\(profile.displayName)")
    }
    return (nil, "\(profile.displayName)：请切换到个股页或选中自选股")
}
