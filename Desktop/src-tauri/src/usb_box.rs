use ring::{
    aead, agreement, hkdf,
    rand::{SecureRandom, SystemRandom},
};
use sha2::{Digest, Sha256};

pub fn seal(recipient: &[u8], confirmation: &str, data: &[u8]) -> Result<Vec<u8>, &'static str> {
    let expected = format!("{:X}", Sha256::digest(recipient));
    if recipient.len() != 32 || confirmation.trim().to_uppercase() != &expected[..8] {
        return Err("Код не збігся. Звір код на вибраному iPhone.");
    }
    let error = "Не вдалося зашифрувати файл сполучення.";
    let rng = SystemRandom::new();
    let key =
        agreement::EphemeralPrivateKey::generate(&agreement::X25519, &rng).map_err(|_| error)?;
    let mut result = key
        .compute_public_key()
        .map_err(|_| error)?
        .as_ref()
        .to_vec();
    let peer = agreement::UnparsedPublicKey::new(&agreement::X25519, recipient);
    let salt = hkdf::Salt::new(hkdf::HKDF_SHA256, b"Orbit USB v1");
    let prk =
        agreement::agree_ephemeral(key, &peer, |secret| salt.extract(secret)).map_err(|_| error)?;
    let info = [recipient];
    let okm = prk
        .expand(&info, &aead::CHACHA20_POLY1305)
        .map_err(|_| error)?;
    let cipher = aead::LessSafeKey::new(okm.into());
    let mut nonce = [0; 12];
    rng.fill(&mut nonce).map_err(|_| error)?;
    result.extend_from_slice(&nonce);
    let mut body = data.to_vec();
    cipher
        .seal_in_place_append_tag(
            aead::Nonce::assume_unique_for_key(nonce),
            aead::Aad::empty(),
            &mut body,
        )
        .map_err(|_| error)?;
    result.extend_from_slice(&body);
    Ok(result)
}
