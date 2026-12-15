use windows::{
    Win32::{
        Foundation::CloseHandle,
        System::{Com::*, Threading::*},
        UI::{Accessibility::*, WindowsAndMessaging::*},
    },
    core::PWSTR,
};

fn ticker(s: &str) -> Option<String> {
    let text = s.to_ascii_lowercase();
    for token in text.split(|c: char| !c.is_ascii_alphanumeric() && c != '.') {
        let (m, d) = if let Some(m) = ["hk", "sh", "sz", "bj"]
            .into_iter()
            .find(|m| token.starts_with(m))
        {
            (m, &token[2..])
        } else {
            ("", token)
        };
        if !d.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        if m == "hk" && (1..=5).contains(&d.len()) {
            return Some(format!("hk{d:0>5}"));
        }
        if d.len() != 6 || m == "hk" {
            continue;
        }
        let market = match m {
            "" if d.starts_with(['5', '6']) => "sh",
            "" if d.starts_with(['0', '1', '3']) => "sz",
            "" if d.starts_with(['4', '8']) || d.starts_with("920") => "bj",
            "" => continue,
            _ => m,
        };
        return Some(format!("{market}{d}"));
    }
    None
}

// Only inspect the focused control and title of a foreground THS process.
pub fn selection() -> Result<String, String> {
    unsafe {
        let win = GetForegroundWindow();
        let mut pid = 0;
        GetWindowThreadProcessId(win, Some(&mut pid));
        let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
            .map_err(|_| "请激活同花顺")?;
        let mut buf = [0u16; 1024];
        let mut size = buf.len() as u32;
        let result = QueryFullProcessImageNameW(
            handle,
            PROCESS_NAME_WIN32,
            PWSTR(buf.as_mut_ptr()),
            &mut size,
        );
        let _ = CloseHandle(handle);
        result.map_err(|_| "无法识别前台程序")?;
        let path = String::from_utf16_lossy(&buf[..size as usize]).to_lowercase();
        if !matches!(
            path.rsplit('\\').next(),
            Some("hexin.exe" | "ths.exe" | "同花顺.exe")
        ) {
            return Err("等待同花顺前台窗口".into());
        }
        if CoInitializeEx(None, COINIT_MULTITHREADED).is_ok() {
            let focused = (|| {
                let ui: IUIAutomation =
                    CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).ok()?;
                let element = ui.GetFocusedElement().ok()?;
                if element.CurrentProcessId().ok()? as u32 != pid {
                    return None;
                }
                ticker(&element.CurrentName().ok()?.to_string())
            })();
            CoUninitialize();
            if let Some(code) = focused {
                return Ok(code);
            }
        }
        let len = GetWindowTextW(win, &mut buf);
        ticker(&String::from_utf16_lossy(&buf[..len as usize]))
            .ok_or("未识别代码，可手动输入".into())
    }
}
