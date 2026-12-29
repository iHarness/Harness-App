import gi,base64,tempfile,subprocess,pathlib,os
gi.require_version("Secret","1")
from gi.repository import Secret
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding,PrivateFormat,PublicFormat,NoEncryption
schema=Secret.Schema.new("com.smokedevv.harness.release",Secret.SchemaFlags.NONE,{"kind":Secret.SchemaAttributeType.STRING})
def get(k):
    return Secret.password_lookup_sync(schema,{"kind":k},None)
def put(k,v):
    assert Secret.password_store_sync(schema,{"kind":k},Secret.COLLECTION_DEFAULT,"Harness release "+k,v,None)
    assert get(k)==v
def mobile():
    return Ed25519PrivateKey.from_private_bytes(base64.b64decode(get("ios")))
if __name__=="__main__":
    if not get("ios"):
        key=Ed25519PrivateKey.generate()
        put("ios",base64.b64encode(key.private_bytes(Encoding.Raw,PrivateFormat.Raw,NoEncryption())).decode())
    if not get("desktop"):
        with tempfile.TemporaryDirectory(dir='/dev/shm') as tmp:
            path=pathlib.Path(tmp)/'update.key'
            subprocess.run(['bun','run','tauri','signer','generate','--ci','-w',str(path)],cwd='Desktop',stdout=subprocess.DEVNULL,check=True)
            put("desktop",path.read_text().strip())
            put("public",path.with_suffix('.key.pub').read_text().strip())
    assert get("public")
    pathlib.Path('../desktop.pub').write_text(get("public"))
    pathlib.Path('../mobile.pub').write_text(base64.b64encode(mobile().public_key().public_bytes(Encoding.Raw,PublicFormat.Raw)).decode())
