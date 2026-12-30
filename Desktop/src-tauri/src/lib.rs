mod mobile_release;
mod library;
mod ipa;
#[macro_use]
mod account;
#[macro_use]
mod device;
#[macro_use]
mod sideload;
#[macro_use]
mod pairing;
#[macro_use]
mod secure_storage;
mod error;
mod logging;
mod operation;

use crate::{
    account::{
        delete_account, delete_app_id, get_certificates, invalidate_account, list_app_ids,
        logged_in_as, login_new, login_stored, reset_anisette_state, revoke_certificate,
    },
    device::{
        DeviceInfoMutex, PairingCancelToken, cancel_pairing, list_devices, set_selected_device,
    },
    pairing::{
        delete_stored_rppairing, export_pairing_cmd, has_stored_rppairing, installed_pairing_apps,
        place_pairing_cmd,
    },
    secure_storage::{force_disable_keyring, keyring_available},
    sideload::{SideloaderMutex, install_sidestore_operation, sideload_operation},
};
use tauri::Manager;
use tracing_subscriber::{Layer, Registry, fmt, layer::SubscriberExt, util::SubscriberInitExt};

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_updater::Builder::new().build())
        .plugin(tauri_plugin_process::init())

        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_store::Builder::new().build())
        .setup(|app| {
            let log_dir = app
                .path()
                .app_data_dir()
                .expect("failed to get app data dir")
                .join("logs");

            std::fs::create_dir_all(&log_dir).ok();

            let file_appender = tracing_appender::rolling::RollingFileAppender::builder()
                .rotation(tracing_appender::rolling::Rotation::DAILY)
                .filename_prefix("Harness")
                .filename_suffix("log")
                .max_log_files(2)
                .build(&log_dir)
                .expect("failed to create log file appender");

            let file_layer = fmt::layer()
                .with_writer(file_appender)
                .with_target(true)
                .with_ansi(false)
                .with_filter(tracing_subscriber::filter::filter_fn(|meta| matches!(meta.target(), "iloader_lib::account" | "iloader_lib::secure_storage" | "panic")));

            let frontend_layer = logging::FrontendLoggingLayer::new(app.handle().clone())
                .with_filter(tracing_subscriber::filter::filter_fn(|meta| matches!(meta.target(), "iloader_lib::account" | "iloader_lib::secure_storage" | "panic")));

            Registry::default()
                .with(file_layer)
                .with(frontend_layer)
                .init();

            std::panic::set_hook(Box::new(|panic_info| {
                let location = panic_info
                    .location()
                    .map(|loc| format!("{}:{}", loc.file(), loc.line()))
                    .unwrap_or_else(|| "<unknown>".to_string());

                tracing::error!(target: "panic", location = location, "panic captured");
            }));

            app.manage(DeviceInfoMutex::new(None));
            app.manage(SideloaderMutex::new(None));
            app.manage(PairingCancelToken::new(None));
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            device_status, minimize_to_tray,
            ipa::check_ipa,
            library::sync_library,
            mobile_release::latest_mobile,
            library::pending_import,
            library::send_pairing,
            library::first_setup,
            login_new,
            invalidate_account,
            logged_in_as,
            login_stored,
            delete_account,
            list_devices,
            sideload_operation,
            set_selected_device,
            install_sidestore_operation,
            get_certificates,
            revoke_certificate,
            list_app_ids,
            delete_app_id,
            installed_pairing_apps,
            place_pairing_cmd,
            reset_anisette_state,
            export_pairing_cmd,
            delete_stored_rppairing,
            keyring_available,
            force_disable_keyring,
            cancel_pairing,
            has_stored_rppairing,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}

#[tauri::command]
async fn device_status() -> Result<Vec<u32>, ()> {
    // Query the actual Apple device service. An empty list is a healthy service.
    let mut mux = device::get_usbmuxd().await.map_err(|_| ())?;
    let mut ids: Vec<_> = mux.get_devices().await.map_err(|_| ())?
        .into_iter().map(|device| device.device_id).collect();
    ids.sort_unstable();
    Ok(ids)
}

#[tauri::command]
fn minimize_to_tray(app: tauri::AppHandle, window: tauri::WebviewWindow, language: String) -> Result<(), String> {
    use tauri::{menu::{Menu, MenuItem}, tray::TrayIconBuilder};
    if app.tray_by_id("harness").is_none() {
        let label = match language.as_str() {
            "uk" => "Відкрити Harness",
            "ru" => "Открыть Harness",
            _ => "Open Harness",
        };
        let open = MenuItem::with_id(&app, "show", label, true, None::<&str>).map_err(|e| e.to_string())?;
        let menu = Menu::with_items(&app, &[&open]).map_err(|e| e.to_string())?;
        TrayIconBuilder::with_id("harness")
            .icon(app.default_window_icon().ok_or("icon")?.clone())
            .tooltip("Harness")
            .menu(&menu)
            .on_menu_event(|app, event| {
                if event.id().as_ref() == "show" {
                    if let Some(main) = app.get_webview_window("main") {
                        let _ = main.show();
                        let _ = main.unminimize();
                        let _ = main.set_focus();
                    }
                }
            }).build(&app).map_err(|e| e.to_string())?;
    }
    // Keep a taskbar entry on Linux for shells without an indicator host.
    if cfg!(target_os = "linux") { window.minimize() } else { window.hide() }
        .map_err(|e| e.to_string())
}
