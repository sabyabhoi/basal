//! AES-256-GCM for Google tokens at rest. Output layout: 12-byte random nonce, then the
//! ciphertext with its 16-byte tag. The key is `TOKEN_ENCRYPTION_KEY` (32 bytes).

use aes_gcm::{
    Aes256Gcm, Nonce,
    aead::{Aead, KeyInit},
};

const NONCE_LEN: usize = 12;

pub type Key = [u8; 32];

#[derive(Debug, thiserror::Error)]
pub enum CryptoError {
    #[error("random source failed")]
    Rng,
    #[error("ciphertext is invalid or was tampered with")]
    Invalid,
}

pub fn encrypt(key: &Key, plaintext: &[u8]) -> Result<Vec<u8>, CryptoError> {
    let cipher = Aes256Gcm::new(key.into());
    let mut nonce = [0u8; NONCE_LEN];
    getrandom::fill(&mut nonce).map_err(|_| CryptoError::Rng)?;
    let sealed = cipher
        .encrypt(&Nonce::from(nonce), plaintext)
        .map_err(|_| CryptoError::Invalid)?;
    let mut out = Vec::with_capacity(NONCE_LEN + sealed.len());
    out.extend_from_slice(&nonce);
    out.extend_from_slice(&sealed);
    Ok(out)
}

pub fn decrypt(key: &Key, blob: &[u8]) -> Result<Vec<u8>, CryptoError> {
    if blob.len() < NONCE_LEN {
        return Err(CryptoError::Invalid);
    }
    let (nonce, sealed) = blob.split_at(NONCE_LEN);
    let nonce: [u8; NONCE_LEN] = nonce.try_into().map_err(|_| CryptoError::Invalid)?;
    Aes256Gcm::new(key.into())
        .decrypt(&Nonce::from(nonce), sealed)
        .map_err(|_| CryptoError::Invalid)
}

/// Decrypts a blob that holds UTF-8 (every token we store).
pub fn decrypt_string(key: &Key, blob: &[u8]) -> Result<String, CryptoError> {
    String::from_utf8(decrypt(key, blob)?).map_err(|_| CryptoError::Invalid)
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: Key = [7; 32];

    #[test]
    fn round_trip_with_fresh_nonces() {
        let a = encrypt(&KEY, b"refresh-token").unwrap();
        let b = encrypt(&KEY, b"refresh-token").unwrap();
        assert_ne!(a, b, "nonce must be random");
        assert_eq!(a.len(), 12 + 13 + 16);
        assert_eq!(decrypt_string(&KEY, &a).unwrap(), "refresh-token");
    }

    #[test]
    fn tampering_or_wrong_key_fails() {
        let mut blob = encrypt(&KEY, b"secret").unwrap();
        assert!(decrypt(&[8; 32], &blob).is_err());
        let last = blob.len() - 1;
        blob[last] ^= 1;
        assert!(decrypt(&KEY, &blob).is_err());
        blob[last] ^= 1;
        blob[0] ^= 1;
        assert!(decrypt(&KEY, &blob).is_err());
        assert!(decrypt(&KEY, &[1, 2, 3]).is_err());
    }
}
