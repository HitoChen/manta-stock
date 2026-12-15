use windows::{
    Win32::{
        Foundation::CloseHandle,
        System::{Com::*, Threading::*},
        UI::{Accessibility::*, WindowsAndMessaging::*},
    },
    core::PWSTR,
};

fn ticker(s: &str, allow_hk5: bool) -> Option<String> {
    let text = s.to_ascii_lowercase();
    for token in text.split(|c: char| !c.is_ascii_alphanumeric() && c != '.') {
        let (m, d) = if let Some(m) = ["hk", "sh", "sz", "bj"]
            .into_iter()
            .find(|m| token.starts_with(m))
        {
            (m, &token[2..])
        } else if let Some(m) = [".hk", ".sh", ".sz", ".bj"]
            .into_iter()
            .find(|m| token.ends_with(m))
        {
            (&m[1..], &token[..token.len() - 3])
        } else {
            ("", token)
        };
        let d = d.trim_start_matches('.');
        if !d.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        if m == "hk" && (1..=5).contains(&d.len()) {
            return Some(format!("hk{d:0>5}"));
        }
        if allow_hk5 && m.is_empty() && d.len() == 5 && d.starts_with('0') {
            return Some(format!("hk{d}"));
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

// Inspect the focused control and title of supported foreground trading clients.
pub fn selection() -> Result<String, String> {
    unsafe {
        let win = GetForegroundWindow();
        let mut pid = 0;
        GetWindowThreadProcessId(win, Some(&mut pid));
        let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
            .map_err(|_| "请激活看盘软件")?;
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
        let exe = path.rsplit('\\').next().unwrap_or("");
        let allow_hk5 = match exe {
            "hexin.exe" | "ths.exe" | "同花顺.exe" | "dzh2.exe" | "dzh365.exe" | "dzh.exe"
            | "大智慧.exe" => false,
            "futunn.exe" | "ftnn.exe" | "moomoo.exe" | "富途牛牛.exe" | "tigertrade.exe"
            | "tiger.exe" | "老虎国际.exe" | "老虎证券.exe" | "mainfree.exe" | "eastmoney.exe"
            | "emstock.exe" | "东方财富.exe" | "xueqiu.exe" | "雪球.exe" => true,
            _ => return Err("等待看盘软件前台窗口（同花顺/富途/老虎/东财/大智慧/雪球）".into()),
        };
        if CoInitializeEx(None, COINIT_MULTITHREADED).is_ok() {
            let focused = (|| {
                let ui: IUIAutomation =
                    CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).ok()?;
                let element = ui.GetFocusedElement().ok()?;
                if element.CurrentProcessId().ok()? as u32 != pid {
                    return None;
                }
                ticker(&element.CurrentName().ok()?.to_string(), allow_hk5)
            })();
            CoUninitialize();
            if let Some(code) = focused {
                return Ok(code);
            }
        }
        let len = GetWindowTextW(win, &mut buf);
        ticker(&String::from_utf16_lossy(&buf[..len as usize]), allow_hk5)
            .ok_or("未识别代码，可手动输入".into())
    }
}
