"""Build and verify release metadata locally. Never copy signing keys to the repository."""
import re, base64, datetime, hashlib, io, json, os, pathlib, plistlib, subprocess, sys, zipfile
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from release_keys import get,mobile

folder=pathlib.Path(sys.argv[1]).resolve()
config=json.loads(pathlib.Path("Desktop/src-tauri/tauri.conf.json").read_text())
version=config["version"]
prefix=f"https://github.com/iHarness/Harness-Website/releases/download/v{version}/"
def dump(name,value):
    (folder/name).write_text(json.dumps(value,ensure_ascii=False,indent=2)+"\n")
def sha(data):
    return hashlib.sha256(data).hexdigest()
def b64(data):
    return base64.b64encode(data).decode()
def validate_mobile():
    with zipfile.ZipFile(folder/'Harness.ipa') as ipa:
        assert ipa.testzip() is None
        root="Payload/Orbit.app/"
        seed=ipa.read(root+"Harness.seed")
        with zipfile.ZipFile(io.BytesIO(seed)) as archive:
            assert archive.testzip() is None
            assert set(ipa.namelist())==set(archive.namelist())|{root+"Harness.seed"}
            for file in archive.namelist():
                assert not file.endswith(('.mobileprovision','.p12','.pem','.key','.mobiledevicepairing','.conf','Harness.seed'))
                assert ipa.read(file)==archive.read(file)
            info=plistlib.loads(archive.read(root+"Info.plist"))
            assert info['CFBundleIdentifier']=="com.smokedevv.orbit"
            phone_version=info['CFBundleShortVersionString']
            assert re.fullmatch(r'[0-9]+[.][0-9]+[.][0-9]+',phone_version)
            assert len(info['CFBundleIcons']['CFBundleAlternateIcons'])==7
            assert int(info['CFBundleVersion'])>41
            assert root+"PlugIns/OrbitWidget.appex/OrbitWidget" in archive.namelist()
            assert b64(mobile().public_key().public_bytes_raw()).encode() in archive.read(root+'Orbit')
    (folder/"Harness.seed").write_bytes(seed)
    metadata=dict(version=phone_version,ipa_sha256=sha((folder/'Harness.ipa').read_bytes()),ipa_size=(folder/'Harness.ipa').stat().st_size,build=int(info["CFBundleVersion"]),size=len(seed),sha256=sha(seed))
    if '--beta' in sys.argv:
        assert '--mobile' in sys.argv
        metadata['channel']='beta'
    message=json.dumps(metadata,separators=(',',':')).encode()
    sig=mobile().sign(message)
    mobile().public_key().verify(sig,message)
    dump('beta.json' if '--beta' in sys.argv else 'ios.json',dict(message=b64(message),signature=b64(sig)))
    print('Verified signed iPhone feed',phone_version,info['CFBundleVersion'])
def desktop(file):
    path=folder/file
    assert get("public")==config["plugins"]["updater"]["pubkey"]
    if "--reuse-desktop" not in sys.argv:
        env=dict(os.environ,TAURI_SIGNING_PRIVATE_KEY=get("desktop"),TAURI_SIGNING_PRIVATE_KEY_PASSWORD="")
        subprocess.run(["bun","run","tauri","signer","sign","--app-version",version,str(path)],check=True,env=env,cwd="Desktop",stdout=subprocess.DEVNULL)
    signature=pathlib.Path(str(path)+".sig").read_text().strip()
    raw=base64.b64decode(signature).decode().splitlines()
    key=base64.b64decode(base64.b64decode(get("public")).decode().splitlines()[1])
    packet=base64.b64decode(raw[1])
    assert packet[2:10]==key[2:10] and packet[:2] in (b'ED',b'Ed')
    verifier=Ed25519PublicKey.from_public_bytes(key[10:])
    binary=path.read_bytes()
    verifier.verify(packet[10:],hashlib.blake2b(binary).digest() if packet[:2]==b'ED' else binary)
    comment=raw[2].removeprefix('trusted comment: ')
    verifier.verify(base64.b64decode(raw[3]),packet[10:]+comment.encode())
    assert "version:"+version in comment.split("\t")
    print("Verified",file,version)
    return {"signature":signature,"url":prefix+file}
if __name__=='__main__':
    validate_mobile()
    if '--mobile' in sys.argv: sys.exit()
    files={'linux-x86_64':'Harness-Linux-amd64.deb','windows-x86_64':'Harness-Windows-x64.exe'}
    platforms={k:desktop(v) for k,v in files.items()}
    if '--reuse-desktop' in sys.argv:
        old=json.loads((folder/'latest.json').read_text())
        assert old['version']==version and old['platforms']==platforms
    else:
        dump('latest.json',dict(version=version,notes="Harness "+version,pub_date=datetime.datetime.now(datetime.timezone.utc).isoformat(),platforms=platforms))
    (folder/'SHA256SUMS.txt').write_text(''.join(sha((folder/name).read_bytes())+'  '+name+'\n' for name in [*files.values(),'Harness.ipa','Harness.seed','ios.json','latest.json']))
