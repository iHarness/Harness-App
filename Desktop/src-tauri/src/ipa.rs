use crate::error::AppError;
use std::{fs::File, path::Path};
use tempfile::NamedTempFile;
use zip::{ZipArchive, ZipWriter};

fn is_watch(name: &str) -> bool {
    let mut parts = name.split('/');
    parts.next() == Some("Payload")
        && parts.next().is_some_and(|p| p.ends_with(".app"))
        && parts.next() == Some("Watch")
}

fn inspect(path: &Path) -> Result<bool, Box<dyn std::error::Error>> {
    let archive = ZipArchive::new(File::open(path)?)?;
    let mut has_watch = false;
    let mut info_count = 0;
    for item in archive.file_names() {
        let name = item?;
        if name.starts_with('/') || name.contains('\\') || name.split('/').any(|p| p == "..") {
            return Err("Небезпечний шлях усередині архіву.".into());
        }
        if name.starts_with("Payload/") && name.ends_with(".app/Info.plist") && name.matches('/').count() == 2 {
            info_count += 1;
        }
        has_watch |= is_watch(&name);
    }
    if info_count != 1 {
        return Err("У пакеті має бути один застосунок із файлом Info.plist.".into());
    }
    Ok(has_watch)
}

#[tauri::command]
pub async fn check_ipa(path: String) -> Result<bool, String> {
    inspect(Path::new(&path)).map_err(|err| format!("Перевір файл IPA. {err}"))
}

fn copy_for_phone(path: &Path) -> Result<NamedTempFile, Box<dyn std::error::Error>> {
    let mut archive = ZipArchive::new(File::open(path)?)?;
    let mut temp = tempfile::Builder::new().suffix(".ipa").tempfile()?;
    let mut output = ZipWriter::new(temp.as_file_mut());
    for index in 0..archive.len() {
        let entry = archive.by_index_raw(index)?;
        if !is_watch(&entry.name()?) {
            output.raw_copy_file(entry)?;
        }
    }
    output.finish()?;
    if inspect(temp.path())? {
        return Err("Не вдалося підготувати копію для iPhone.".into());
    }
    Ok(temp)
}

pub fn phone_copy(path: &Path) -> Result<NamedTempFile, AppError> {
    copy_for_phone(path).map_err(|err| AppError::Misc(format!("Помилка підготовки IPA. {err}")))
}
