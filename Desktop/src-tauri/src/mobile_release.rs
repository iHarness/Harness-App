#[path = "mobile_policy.rs"]
mod policy;
use base64::{Engine, engine::general_purpose::STANDARD};
use ring::{digest, signature};
use serde::Deserialize;
use std::{fs, io::Write, time::Duration};
use tauri::Manager;

const ROOT: &str = "https://github.com/iHarness/Harness-Website/releases";
const KEY: &str = "GSWFaPcm8JQYge5VAcZddAjGkENRlQhggU0hzpLMFNM=";
#[derive(Deserialize, Clone)]
struct Envelope {
    message: String,
    signature: String,
}
#[derive(Deserialize, Clone)]
struct Release {
    version: String,
    build: u64,
    ipa_sha256: String,
    ipa_size: usize,
}
type ResultOf<T> = Result<T, Box<dyn std::error::Error + Send + Sync>>;
fn verify(raw: &[u8]) -> ResultOf<Release> {
    let e: Envelope = serde_json::from_slice(raw)?;
    let data = STANDARD.decode(e.message)?;
    signature::UnparsedPublicKey::new(&signature::ED25519, STANDARD.decode(KEY)?)
        .verify(&data, &STANDARD.decode(e.signature)?)
        .map_err(|_| "signature")?;
    let r: Release = serde_json::from_slice(&data)?;
    if r.build < 45
        || r.version.split('.').count() != 3
        || !r.version.split('.').all(|s| s.parse::<u32>().is_ok())
        || r.ipa_sha256.len() != 64
        || !r.ipa_sha256.bytes().all(|b| b.is_ascii_hexdigit())
        || !(1..=134217728).contains(&r.ipa_size)
    {
        return Err("metadata".into());
    }
    Ok(r)
}
async fn fetch(url: String, max: usize, seconds: u64) -> ResultOf<Vec<u8>> {
    let mut response = reqwest::Client::builder()
        .https_only(true)
        .timeout(Duration::from_secs(seconds))
        .build()?
        .get(url)
        .header("Cache-Control", "no-cache")
        .send()
        .await?
        .error_for_status()?;
    let mut bytes = Vec::new();
    while let Some(part) = response.chunk().await? {
        if bytes.len() + part.len() > max {
            return Err("size".into());
        }
        bytes.extend_from_slice(&part);
    }
    Ok(bytes)
}
fn matches(r: &Release, data: &[u8]) -> bool {
    data.len() == r.ipa_size
        && digest::digest(&digest::SHA256, data)
            .as_ref()
            .iter()
            .map(|v| format!("{v:02x}"))
            .collect::<String>()
            == r.ipa_sha256
}
async fn resolve(folder: std::path::PathBuf) -> ResultOf<(String, bool)> {
    fs::create_dir_all(&folder)?;
    let meta = folder.join("ios.json");
    let cached = fs::read(&meta).ok().and_then(|bytes| verify(&bytes).ok());
    // A release redirect can be stale even with Cache-Control: no-cache.
    let previous = cached.as_ref().map(|r| r.build);
    let mut selected = None;
    for _ in 0..2 {
        let url = format!("{ROOT}/latest/download/ios.json?check={}", uuid::Uuid::new_v4());
        if let Ok(bytes) = fetch(url, 8192, 15).await {
            let candidate = verify(&bytes)?;
            if policy::accept(candidate.build, previous) {
                selected = Some((candidate, Some(bytes)));
                break;
            }
        }
    }
    let (release, fresh) = match selected {
        Some(pair) => pair,
        None => (cached.clone().filter(|r| policy::accept(r.build, previous)).ok_or("offline")?, None),
    };
    let stale = fresh.is_none();
    let path = folder.join(format!("Harness-{}.ipa", release.ipa_sha256));
    if !fs::read(&path).is_ok_and(|v| matches(&release, &v)) {
        let data = fetch(
            format!("{ROOT}/download/v{}/Harness.ipa", release.version),
            release.ipa_size,
            600,
        )
        .await?;
        if !matches(&release, &data) {
            return Err("hash".into());
        }
        let mut tmp = tempfile::NamedTempFile::new_in(&folder)?;
        tmp.write_all(&data)?;
        tmp.persist(&path)?;
    }
    if let Some(bytes) = fresh {
        let mut tmp = tempfile::NamedTempFile::new_in(&folder)?;
        tmp.write_all(&bytes)?;
        tmp.persist(meta)?;
        if let Some(old) = cached.filter(|r| r.ipa_sha256 != release.ipa_sha256) {
            let _ = fs::remove_file(folder.join(format!("Harness-{}.ipa", old.ipa_sha256)));
        }
    }
    Ok((path.to_string_lossy().into_owned(), stale))
}
#[tauri::command]
pub async fn latest_mobile(app: tauri::AppHandle) -> Result<(String, bool), String> {
    let folder = app
        .path()
        .app_cache_dir()
        .map_err(|_| "cache".to_string())?
        .join("mobile");
    resolve(folder).await.map_err(|_| "mobile".to_string())
}
