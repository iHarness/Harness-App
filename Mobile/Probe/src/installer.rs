use super::*;
use futures::FutureExt;
use idevice::{
    pairing_file::PairingFile,
    provider::TcpProvider,
    remote_pairing::{
        RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native,
    },
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
};
use isideload::{
    anisette::{AnisetteClientInfo, remote_v3::RemoteV3AnisetteProvider},
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::{developer_session::DeveloperSession, devices::DevicesApi, teams::TeamsApi},
    sideload::{
        SideloaderBuilder,
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior},
        install,
    },
    util::{
        callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
        device::IdeviceInfo,
        storage::SideloadingStorage,
    },
};
use rootcause::option_ext::OptionExt;
use rootcause::prelude::*;
use std::{
    ffi::{CStr, CString, c_char},
    fs::{self, File},
    path::{Path, PathBuf},
    sync::atomic::{AtomicBool, Ordering},
};
use tokio::{net::TcpStream as AsyncStream, time::timeout};

type ResultCode<T> = Result<T, i32>;
type Event = extern "C" fn(i32, i32, *const c_char) -> i32;
type Store = extern "C" fn(i32, *const c_char, *mut u8, i32) -> i32;
#[derive(Clone, Copy)]
struct Vault(Store);
impl SideloadingStorage for Vault {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        let mut data = value.as_bytes().to_vec();
        if (self.0)(
            1,
            CString::new(key)?.as_ptr(),
            data.as_mut_ptr(),
            data.len() as i32,
        ) != 0
        {
            bail!("Keychain write")
        }
        Ok(())
    }
    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        let key = CString::new(key)?;
        let mut data = vec![0; 1024 * 1024];
        let n = (self.0)(0, key.as_ptr(), data.as_mut_ptr(), data.len() as i32);
        if n == -1 {
            return Ok(None);
        }
        if n < 0 || n as usize > data.len() {
            bail!("Keychain read")
        }
        data.truncate(n as usize);
        Ok(Some(String::from_utf8(data)?))
    }
    fn delete(&self, key: &str) -> Result<bool, Report> {
        let n = (self.0)(2, CString::new(key)?.as_ptr(), std::ptr::null_mut(), 0);
        if n < -1 {
            bail!("Keychain delete")
        }
        Ok(n == 0)
    }
}

fn unpack(path: &Path, root: &Path) -> Result<PathBuf, Report> {
    unpack_checked(path, root, false)
}
fn unpack_checked(path: &Path, root: &Path, own: bool) -> Result<PathBuf, Report> {
    use std::io::Read;
    let mut archive = zip::ZipArchive::new(File::open(path)?)?;
    if archive.len() > 100000 {
        bail!("archive size")
    }
    let mut budget = 6u64 << 30;
    let mut app = None;
    for i in 0..archive.len() {
        let mut item = archive.by_index(i)?;
        let name = item.name()?.to_string();
        if item.is_symlink()
            || name.contains('\\')
            || name.split('/').any(|c| c == ".." || c == ".")
            || item.enclosed_name().is_none()
        {
            bail!("unsafe path")
        }
        let mut parts = name.split('/');
        if parts.next() != Some("Payload") {
            continue;
        }
        let Some(bundle) = parts.next().filter(|s| s.ends_with(".app")) else {
            continue;
        };
        if parts.next() == Some("Watch") {
            continue;
        }
        let base = root.join("Payload").join(bundle);
        if app.as_ref().is_some_and(|p| p != &base) {
            bail!("multiple apps")
        }
        app = Some(base);
        if item.is_dir() {
            continue;
        }
        let dest = root.join(&name);
        budget = budget.checked_sub(item.size()).ok_or_report()?;
        fs::create_dir_all(dest.parent().ok_or_report()?)?;
        let mut output = File::create_new(dest)?;
        let size = item.size();
        if io::copy(&mut item.by_ref().take(size + 1), &mut output)? != size {
            bail!("size mismatch")
        }
    }
    let dir = app.ok_or_report()?;
    let bundle = plist::Value::from_file(dir.join("Info.plist"))?;
    let info = bundle.as_dictionary().ok_or_report()?;
    let id = info
        .get("CFBundleIdentifier")
        .and_then(|v| v.as_string())
        .ok_or_report()?;
    if id.is_empty()
        || (!own && id.starts_with("com.smokedevv.orbit"))
        || (own && id != "com.smokedevv.orbit")
        || !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b".-".contains(&b))
    {
        bail!("bundle")
    }
    for entry in walk_plists(&dir)? {
        let value = plist::Value::from_file(&entry)?;
        if let Some(exe) = value
            .as_dictionary()
            .and_then(|v| v.get("CFBundleExecutable"))
            .and_then(|v| v.as_string())
        {
            if exe.contains(['/', '\\']) || exe == ".." || exe == "." {
                bail!("executable")
            }
        } else if entry == dir.join("Info.plist") {
            bail!("missing executable")
        }
    }
    let exe = info
        .get("CFBundleExecutable")
        .and_then(|v| v.as_string())
        .ok_or_report()?;
    if !dir.join(exe).is_file() {
        bail!("missing executable")
    }
    if own {
        if !dir.join("PlugIns/OrbitWidget.appex/OrbitWidget").is_file()
            || dir.join("Harness.seed").exists()
        {
            bail!("invalid seed");
        }
        fs::copy(path, dir.join("Harness.seed"))?;
    }
    Ok(dir)
}
fn walk_plists(root: &Path) -> Result<Vec<PathBuf>, Report> {
    let mut todo = vec![root.to_owned()];
    let mut result = vec![];
    while let Some(dir) = todo.pop() {
        for file in fs::read_dir(dir)? {
            let file = file?;
            if file.file_type()?.is_dir() {
                todo.push(file.path())
            } else if file.file_name() == "Info.plist" {
                result.push(file.path())
            }
        }
    }
    Ok(result)
}

enum Link {
    Classic(TcpProvider),
    Remote(AdapterHandle, RsdHandshake),
}
// Both tunnel connections must originate on the same interface as the probe.
fn tunnel_source(peer: Ipv4Addr) -> io::Result<Ipv4Addr> {
    let client = match peer {
        PEER => CLIENT,
        ip if ip == Ipv4Addr::new(10, 7, 0, 1) => Ipv4Addr::new(10, 7, 1, 1),
        _ => return Err(io::ErrorKind::InvalidInput.into()),
    };
    Ok(client)
}

// A bound VPN address can survive a network change even when traffic no longer
// flows. Test a fresh nonce through the already running relay, not a second VPN.
fn live_route(peer: Ipv4Addr) -> bool {
    let Ok(client) = tunnel_source(peer) else {
        return false;
    };
    let Ok(listener) = TcpListener::bind((client, 0)) else {
        return false;
    };
    exchange(client, peer, listener, None).unwrap_or(false)
}

fn socket_error(kind: io::ErrorKind) -> i32 {
    match kind {
        io::ErrorKind::ConnectionRefused => 62,
        io::ErrorKind::AddrNotAvailable
        | io::ErrorKind::NetworkUnreachable
        | io::ErrorKind::HostUnreachable => 63,
        io::ErrorKind::PermissionDenied => 64,
        io::ErrorKind::TimedOut => 56,
        _ => 12,
    }
}

async fn tunnel_stream(peer: Ipv4Addr, port: u16) -> io::Result<AsyncStream> {
    let client = tunnel_source(peer)?;
    let socket = tokio::net::TcpSocket::new_v4()?;
    socket.bind(SocketAddrV4::new(client, 0).into())?;
    socket.connect(SocketAddrV4::new(peer, port).into()).await
}
async fn connect(
    peer: Ipv4Addr,
    bytes: &[u8],
    remote: bool,
    port: u16,
) -> ResultCode<(Link, String)> {
    if !remote {
        let provider = TcpProvider {
            addr: peer.into(),
            scope_id: None,
            label: "Harness".into(),
            pairing_file: PairingFile::from_bytes(bytes).map_err(|_| 10)?,
        };
        let info = IdeviceInfo::from_device(&provider).await.map_err(|_| 11)?;
        return Ok((Link::Classic(provider), info.udid));
    }
    let mut pair = RpPairingFile::from_bytes(bytes).map_err(|_| 10)?;
    let conn = tunnel_stream(peer, port)
        .await
        .map_err(|e| socket_error(e.kind()))?;
    let mut client = RemotePairingClient::new(RpPairingSocket::new(conn), "Harness");
    client.attempt_pair_verify().await.map_err(|_| 55)?;
    client.validate_pairing(&mut pair).await.map_err(|_| 11)?;
    let tunnel_port = client.create_tcp_listener().await.map_err(|_| 13)?;
    let stream = tunnel_stream(peer, tunnel_port).await.map_err(|_| 13)?;
    let tunnel = connect_tls_psk_tunnel_native(stream, client.encryption_key())
        .await
        .map_err(|_| 13)?;
    let info = tunnel.info.clone();
    let mut provider = Adapter::new(
        Box::new(tunnel.into_inner()),
        info.client_address.parse().map_err(|_| 13)?,
        info.server_address.parse().map_err(|_| 13)?,
    )
    .to_async_handle();
    let socket = provider
        .connect(info.server_rsd_port)
        .await
        .map_err(|_| 13)?;
    let handshake = RsdHandshake::new(socket).await.map_err(|_| 13)?;
    let udid = handshake
        .properties
        .get("UniqueDeviceID")
        .or_else(|| handshake.properties.get("UDID"))
        .and_then(|v| v.as_string())
        .map(str::to_owned)
        .or_else(|| PairingFile::from_bytes(bytes).ok()?.udid)
        .ok_or(14)?;
    if !handshake
        .services
        .contains_key("com.apple.mobile.installation_proxy.shim.remote")
    {
        return Err(15);
    }
    Ok((Link::Remote(provider, handshake), udid))
}

#[no_mangle]
pub unsafe extern "C" fn orbit_key_matches(key: *const u8, k: i32, cert: *const u8, c: i32) -> i32 {
    if key.is_null() || cert.is_null() || !(1..=8192).contains(&k) || !(1..=65536).contains(&c) {
        return 0;
    }
    std::panic::catch_unwind(|| {
        isideload::sideload::cert_identity::CertificateIdentity::matches_der(
            std::slice::from_raw_parts(key, k as usize),
            std::slice::from_raw_parts(cert, c as usize),
        )
        .unwrap_or(false) as i32
    })
    .unwrap_or(0)
}

fn classify(err: &str, default: i32) -> i32 {
    let text = err.to_ascii_lowercase();
    if ["-20970", "−20970"].iter().any(|code| {
        text.match_indices(*code).any(|(i, value)| {
            !text.as_bytes().get(i + value.len()).is_some_and(u8::is_ascii_digit)
        })
    }) {
        return 30;
    }
    for (pattern, code) in [
        ("-29004", 31),
        ("http 401", 31),
        ("anisette", 31),
        ("developer error 7460", 32),
        ("maximum number of certificates", 32),
        ("certificate limit", 32),
        ("maximum number of apps", 33),
        ("freeapp", 33),
        ("maximum number of app ids", 34),
        ("invalidcompanionappbundleidentifier", 35),
        ("keychain", 36),
        ("no space left", 37),
        ("two-factor", 38),
        ("developer mode", 39),
        ("failed to retrieve certificate identity", 47),
        ("failed to register app ids", 48),
        ("failed to app group", 49),
        ("failed to app capabilities", 49),
        ("failed to download provisioning profile", 50),
        ("failed to sign app", 51),
    ] {
        if text.contains(pattern) {
            return code;
        }
    }
    default
}

use base64::{Engine, engine::general_purpose::STANDARD};
use idevice::{IdeviceService, RsdService, springboardservices::SpringBoardServicesClient};
use isideload::dev::{certificates::CertificatesApi, teams::DeveloperTeam};

async fn account(
    login: &str,
    password: &str,
    team_id: &str,
    event: Event,
    store: Store,
) -> ResultCode<(DeveloperSession, DeveloperTeam, String)> {
    let report = |s, p| event(s, p, std::ptr::null());
    report(3, 0);
    let storage = Vault(store);
    let two = move |_: TwoFactorCallbackParams| {
        async move {
            let n = event(4, 0, std::ptr::null());
            if !(0..1000000).contains(&n) {
                bail!("two-factor cancelled")
            }
            event(3, 0, std::ptr::null());
            Ok(TwoFactorCallbackResponse::SubmitCode(format!("{n:06}")))
        }
        .boxed()
    };
    let ani=RemoteV3AnisetteProvider::default_provider().map_err(|_|31)?.set_serial_number("0".into()).set_storage(Box::new(storage))
 .set_client_info_override(Some(AnisetteClientInfo{client_info:"<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>".into(),user_agent:"akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0".into()}))
 .set_url("https://ani3.stikstore.app");
    let email = login.trim().to_lowercase();
    let mut account = AppleAccount::builder(&email)
        .anisette_provider(ani)
        .login(password, Box::new(two))
        .await
        .map_err(|e| classify(&format!("{e:?}"), 21))?;
    report(5, 0);
    let mut session = DeveloperSession::from_account(&mut account)
        .await
        .map_err(|_| 22)?;
    let teams = session.list_teams().await.map_err(|_| 22)?;
    let team = teams.into_iter().find(|t| t.team_id == team_id).ok_or(23)?;
    Ok((session, team, email))
}

#[no_mangle]
pub unsafe extern "C" fn orbit_certificates(
    email: *const c_char,
    password: *const c_char,
    team: *const c_char,
    serial: *const c_char,
    event: Event,
    store: Store,
) -> i32 {
    exclusive(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|_| 40)?;
        let raw = |p| CStr::from_ptr(p).to_str().map_err(|_| 20);
        runtime.block_on(async {timeout(Duration::from_secs(240),async {
    let (mut session,team,_)=account(raw(email)?,raw(password)?,raw(team)?,event,store).await?;
    let requested=raw(serial)?;
    let mut certs=session.list_all_development_certs(&team,None).await.map_err(|_|43)?;
    if !requested.is_empty(){
     if !certs.iter().any(|c|c.serial_number.as_deref()==Some(requested)){return Err(44)}
     session.revoke_development_cert(&team,requested,None).await.map_err(|_|45)?;
     certs.retain(|c| c.serial_number.as_deref()!=Some(requested));
    }
    let list:Vec<_>=certs.into_iter().map(|c|serde_json::json!({
     "name":c.machine_name.or(c.name).unwrap_or_else(||"Apple Development".into()),
     "serial":c.serial_number.unwrap_or_default(),
     "expires":c.expiration_date.and_then(|d|std::time::SystemTime::from(d).duration_since(std::time::UNIX_EPOCH).ok()).map(|d|d.as_secs())
    })).collect();
    let json=CString::new(serde_json::to_vec(&list).map_err(|_|43)?).map_err(|_|43)?;
    event(12,0,json.as_ptr());
    Ok(())
  }).await.map_err(|_|42)?})
    })
}

fn candidates(ports: &str) -> Vec<u16> {
    let mut out = vec![];
    for p in ports
        .split(',')
        .filter_map(|p| p.parse::<u16>().ok())
        .filter(|n| *n >= 1024)
        .take(12)
        .chain([49152])
    {
        if !out.contains(&p) {
            out.push(p)
        }
    }
    out
}

// Never scan ports. After a network transition ask DNS-SD again because
// remotepairingd may have restarted since the initial observation.
fn rediscover() -> ResultCode<Vec<u16>> {
    #[cfg(target_os = "ios")]
    {
        extern "C" {
            fn orbit_discover(ports: *mut u16, capacity: i32) -> i32;
        }
        let mut ports = [0u16; 10];
        let count = unsafe { orbit_discover(ports.as_mut_ptr(), 10) };
        if count < 0 {
            return Err(58);
        }
        return Ok(ports[..count.min(10) as usize].to_vec());
    }
    #[cfg(not(target_os = "ios"))]
    Ok(Vec::new())
}

fn retryable(n: i32) -> bool {
    matches!(n, 12 | 56 | 62 | 63 | 70)
}

fn deferred_device(remote: bool, path: &str, error: i32, verified: &str) -> ResultCode<String> {
    if !remote || path.is_empty() || !retryable(error) || verified.is_empty() {
        return Err(error);
    }
    Ok(verified.to_owned())
}

async fn find_link(
    r: &Request<'_>,
    preferred: Option<u16>,
    refresh: bool,
    resumed: bool,
) -> ResultCode<(Link, String, u16)> {
    let mut ports = candidates(r.ports);
    if let Some(last) = preferred {
        ports.retain(|p| *p != last);
        ports.insert(0, last)
    }
    let mut discovery_error = None;
    if refresh && r.remote {
        let mut fresh = rediscover().unwrap_or_else(|code| {
            discovery_error = Some(code);
            Vec::new()
        });
        if resumed {
            for i in 0..10 {
                let p = (r.event)(20, i, std::ptr::null());
                if !(1024..=65535).contains(&p) {
                    break;
                }
                if !fresh.contains(&(p as u16)) {
                    fresh.push(p as u16);
                }
            }
        }
        if fresh.is_empty() {
            discovery_error.get_or_insert(70);
        } else {
            discovery_error = None;
        }

        ports.retain(|p| !fresh.contains(p));
        fresh.extend(ports);
        ports = fresh;
    }
    if !r.remote {
        ports.truncate(1)
    }
    let mut failure = 12;
    for port in ports {
        match timeout(
            Duration::from_secs(if r.remote { 7 } else { 20 }),
            connect(r.peer, r.pair, r.remote, port),
        )
        .await
        {
            Ok(Ok((link, id))) => {
                (r.event)(11, port as i32, std::ptr::null());
                return Ok((link, id, port));
            }
            Ok(Err(10)) => return Err(10),
            Ok(Err(55)) if retryable(failure) => failure = 55,
            Ok(Err(64)) => return Err(64),
            Ok(Err(62)) if retryable(failure) => failure = 62,
            Ok(Err(63)) if matches!(failure, 12 | 56) => failure = 63,
            Ok(Err(n @ (11 | 13 | 14 | 15))) => failure = n,
            Err(_) if failure == 12 => failure = 56,
            _ => {}
        }
    }
    Err(connection_failure(failure, discovery_error))
}
fn connection_failure(code: i32, discovery: Option<i32>) -> i32 {
    if matches!(code, 12 | 56 | 62) {
        discovery.unwrap_or(code)
    } else {
        code
    }
}

async fn icons(link: &mut Link, ids: &str, event: Event) {
    if ids.is_empty() {
        return;
    }
    let service = match link {
        Link::Classic(p) => SpringBoardServicesClient::connect(p).await,
        Link::Remote(p, h) => SpringBoardServicesClient::connect_rsd(p, h).await,
    };
    if let Ok(mut client) = service {
        for id in ids
            .split(',')
            .filter(|v| !v.is_empty() && v.len() <= 255)
            .take(30)
        {
            if let Ok(png) = client.get_icon_pngdata(id.to_owned()).await {
                if png.len() < 2000000 && png.starts_with(b"\x89PNG") {
                    let data = serde_json::json!({"id":id,"image":STANDARD.encode(png)});
                    if let Ok(json) = CString::new(data.to_string()) {
                        event(10, 0, json.as_ptr());
                    }
                }
            }
        }
    }
}

// Query only tracked identifiers. Harness itself is a sentinel: never treat a
// missing or incomplete response for the current phone as an empty library.
async fn inventory(link: &mut Link, r: &Request<'_>) -> ResultCode<()> {
    use idevice::installation_proxy::InstallationProxyClient;
    let requested: Vec<String> = serde_json::from_str(r.tracked).map_err(|_| 73)?;
    let own = requested.first().filter(|v| !v.is_empty()).ok_or(73)?;
    let mut proxy = match link {
        Link::Classic(p) => InstallationProxyClient::connect(p).await,
        Link::Remote(p, h) => InstallationProxyClient::connect_rsd(p, h).await,
    }
    .map_err(|_| 73)?;
    let apps = proxy
        .get_apps(Some("User"), Some(requested.clone()))
        .await
        .map_err(|_| 73)?;
    if !apps.contains_key(own) {
        return Err(73);
    }
    let present: Vec<_> = requested
        .iter()
        .filter(|id| apps.contains_key(*id))
        .collect();
    let json = CString::new(serde_json::to_string(&(&requested, present)).map_err(|_| 73)?)
        .map_err(|_| 73)?;
    if (r.event)(21, 0, json.as_ptr()) != 0 {
        return Err(73);
    }
    ensure_present(r.expected_id, &apps)
}

fn ensure_present(
    expected: &str,
    apps: &std::collections::HashMap<String, plist::Value>,
) -> ResultCode<()> {
    if !expected.is_empty() && !apps.contains_key(expected) {
        return Err(72);
    }
    Ok(())
}

struct Request<'a> {
    tracked: &'a str,
    expected_id: &'a str,
    verified_device: &'a str,
    spotify: bool,
    path: &'a str,
    email: &'a str,
    password: &'a str,
    team: &'a str,
    pair: &'a [u8],
    remote: bool,
    ports: &'a str,
    icons: &'a str,
    peer: Ipv4Addr,
    event: Event,
    store: Store,
}
fn check_renewal(expected: &str, actual: &str) -> ResultCode<()> {
    if expected.is_empty() || actual == expected {
        Ok(())
    } else {
        Err(61)
    }
}
fn bundle_id(app: &Path) -> ResultCode<String> {
    plist::Value::from_file(app.join("Info.plist"))
        .ok()
        .and_then(|v| {
            v.as_dictionary()?
                .get("CFBundleIdentifier")?
                .as_string()
                .map(str::to_owned)
        })
        .ok_or(20)
}
async fn run(r: Request<'_>) -> ResultCode<()> {
    let event = r.event;
    let report = |stage, n| event(stage, n, std::ptr::null());
    let workspace = tempfile::tempdir().map_err(|_| 37)?;
    let own = r.path.ends_with("/Harness.seed")
        && !r.spotify
        && r.expected_id == format!("com.smokedevv.orbit.{}", r.team);
    let mut app = if r.path.is_empty() || r.spotify {
        None
    } else {
        report(1, 0);
        Some(
            unpack_checked(Path::new(r.path), workspace.path(), own)
                .map_err(|e| classify(&format!("{e:?}"), 20))?,
        )
    };
    if !r.expected_id.is_empty() {
        if let Some(path) = app.as_ref() {
            check_renewal(r.expected_id, &format!("{}.{}", bundle_id(path)?, r.team))?;
        }
    }
    report(2, 0);
    let (udid, working) = match find_link(&r, None, false, false).await {
        Ok((mut first, id, port)) => {
            if (r.path.is_empty() && !r.tracked.is_empty()) || (!own && !r.expected_id.is_empty()) {
                timeout(Duration::from_secs(10), inventory(&mut first, &r))
                    .await
                    .map_err(|_| 73)??;
            }
            let _ = timeout(Duration::from_secs(5), icons(&mut first, r.icons, event)).await;
            if r.path.is_empty() {
                return Ok(());
            }
            (id, Some(port))
        }
        Err(n) => {
            // Swift supplies this value only when the pairing record and
            // Orbit's own provisioning profile agree. Never register a device
            // based on a record alone. Installation still needs a live session.
            let id = deferred_device(r.remote, r.path, n, r.verified_device)?;
            (id, None)
        }
    };
    let (mut session, team, email) = account(r.email, r.password, r.team, event, r.store).await?;
    let storage = Vault(r.store);
    if working.is_some() {
        session
            .ensure_device_registered(&team, "iPhone", &udid, None)
            .await
            .map_err(|e| classify(&format!("{e:?}"), 24))?;
    }
    if r.spotify {
        report(6, 0);
        // Resolve a usable identity before spending mobile data. Keep the same
        // developer session throughout and never automatically revoke.
        isideload::sideload::cert_identity::CertificateIdentity::retrieve(
            isideload::sideload::cert_identity::CertificateIdentity::PHONE_NAME,
            &email,
            &mut session,
            &team,
            &storage,
            &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
        )
        .await
        .map_err(|e| {
            for node in e.iter_reports() {
                if let Some(isideload::SideloadError::DeveloperError(code, _)) =
                    node.downcast_current_context::<isideload::SideloadError>()
                {
                    if let Ok(n) = i32::try_from(*code) {
                        report(13, n);
                    }
                    if *code == 7460 {
                        return 32;
                    }
                }
            }
            classify(&format!("{e:?}"), 47)
        })?;
        let result = report(14, 0);
        if result != 0 {
            return Err(result);
        }
        report(1, 0);
        app = Some(
            unpack(Path::new(r.path), workspace.path())
                .map_err(|e| classify(&format!("{e:?}"), 20))?,
        );
    }
    let app = app.ok_or(20)?;
    let mut signer = SideloaderBuilder::<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>::new(
        session, email,
    )
    .machine_name(isideload::sideload::cert_identity::CertificateIdentity::PHONE_NAME.into())
    .storage(Box::new(storage))
    .extensions_behavior(ExtensionsBehaviorSelection::Fixed(
        ExtensionsBehavior::ReuseMain,
    ))
    .max_certs_behavior(MaxCertsBehavior::Error)
    .build();
    report(6, 0);
    let (signed, _) = signer
        .sign_app(
            app,
            Some(team),
            Some(move |pct: f32| async move {
                event(6, (pct * 100.) as i32, std::ptr::null());
            }),
            None,
            Some(&udid),
        )
        .await
        .map_err(|e| {
            for node in e.iter_reports() {
                if let Some(isideload::SideloadError::DeveloperError(code, _)) =
                    node.downcast_current_context::<isideload::SideloadError>()
                {
                    if let Ok(n) = i32::try_from(*code) {
                        report(13, n);
                    }
                    if *code == 7460 {
                        return 32;
                    }
                }
            }
            classify(&format!("{e:?}"), 25)
        })?;
    let signed_id = bundle_id(&signed)?;
    check_renewal(r.expected_id, &signed_id)?;
    if own {
        let dir = CString::new(signed.to_string_lossy().as_bytes()).map_err(|_| 67)?;
        let status = event(19, 0, dir.as_ptr());
        if status != 0 {
            return Err(status);
        }
    }
    report(7, 0);
    let mut attempt = find_link(&r, working, working.is_none(), false).await;
    // Allow a single transient route failure to recover without user action.
    // Do not retry an install after the device has accepted the transfer.
    if r.remote && matches!(&attempt, Err(n) if retryable(*n)) {
        report(17, 0);
        tokio::time::sleep(Duration::from_millis(1500)).await;
        if live_route(r.peer) {
            attempt = find_link(&r, working, true, false).await;
        }
    }
    // Keep the signed bundle in the same private workspace while the user
    // changes the route. Never retry after submitting to installation_proxy.
    for round in 1..=3 {
        let Err(code) = &attempt else { break };
        if !r.remote || !(retryable(*code) || matches!(*code, 57 | 58)) {
            break;
        }
        report(17, round);
        let reason = if live_route(r.peer) { *code } else { 57 };
        match report(16, round * 100 + reason) {
            1 => {}
            0 => return Err(60),
            _ => return Err(65),
        }
        report(17, round);
        tokio::time::sleep(Duration::from_millis(1200)).await;
        if !live_route(r.peer) {
            attempt = Err(57);
            continue;
        }
        report(7, 0);
        attempt = find_link(&r, working, true, true).await;
    }
    let (mut active, current, _) = attempt?;
    if current != udid {
        return Err(11);
    }
    // A saved IPA must never reinstall a deleted app through Refresh All,
    // including when initial signing was deferred because the route was down.
    if !own && !r.expected_id.is_empty() {
        timeout(Duration::from_secs(10), inventory(&mut active, &r))
            .await
            .map_err(|_| 73)??;
    }
    let progress = |pct: u64| {
        report(8, pct.min(100) as i32);
    };
    report(8, 0);
    match &mut active {
        Link::Classic(p) => install::install_app(p, &signed, progress).await,
        Link::Remote(p, h) => install::install_app_rsd(p, h, &signed, progress).await,
    }
    .map_err(|e| classify(&format!("{e:?}"), 26))?;
    if own {
        return Ok(());
    }
    if let Ok(info) = plist::Value::from_file(signed.join("Info.plist")) {
        if let Some(id) = info
            .as_dictionary()
            .and_then(|d| d.get("CFBundleIdentifier"))
            .and_then(|s| s.as_string())
        {
            let _ = timeout(Duration::from_secs(4), icons(&mut active, id, event)).await;
        }
    }
    if let Ok(record) = serde_json::to_string(&[signed_id.as_str(), r.path]) {
        if let Ok(payload) = CString::new(record) {
            event(18, 0, payload.as_ptr());
        }
    }
    if let Ok(path) = CString::new(signed.to_string_lossy().as_bytes()) {
        event(9, 100, path.as_ptr());
    }
    Ok(())
}

static BUSY: AtomicBool = AtomicBool::new(false);
fn exclusive(f: impl FnOnce() -> ResultCode<()>) -> i32 {
    if BUSY.swap(true, Ordering::AcqRel) {
        return 41;
    }
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(f)).unwrap_or(Err(40));
    BUSY.store(false, Ordering::Release);
    result.err().unwrap_or(0)
}
#[no_mangle]
pub unsafe extern "C" fn orbit_install(
    path: *const c_char,
    email: *const c_char,
    password: *const c_char,
    team: *const c_char,
    pair: *const u8,
    len: i32,
    remote: i32,
    ports: *const c_char,
    icons: *const c_char,
    tracked: *const c_char,
    transport: i32,
    spotify: i32,
    expected_id: *const c_char,
    verified_device: *const c_char,
    event: Event,
    store: Store,
) -> i32 {
    exclusive(|| {
        if pair.is_null() || !(1..=1048576).contains(&len) {
            return Err(10);
        }
        let _ = rustls::crypto::ring::default_provider().install_default();
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|_| 40)?;
        let raw = |p| CStr::from_ptr(p).to_str().map_err(|_| 20);
        let r = Request {
            expected_id: raw(expected_id)?,
            verified_device: raw(verified_device)?,
            spotify: spotify == 1,
            path: raw(path)?,
            email: raw(email)?,
            password: raw(password)?,
            team: raw(team)?,
            pair: std::slice::from_raw_parts(pair, len as usize),
            remote: remote != 0,
            ports: raw(ports)?,
            icons: raw(icons)?,
            tracked: raw(tracked)?,
            peer: match transport {
                1 => PEER,
                2 => Ipv4Addr::new(10, 7, 0, 1),
                _ => return Err(16),
            },
            event,
            store,
        };
        let perform = || {
            rt.block_on(async {
                timeout(
                    Duration::from_secs(if r.spotify { 4500 } else { 900 }),
                    run(r),
                )
                .await
                .map_err(|_| 42)?
            })
        };
        if transport == 2 {
            return perform();
        }
        let listener = TcpListener::bind((CLIENT, 0)).map_err(|_| 16)?;
        let socket = UdpSocket::bind((Ipv4Addr::LOCALHOST, 51832)).map_err(|_| 16)?;
        socket
            .set_read_timeout(Some(Duration::from_millis(100)))
            .map_err(|_| 16)?;
        let stop = AtomicBool::new(false);
        let mut slot = SESSION.try_lock().map_err(|_| 41)?;
        thread::scope(|scope| {
            let (_, tun) = slot.as_mut().ok_or(16)?;
            let done = &stop;
            scope.spawn(move || {
                let mut buf = [0; 4096];
                while !done.load(Ordering::Acquire) {
                    match socket.recv_from(&mut buf) {
                        Ok((n, addr)) if n > 0 && addr.ip().is_loopback() => {
                            process(tun, &buf[..n], 0, |packet| {
                                let _ = socket.send_to(packet, addr);
                            });
                        }
                        Err(e)
                            if !matches!(
                                e.kind(),
                                io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                            ) =>
                        {
                            break;
                        }
                        _ => {}
                    }
                }
            });
            let result =
                std::panic::catch_unwind(std::panic::AssertUnwindSafe(perform)).unwrap_or(Err(40));
            stop.store(true, Ordering::Release);
            drop(listener);
            result
        })
    })
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn transferred_desktop_certificate_is_a_phone_candidate() {
        use isideload::sideload::cert_identity::CertificateIdentity as Identity;
        assert!(Identity::accepts_machine("Harness iPhone", Some("Harness"), true));
        assert!(Identity::accepts_machine(Identity::PHONE_NAME, None, false));
        assert!(!Identity::accepts_machine("Harness", Some("other"), true));
        assert!(!Identity::accepts_machine("Harness", Some("Harness"), false));
        assert!(Identity::accepts_machine("Harness", Some("Harness"), true));
    }
    #[test]
    fn serialized_queue() {
        assert_eq!(
            exclusive(|| {
                assert_eq!(exclusive(|| Ok(())), 41);
                Err(11)
            }),
            11
        );
        assert_eq!(exclusive(|| Ok(())), 0);
    }
    #[test]
    fn reject_non_tunnel_destination() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        assert_eq!(
            rt.block_on(tunnel_stream(Ipv4Addr::LOCALHOST, 49152))
                .unwrap_err()
                .kind(),
            io::ErrorKind::InvalidInput
        );
    }
    #[test]
    fn lte_deferral_requires_profile_and_install() {
        for code in [12, 56] {
            assert_eq!(
                deferred_device(true, "demo.ipa", code, "paired"),
                Ok("paired".into())
            );
            assert_eq!(deferred_device(true, "", code, "paired"), Err(code));
            assert_eq!(
                deferred_device(false, "demo.ipa", code, "paired"),
                Err(code)
            );
            assert_eq!(deferred_device(true, "demo.ipa", code, ""), Err(code));
        }
        for code in [10, 11, 13, 14, 15, 55] {
            assert_eq!(deferred_device(true, "demo.ipa", code, "paired"), Err(code));
        }
    }
    #[test]
    fn renewal_cannot_reinstall_deleted_apps() {
        let apps =
            std::collections::HashMap::from([("present".to_owned(), plist::Value::Boolean(true))]);
        assert_eq!(ensure_present("deleted", &apps), Err(72));
        assert!(ensure_present("present", &apps).is_ok());
        assert!(ensure_present("", &apps).is_ok());
    }
    #[test]
    fn renewal_matches_signed_bundle_only() {
        assert_eq!(check_renewal("app.A", "app.A"), Ok(()));
        assert_eq!(check_renewal("app.A", "app.B"), Err(61));
        assert_eq!(check_renewal("app.A", "app.other.A"), Err(61));
    }
    #[test]
    fn route_diagnostics() {
        assert_eq!(socket_error(io::ErrorKind::ConnectionRefused), 62);
        assert_eq!(socket_error(io::ErrorKind::AddrNotAvailable), 63);
        assert_eq!(socket_error(io::ErrorKind::PermissionDenied), 64);
        assert!(!retryable(64));
        assert!(retryable(62));
        assert_eq!(connection_failure(62, None), 62);
        assert_eq!(connection_failure(62, Some(70)), 70);
        assert_eq!(connection_failure(62, Some(58)), 58);
        assert_eq!(connection_failure(11, Some(70)), 11);
        assert!(retryable(70));
        assert!(!live_route(Ipv4Addr::LOCALHOST));
        assert_eq!(tunnel_source(PEER).unwrap(), CLIENT);
        assert_eq!(
            tunnel_source(Ipv4Addr::new(10, 7, 0, 1)).unwrap(),
            Ipv4Addr::new(10, 7, 1, 1)
        );
    }
    #[test]
    fn port_selection() {
        assert_eq!(
            candidates("1234,1234,65536,80,65535"),
            vec![1234, 65535, 49152]
        );
        assert_eq!(candidates(""), vec![49152]);
    }
    #[test]
    fn errors() {
        assert_eq!(classify("Developer error 7460", 25), 32);
        assert_eq!(classify("Auth error -20970: rejected", 21), 30);
        assert_eq!(classify("Error −20970", 21), 30);
        assert_eq!(classify("Error -209700", 21), 21);
        assert_eq!(classify("InvalidCompanionAppBundleIdentifier", 26), 35);
        assert_eq!(classify("unknown", 25), 25)
    }
    #[test]
    #[ignore = "local IPA regression fixture"]
    fn inspect_local_ipa() {
        let d = tempfile::tempdir().unwrap();
        let path = std::env::var("ORBIT_TEST_IPA").unwrap();
        let app = unpack(Path::new(&path), d.path()).unwrap();
        assert!(!app.join("Watch").exists());
        let mut bundle = isideload::sideload::application::Application::new(app).unwrap();
        let id = bundle.main_bundle_id().unwrap();
        bundle
            .update_bundle_id(&id, &format!("{id}.TESTTEAM01"))
            .unwrap();
    }
    #[test]
    fn signing_errors() {
        assert_eq!(classify("Failed to sign app /7460/file", 25), 51);
        assert_eq!(classify("Failed to retrieve certificate identity", 25), 47);
        assert_eq!(classify("Failed to register app ids", 25), 48);
        assert_eq!(classify("Failed to download provisioning profile", 25), 50);
        assert_eq!(classify("Maximum number of certificates reached", 25), 32);
    }
    #[test]
    fn valid_ipa_excludes_watch() {
        use zip::write::SimpleFileOptions;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("test.ipa");
        let mut zip = zip::ZipWriter::new(File::create(&path).unwrap());
        let info=b"<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>example.orbit-test</string><key>CFBundleExecutable</key><string>Test</string></dict></plist>";
        for (name, bytes) in [
            ("Info.plist", &info[..]),
            ("Test", &b"fixture"[..]),
            ("Watch/Watch.app/Info.plist", &info[..]),
        ] {
            zip.start_file(
                format!("Payload/Test.app/{name}"),
                SimpleFileOptions::default(),
            )
            .unwrap();
            zip.write_all(bytes).unwrap();
        }
        zip.finish().unwrap();
        assert!(valid_download(&path).unwrap());
        assert_eq!(main_info(&path, 4096).unwrap(), &info[..]);
        assert!(main_info(&path, 12).is_none());
        let app = unpack(&path, dir.path()).unwrap();
        assert!(app.join("Test").exists());
        assert!(!app.join("Watch").exists());
    }

    #[test]
    fn reject_bad_ipa() {
        let d = tempfile::tempdir().unwrap();
        let path = d.path().join("bad.ipa");
        fs::write(&path, b"PKfake").unwrap();
        assert!(!valid_download(&path).unwrap_or(false));
        assert!(unpack(&path, d.path()).is_err())
    }
}

#[test]
#[ignore]
fn embedded_seed() {
    let path = PathBuf::from(std::env::var("HARNESS_SEED").unwrap());
    assert!(unpack(&path, tempfile::tempdir().unwrap().path()).is_err());
    let temp = tempfile::tempdir().unwrap();
    let app = unpack_checked(&path, temp.path(), true).unwrap();
    assert_eq!(
        fs::read(path).unwrap(),
        fs::read(app.join("Harness.seed")).unwrap()
    );
}

// Verify ZIP structure and entry CRCs before promoting a network download.
fn valid_download(path: &Path) -> std::io::Result<bool> {
    use std::io::{Read, Error, ErrorKind};
    let mut zip = zip::ZipArchive::new(File::open(path)?)?;
    if zip.len() > 100000 { return Ok(false); }
    let mut remaining = 6u64 << 30;
    let mut apps = 0;
    for i in 0..zip.len() {
        let mut item = zip.by_index(i)?;
        if item.is_symlink() || item.enclosed_name().is_none() || item.size() > remaining { return Ok(false); }
        let name = item.name().map_err(|_| Error::from(ErrorKind::InvalidData))?;
        let parts: Vec<_> = name.split('/').collect();
        if matches!(parts.as_slice(), ["Payload", bundle, "Info.plist"] if bundle.ends_with(".app")) {
            apps += 1;
        }
        let len = item.size();
        if std::io::copy(&mut item.by_ref().take(len+1), &mut std::io::sink())? != len { return Ok(false); }
        remaining -= len;
    }
    Ok(apps == 1)
}

#[no_mangle]
pub unsafe extern "C" fn orbit_validate_ipa(path: *const std::os::raw::c_char) -> i32 {
    if path.is_null() { return 0; }
    std::panic::catch_unwind(|| {
        let Ok(path) = (unsafe { std::ffi::CStr::from_ptr(path) }).to_str() else { return 0 };
        i32::from(valid_download(Path::new(path)).unwrap_or(false))
    }).unwrap_or(0)
}

// Read only the root application manifest. Extensions and Watch bundles
// must never determine the name or compatibility of the selected app.
fn main_info(path: &Path, limit: usize) -> Option<Vec<u8>> {
    use std::io::Read;
    let mut archive = zip::ZipArchive::new(File::open(path).ok()?).ok()?;
    if archive.len() > 100_000 { return None; }
    let mut found = None;
    for i in 0..archive.len() {
        let item = archive.by_index(i).ok()?;
        let path = item.name().ok()?;
        let mut parts = path.split('/');
        if parts.next() != Some("Payload")
            || !parts.next()?.ends_with(".app")
            || parts.next() != Some("Info.plist") || parts.next().is_some() { continue; }
        if found.is_some() || item.is_symlink() || item.size() > limit as u64 { return None; }
        let size = item.size() as usize;
        let mut bytes = Vec::with_capacity(size);
        item.take(size as u64 + 1).read_to_end(&mut bytes).ok()?;
        if bytes.len() != size { return None; }
        found = Some(bytes);
    }
    found
}

// SAFETY: caller owns the NUL-terminated path and a writable buffer of capacity bytes.
#[no_mangle]
pub unsafe extern "C" fn harness_ipa_info(path: *const std::os::raw::c_char, output: *mut u8, capacity: i32) -> i32 {
    if path.is_null() || output.is_null() || !(1..=4_194_304).contains(&capacity) { return 0; }
    std::panic::catch_unwind(|| {
        let Ok(path) = (unsafe { std::ffi::CStr::from_ptr(path) }).to_str() else { return 0 };
        let Some(data) = main_info(Path::new(path),capacity as usize) else { return 0 };
        unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(),output,data.len()) };
        data.len() as i32
    }).unwrap_or(0)
}
