import Cocoa

@MainActor private var prompted = false

@_cdecl("manta_selection")
public func selection(_ context: UnsafeMutableRawPointer,
                      _ reply: @escaping @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, Bool) -> Void) {
    Task { @MainActor in
        guard AXIsProcessTrusted() else {
            if !prompted {
                prompted = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            reply(context, "AX_PERMISSION_REQUIRED", false)
            return
        }
        let result = await detectTonghuashunCode()
        (result.code ?? result.reason).withCString { reply(context, $0, result.code != nil) }
    }
}

@_cdecl("manta_accessibility_granted")
public func accessibilityGranted() -> Bool {
    AXIsProcessTrusted()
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

// Draw the same monochrome SF Symbol as the original macOS menu bar item.
@_cdecl("manta_tray_icon")
public func trayIcon(_ pixels: UnsafeMutableRawPointer) -> Bool {
    guard let icon = NSImage(systemSymbolName: "chart.xyaxis.line", accessibilityDescription: "MantaStock"),
          let context = CGContext(data: pixels, width: 36, height: 36, bitsPerComponent: 8,
                                  bytesPerRow: 144, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    icon.draw(in: NSRect(x: 1, y: 1, width: 34, height: 34))
    return true
}
