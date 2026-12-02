"""Field-level AES-GCM plus an HMAC blind index."""
from __future__ import annotations
import hmac, hashlib, os
from dataclasses import dataclass
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


@dataclass(frozen=True)
class Encrypted:
    ciphertext: bytes
    nonce: bytes
    key_version: int


class FieldCrypto:
    def __init__(self, keys: dict[int, bytes], blind_keys: dict[int, bytes], current: int):
        self._keys, self._blind, self.current = keys, blind_keys, current

    # ── cifrado autenticado, con AAD ──────────────────────────────────────────
    def encrypt(self, plaintext: str, aad: bytes) -> Encrypted:
        nonce = os.urandom(12)
        ct = AESGCM(self._keys[self.current]).encrypt(nonce, plaintext.encode(), aad)
        return Encrypted(ct, nonce, self.current)

    def decrypt(self, row: Encrypted, aad: bytes) -> str:
        return AESGCM(self._keys[row.key_version]).decrypt(row.nonce, row.ciphertext, aad).decode()

    # ── indice ciego: HMAC truncado, deterministico ───────────────────────────
    def blind_index(self, plaintext: str, version: int | None = None, bits: int = 256) -> bytes:
        v = self.current if version is None else version
        full = hmac.new(self._blind[v], plaintext.encode(), hashlib.sha256).digest()
        return full[: bits // 8]
