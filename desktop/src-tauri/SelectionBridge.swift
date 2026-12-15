import Cocoa

@_cdecl("manta_selection")
public func selection(_ context: UnsafeMutableRawPointer,
                      _ reply: @escaping @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, Bool) -> Void) {
    Task { @MainActor in
        guard AXIsProcessTrusted() else {
            reply(context, "请在系统设置 → 隐私与安全性 → 辅助功能中允许 MantaStock", false)
            return
        }
        let result = await detectTonghuashunCode()
        (result.code ?? result.reason).withCString { reply(context, $0, result.code != nil) }
    }
}
