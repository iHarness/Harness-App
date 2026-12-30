#[path="usb_box.rs"]
mod usb_box;
use base64::{Engine, engine::general_purpose::STANDARD};
use idevice::springboardservices::SpringBoardServicesClient;
use sha2::{Digest, Sha256};
use crate::device::{DeviceInfoMutex, get_provider};
use crate::error::AppError;
use idevice::{
    IdeviceService, afc::{AfcClient, opcode::AfcFopenMode},
    house_arrest::HouseArrestClient, installation_proxy::InstallationProxyClient,
    misagent::MisagentClient, provider::UsbmuxdProvider,
};
use serde::Serialize;
use std::{collections::HashMap, io::Write, time::{SystemTime, UNIX_EPOCH}};
use tauri::State;

const ORBIT: &str = "com.smokedevv.orbit";

fn bridge_error(error: impl std::fmt::Display) -> AppError {
    AppError::Misc(format!("Перевір USB, розблокуй iPhone та відкрий Harness. {error}"))
}

fn extract_profile(data: &[u8]) -> Option<(String, u64)> {
    let start = data.windows(5).position(|s| s == b"<?xml")?;
    let end = data[start..].windows(8).position(|s| s == b"</plist>")? + start + 8;
    let profile: plist::Value = plist::from_bytes(&data[start..end]).ok()?;
    let fields = profile.as_dictionary()?;
    let entitlements = fields.get("Entitlements")?.as_dictionary()?;
    let identifier = entitlements.get("application-identifier")?.as_string()?.split_once('.')?.1;
    let deadline = SystemTime::from(fields.get("ExpirationDate")?.as_date()?);
    Some((identifier.to_owned(), deadline.duration_since(UNIX_EPOCH).ok()?.as_secs()))
}

#[derive(Serialize)]
struct Record {
    id: String,
    name: String,
    expiry: u64,
    icon: Option<String>,
}

async fn connect(provider: &UsbmuxdProvider) -> Result<(AfcClient, HashMap<String, plist::Value>), AppError> {
    let mut proxy = InstallationProxyClient::connect(provider).await.map_err(bridge_error)?;
    let apps = proxy.get_apps(Some("User"), None).await.map_err(bridge_error)?;
    let orbit = apps.keys().find(|id| {
        id.as_str() == ORBIT || id.strip_prefix("com.smokedevv.orbit.")
            .is_some_and(|team| !team.contains('.') && team.len() == 10)
    }).ok_or_else(|| AppError::Misc("Спершу встанови Harness на iPhone.".into()))?;
    let service = HouseArrestClient::connect(provider).await.map_err(bridge_error)?;
    let documents = service.vend_documents(orbit.to_owned()).await.map_err(bridge_error)?;
    Ok((documents, apps))
}

fn safe_name(name: &str) -> bool {
    !name.is_empty() && !name.contains(['/', '\\', '\0']) && name.to_ascii_lowercase().ends_with(".ipa")
}

#[tauri::command]
pub async fn sync_library(device_state: State<'_, DeviceInfoMutex>) -> Result<Vec<String>, AppError> {
    let device = device_state.lock().unwrap().clone().ok_or(AppError::NoDeviceSelected)?;
    let provider = get_provider(&device.info).await?;
    let (mut documents, apps) = connect(&provider).await?;
    let files = documents.list_dir("/Documents").await.map_err(bridge_error)?;
    let mut profiles = MisagentClient::connect(&provider).await.map_err(bridge_error)?;
    let mut expiry = HashMap::<String, u64>::new();
    for profile in profiles.copy_all().await.map_err(bridge_error)? {
        if let Some((id, date)) = extract_profile(&profile) {
            expiry.entry(id).and_modify(|previous| *previous = (*previous).max(date)).or_insert(date);
        }
    }
    let mut icons = SpringBoardServicesClient::connect(&provider).await.ok();
    let mut rows = Vec::new();
    for (id, app) in apps {
        if id == ORBIT || id.starts_with("com.smokedevv.orbit.") { continue; }
        let Some(date) = expiry.get(&id) else { continue };
        let Some(info) = app.as_dictionary() else { continue };
        let name = info.get("CFBundleDisplayName").or_else(|| info.get("CFBundleName"))
            .and_then(|s| s.as_string()).unwrap_or(&id).to_owned();
        let icon = match &mut icons {
            Some(client) => client.get_icon_pngdata(id.clone()).await.ok()
                .filter(|data| data.len() < 2_000_000).map(|data| STANDARD.encode(data)),
            None => None,
        };
        rows.push(Record { id, name, icon, expiry: *date });
    }
    rows.sort_by_key(|r| r.expiry);
    let payload = serde_json::to_vec(&rows).map_err(bridge_error)?;
    let temp = "/Documents/.orbit-library.tmp";
    let mut file = documents.open(temp, AfcFopenMode::WrOnly).await.map_err(bridge_error)?;
    file.write_entire(&payload).await.map_err(bridge_error)?;
    file.close().await.map_err(bridge_error)?;
    documents.rename(temp, "/Documents/orbit-library.json").await.map_err(bridge_error)?;
    Ok(files.into_iter().filter(|s| safe_name(s)).collect())
}

fn queue_digest(name: &str) -> Option<&str> {
    let value = name.strip_prefix("Orbit-")?.strip_suffix(".ipa")?;
    (value.len() == 64 && value.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())).then_some(value)
}

#[tauri::command]
pub async fn pending_import(device_state: State<'_, DeviceInfoMutex>) -> Result<Vec<String>, AppError> {
    let device = device_state.lock().unwrap().clone().ok_or(AppError::NoDeviceSelected)?;
    if device.info.connection_type != "USB" { return Ok(Vec::new()); }
    let provider = get_provider(&device.info).await?;
    let (mut docs, _) = connect(&provider).await?;
    let files = docs.list_dir("/Documents").await.map_err(bridge_error)?;
    Ok(files.into_iter().filter(|file| queue_digest(file).is_some()).collect())
}

pub async fn fetch(provider: &UsbmuxdProvider, name: &str) -> Result<tempfile::NamedTempFile, AppError> {
    if !safe_name(name) { return Err(AppError::Misc("Вибери файл IPA.".into())); }
    let (mut docs, _) = connect(provider).await?;
    let path = format!("/Documents/{name}");
    let info = docs.get_file_info(&path).await.map_err(bridge_error)?;
    if info.st_ifmt != "S_IFREG" || info.size == 0 {
        return Err(AppError::Misc("Недоступний файл IPA.".into()));
    }
    let mut temp = tempfile::Builder::new().suffix(".ipa").tempfile().map_err(bridge_error)?;
    let mut file = docs.open(path, AfcFopenMode::RdOnly).await.map_err(bridge_error)?;
    let mut hash = Sha256::new();
    let mut left = info.size;
    while left > 0 {
        let bytes = file.read_n(left.min(1024 * 1024)).await.map_err(bridge_error)?;
        if bytes.is_empty() || bytes.len() > left {
            return Err(AppError::Misc("Копіювання перервано. Повтори спробу.".into()));
        }
        hash.update(&bytes);
        temp.write_all(&bytes).map_err(bridge_error)?;
        left -= bytes.len();
    }
    file.close().await.map_err(bridge_error)?;
    if let Some(expected) = queue_digest(name) {
        if format!("{:x}", hash.finalize()) != expected {
            return Err(AppError::Misc("Файл змінився. Додай IPA на iPhone повторно.".into()));
        }
    }
    Ok(temp)
}

pub async fn archive(provider: &UsbmuxdProvider, name: &str) -> Result<(), AppError> {
    if !safe_name(name) { return Err(AppError::Misc("Невірна назва IPA".into())); }
    let (mut docs, _) = connect(provider).await?;
    if docs.get_file_info("/Documents/Installed").await.is_err() {
        docs.mk_dir("/Documents/Installed").await.map_err(bridge_error)?;
    }
    let stamp = SystemTime::now().duration_since(UNIX_EPOCH).map_err(bridge_error)?.as_millis();
    docs.rename(format!("/Documents/{name}"), format!("/Documents/Installed/{stamp}-{name}"))
        .await.map_err(bridge_error)
}

#[tauri::command]
pub async fn send_pairing(app: tauri::AppHandle, signing: Option<bool>, sideloader_state: State<'_, crate::sideload::SideloaderMutex>, device_state: State<'_, DeviceInfoMutex>, expected_device:String, confirmation:String) -> Result<(), String> {
    let device = device_state.lock().unwrap().clone().ok_or("Вибери iPhone.")?;
    if device.info.connection_type!="USB" || device.info.udid!=expected_device {
        return Err("Підключи вибраний iPhone через USB.".into());
    }
    let provider=get_provider(&device.info).await.map_err(|_|"Розблокуй iPhone.")?;
    let (mut docs,_)=connect(&provider).await.map_err(|_|"Відкрий Harness на iPhone.")?;
    let sign = signing.unwrap_or(false);
    let hint=if sign { "На iPhone відкрий «Добавить IPA» → «Перенести подпись с ПК»." } else { "На iPhone вибери «Добавить IPA» → «Получить с ПК по USB»." };
    let path=if sign { "/Documents/OrbitSign.pub" } else { "/Documents/OrbitUSB.pub" };
    let info=docs.get_file_info(path).await.map_err(|_|hint)?;
    if info.size!=32 || info.st_ifmt!="S_IFREG" {return Err(hint.into())}
    let mut file=docs.open(path,AfcFopenMode::RdOnly).await.map_err(|_|hint)?;
    let public=file.read_n(32).await.map_err(|_|hint)?;
    file.close().await.map_err(|_|hint)?;
    let sealed = if sign {
        use tauri_plugin_dialog::{DialogExt, MessageDialogButtons};
        let expected = format!("{:X}", Sha256::digest(&public));
        if public.len()!=32 || confirmation != &expected[..8] { return Err("Перевір код на своєму iPhone.".into()); }
        if !app.dialog().message(format!("Звір код {confirmation} на своєму iPhone. Передати приватний ключ підпису Harness на цей телефон через USB? Телефон зможе підписувати застосунки від твого імені."))
            .buttons(MessageDialogButtons::OkCancel).blocking_show() { return Err("Передавання скасовано.".into()); }
        let guard=sideloader_state.lock().map_err(|_|"Перезапусти Harness.")?;
        let account=guard.as_ref().ok_or("Увійди в Harness на ПК з тим самим акаунтом Apple.")?;
        let key=account.existing_signing_key().map_err(|_|"Розблокуй сховище ключів ПК.")?
            .ok_or("На цьому ПК немає ключа. Використай ПК й акаунт, з яких установлено Harness.")?;
        let mut payload=Sha256::digest(account.get_email().trim().to_lowercase().as_bytes()).to_vec();
        payload.extend_from_slice(&key);
        usb_box::seal(&public,&confirmation,&payload)?
    } else {
        usb_box::seal(&public,&confirmation,&device.pairing)?
    };
    let temp=format!("/Documents/.{}.box",uuid::Uuid::new_v4());
    let failed="Не вдалося передати файл. Перевір кабель і повтори.";
    let mut file=docs.open(temp.clone(),AfcFopenMode::WrOnly).await.map_err(|_|failed)?;
    file.write_entire(&sealed).await.map_err(|_|failed)?;
    file.close().await.map_err(|_|failed)?;
    docs.rename(temp,"/Documents/OrbitUSB.box").await.map_err(|_|failed)?;
    Ok(())
}

async fn setup_bytes(docs: &mut AfcClient, path: &str) -> Option<Vec<u8>> {
    let info = docs.get_file_info(path).await.ok()?;
    if info.size != 32 || info.st_ifmt != "S_IFREG" { return None; }
    let mut file = docs.open(path, AfcFopenMode::RdOnly).await.ok()?;
    let bytes = file.read_n(32).await.ok()?;
    file.close().await.ok()?;
    (bytes.len() == 32).then_some(bytes)
}

// No private material crosses the webview boundary. Only a live first-run
// request, a matching USB selection and native approval allow export.
#[tauri::command]
pub async fn first_setup(
    app: tauri::AppHandle,
    sideloader_state: State<'_, crate::sideload::SideloaderMutex>,
    device_state: State<'_, DeviceInfoMutex>,
    expected_device: String,
    expected_account: String,
    language: String,
) -> Result<&'static str, &'static str> {
    use tauri_plugin_dialog::{DialogExt, MessageDialogButtons};
    use ring::rand::{SecureRandom, SystemRandom};
    const REQUEST: &str = "/Documents/HarnessSetup.pub";
    let selected = || device_state.lock().ok()?.clone().filter(|d|
        d.info.connection_type == "USB" && d.info.udid == expected_device);
    let device = selected().ok_or("usb")?;
    let provider = get_provider(&device.info).await.map_err(|_|"usb")?;
    let (mut docs, _) = connect(&provider).await.map_err(|_|"usb")?;
    let Some(public) = setup_bytes(&mut docs, REQUEST).await else {return Ok("waiting")};
    let digest = format!("{:X}", Sha256::digest(&public));
    let code = &digest[..8];
    let prompt = match language.as_str() {
        "en" => "Only continue if this code matches on your own iPhone. Transfer pairing, Apple account name and private signing key? This phone will be able to sign apps on your behalf.",
        "ru" => "Продолжай, только если код совпадает на твоём iPhone. Передать подключение, имя аккаунта Apple и закрытый ключ? Телефон сможет подписывать приложения от твоего имени.",
        _ => "Продовжуй, лише якщо бачиш цей код на своєму iPhone. Передати сполучення, ім’я акаунта Apple і приватний ключ? Телефон зможе підписувати програми від твого імені.",
    };
    if !app.dialog().message(format!("Harness · {code}\n\n{prompt}"))
        .buttons(MessageDialogButtons::OkCancel).blocking_show() {return Ok("cancelled")}
    let current = selected().ok_or("usb")?;
    if current.info.id != device.info.id || current.pairing != device.pairing ||
        setup_bytes(&mut docs, REQUEST).await.as_ref() != Some(&public) {return Err("usb")}
    let mut receipt = [0u8; 32];
    SystemRandom::new().fill(&mut receipt).map_err(|_|"key")?;
    let sealed = {
        let guard = sideloader_state.lock().map_err(|_|"key")?;
        let account = guard.as_ref().ok_or("key")?;
        let email = account.get_email().trim().to_lowercase();
        if email != expected_account.trim().to_lowercase() { return Err("key"); }
        let key = account.existing_signing_key().map_err(|_|"key")?.ok_or("key")?;
        let data = serde_json::to_vec(&serde_json::json!({
            "email": email, "key": STANDARD.encode(key), "pair": STANDARD.encode(&device.pairing),
            "receipt": STANDARD.encode(receipt)
        })).map_err(|_|"key")?;
        usb_box::seal(&public, code, &data).map_err(|_|"key")?
    };
    let tmp = format!("/Documents/.{}.box",uuid::Uuid::new_v4());
    let mut file = docs.open(tmp.clone(),AfcFopenMode::WrOnly).await.map_err(|_|"usb")?;
    file.write_entire(&sealed).await.map_err(|_|"usb")?;
    file.close().await.map_err(|_|"usb")?;
    docs.rename(tmp,"/Documents/HarnessSetup.box").await.map_err(|_|"usb")?;
    let ack = "/Documents/HarnessSetup.ok";
    for _ in 0..40 {
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        if setup_bytes(&mut docs,ack).await.as_deref() == Some(receipt.as_slice()) {
            let _ = docs.remove(ack).await;
            return Ok("done");
        }
    }
    Err("unconfirmed")
}
