mod market;
mod tray;
#[cfg(windows)]
mod windows;

#[cfg(target_os = "macos")]
fn selection() -> Result<String, String> {
    use std::{
        ffi::{CStr, c_char, c_void},
        sync::mpsc,
    };
    type Reply = mpsc::Sender<Result<String, String>>;
    unsafe extern "C" {
        fn manta_selection(
            ctx: *mut c_void,
            callback: extern "C" fn(*mut c_void, *const c_char, bool),
        );
    }
    extern "C" fn complete(ctx: *mut c_void, value: *const c_char, ok: bool) {
        // Swift calls exactly once. Copy its temporary C string before returning.
        let tx = unsafe { Box::from_raw(ctx.cast::<Reply>()) };
        let s = unsafe { CStr::from_ptr(value) }
            .to_string_lossy()
            .into_owned();
        let _ = tx.send(if ok { Ok(s) } else { Err(s) });
    }
    let (tx, rx) = mpsc::channel::<Result<String, String>>();
    unsafe { manta_selection(Box::into_raw(Box::new(tx)).cast(), complete) };
    rx.recv().map_err(|_| "同花顺读取中断".to_string())?
}

#[tauri::command]
async fn follow() -> Result<String, String> {
    #[cfg(windows)]
    use windows::selection;
    tauri::async_runtime::spawn_blocking(selection)
        .await
        .map_err(|_| "跟随失败".to_string())?
}

#[tauri::command]
fn accessibility_status() -> bool {
    #[cfg(target_os = "macos")]
    unsafe {
        unsafe extern "C" {
            fn manta_accessibility_granted() -> bool;
        }
        manta_accessibility_granted()
    }
    #[cfg(not(target_os = "macos"))]
    true
}

#[tauri::command]
fn accessibility_settings(reveal: bool) {
    #[cfg(target_os = "macos")]
    unsafe {
        unsafe extern "C" {
            fn manta_accessibility_settings(reveal: bool);
        }
        manta_accessibility_settings(reveal);
    }
    #[cfg(not(target_os = "macos"))]
    let _ = reveal;
}

pub fn run() {
    use tauri::Emitter;
    tauri::Builder::default()
        .setup(|app| {
            tray::install_app_menu(app)?;
            tray::install(app)?;
            Ok(())
        })
        .on_menu_event(|app, event| {
            if event.id.as_ref() == "settings" {
                tray::show(app);
                let _ = app.emit("tray-action", "settings");
            }
        })
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                if window.hide().is_ok() {
                    api.prevent_close()
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            market::series,
            follow,
            accessibility_status,
            accessibility_settings
        ])
        .build(tauri::generate_context!())
        .expect("MantaStock 启动失败")
        .run(|_app, _event| {
            #[cfg(target_os = "macos")]
            if let tauri::RunEvent::Reopen { .. } = _event {
                tray::show(_app)
            }
        });
}
