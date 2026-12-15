use tauri::{
    App, AppHandle, Emitter, Manager,
    menu::{Menu, MenuItem, PredefinedMenuItem, SubmenuBuilder},
    tray::TrayIconBuilder,
};

pub fn show(app: &AppHandle) {
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.unminimize();
        let _ = win.show();
        let _ = win.set_focus();
    }
}

pub fn install_app_menu(app: &App) -> tauri::Result<()> {
    #[cfg(target_os = "macos")]
    {
        let settings = MenuItem::with_id(app, "settings", "设置…", true, Some("CmdOrCtrl+,"))?;
        let app_sub = SubmenuBuilder::new(app, "MantaStock")
            .about(None)
            .separator()
            .item(&settings)
            .separator()
            .services()
            .separator()
            .hide()
            .hide_others()
            .show_all()
            .separator()
            .quit()
            .build()?;
        let edit_sub = SubmenuBuilder::new(app, "编辑")
            .undo()
            .redo()
            .separator()
            .cut()
            .copy()
            .paste()
            .select_all()
            .build()?;
        let win_sub = SubmenuBuilder::new(app, "窗口")
            .minimize()
            .close_window()
            .build()?;
        let menu = Menu::with_items(app, &[&app_sub, &edit_sub, &win_sub])?;
        app.set_menu(menu)?;
    }
    #[cfg(not(target_os = "macos"))]
    let _ = app;
    Ok(())
}

pub fn install(app: &App) -> tauri::Result<()> {
    let item = |id: &str, title: &str| MenuItem::with_id(app, id, title, true, None::<&str>);
    let open = item("show", "显示 MantaStock")?;
    let settings = item("settings", "设置…")?;
    let refresh = item("refresh", "刷新当前股票")?;
    let follow = item("follow", "开启 / 暂停跟随")?;
    let pin = item("pin", "切换置顶")?;
    #[cfg(target_os = "macos")]
    let permission = item("accessibility", "打开辅助功能设置…")?;
    let separator = PredefinedMenuItem::separator(app)?;
    let quit = item("quit", "退出 MantaStock")?;
    let menu = Menu::with_items(
        app,
        &[
            &open,
            &settings,
            &refresh,
            &follow,
            &pin,
            #[cfg(target_os = "macos")]
            &permission,
            &separator,
            &quit,
        ],
    )?;
    let mut tray = TrayIconBuilder::with_id("mantastock")
        .tooltip("MantaStock")
        .menu(&menu);
    if let Some(icon) = app.default_window_icon() {
        tray = tray.icon(icon.clone())
    }
    #[cfg(target_os = "macos")]
    {
        unsafe extern "C" {
            fn manta_tray_icon(pixels: *mut u8) -> bool;
        }
        let mut rgba = vec![0; 36 * 36 * 4];
        // setup runs on the main thread and the Swift draw is synchronous.
        if unsafe { manta_tray_icon(rgba.as_mut_ptr()) }
            && rgba.chunks_exact(4).any(|pixel| pixel[3] != 0)
        {
            tray = tray.icon_templated(tauri::image::Image::new_owned(rgba, 36, 36));
        }
    }
    tray.on_menu_event(|app, event| match event.id.as_ref() {
        "show" => show(app),
        "settings" => {
            show(app);
            let _ = app.emit("tray-action", "settings");
        }
        "quit" => app.exit(0),
        "accessibility" => super::accessibility_settings(false),
        action @ ("refresh" | "follow" | "pin") => {
            let _ = app.emit("tray-action", action);
        }
        _ => (),
    })
    .build(app)?;
    Ok(())
}
