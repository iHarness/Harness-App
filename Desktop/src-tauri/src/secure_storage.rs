use std::sync::atomic::{AtomicBool, Ordering};

use isideload::util::{
    storage::InMemoryStorage, keyring_storage::KeyringStorage, storage::SideloadingStorage,
};
use tauri::AppHandle;
use tracing::warn;

use crate::error::AppError;

static FORCE_DISABLE_KEYRING: AtomicBool = AtomicBool::new(false);

#[tauri::command]
pub fn force_disable_keyring(force: bool) {
    FORCE_DISABLE_KEYRING.store(force, Ordering::Relaxed);

    if force {
        warn!("Keyring has been forcefully disabled by the user.");
    } else {
        let available = check_keyring_available();
        if !available {
            warn!("Keyring is not available and cannot be enabled.");
        }
    }
}

#[tauri::command]
pub fn keyring_available() -> bool {
    !FORCE_DISABLE_KEYRING.load(Ordering::Relaxed) && check_keyring_available()
}

// Probe once per launch, and only write the test item if it doesn't exist yet.
// Rewriting it on every call can show a macOS keychain prompt each time.
fn check_keyring_available() -> bool {
    static AVAILABLE: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *AVAILABLE.get_or_init(|| {
        let Ok(entry) = keyring::Entry::new("Orbit", "test") else {
            return false;
        };
        match entry.get_password() {
            Ok(_) => true,
            Err(keyring::Error::NoEntry) => {
                entry.set_password("test").is_ok() && entry.get_password().is_ok()
            }
            Err(_) => false,
        }
    })
}

pub fn create_sideloading_storage(
    _app: &AppHandle,
) -> Result<Box<dyn SideloadingStorage>, AppError> {
    if keyring_available() {
        Ok(Box::new(KeyringStorage::new("Orbit".to_string())))
    } else {
        warn!("Keyring unavailable. Using session-only storage.");
        Ok(Box::new(InMemoryStorage::new()))
    }
}
