import Cocoa

@_cdecl("manta_selection")
public func selection(_ context: UnsafeMutableRawPointer,
                      _ reply: @escaping @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, Bool) -> Void) {
    Task { @MainActor in
        guard AXIsProcessTrusted() else {
            reply(context, "AX_PERMISSION_REQUIRED", false)
            return
        }
        let result = await detectTonghuashunCode()
        (result.code ?? result.reason).withCString { reply(context, $0, result.code != nil) }
    }
}

// Only open System Settings in response to an explicit button press.
@_cdecl("manta_accessibility_settings")
public func accessibilitySettings(_ reveal: Bool) {
    DispatchQueue.main.async {
        if reveal {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        } else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
