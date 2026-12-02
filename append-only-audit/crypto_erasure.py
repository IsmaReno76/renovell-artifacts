"""Crypto-shredding: satisfy erasure without deleting the audit row."""
import hashlib
import json
import os
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

# One data key per subject. The keystore is what gets deleted, not the log.
keystore: dict[str, bytes] = {}


def key_for(subject: str) -> bytes:
    return keystore.setdefault(subject, os.urandom(32))


def write_event(subject: str, payload: str) -> dict:
    nonce = os.urandom(12)
    ct = AESGCM(key_for(subject)).encrypt(nonce, payload.encode(), subject.encode())
    return {"subject": subject, "nonce": nonce, "ct": ct}


def read_event(row: dict) -> str:
    k = keystore.get(row["subject"])
    if k is None:
        raise LookupError("key destroyed: the event exists, its content does not")
    return AESGCM(k).decrypt(row["nonce"], row["ct"], row["subject"].encode()).decode()


def chain_head(log: list[dict]) -> str:
    """Hash chain over the stored rows, as append_only.sql does: each hash covers the
    row's fields (an unambiguous JSON encoding) plus the previous hash. The ciphertext
    is what is stored, so it is what gets hashed."""
    prev = "00"
    for i, r in enumerate(log, start=1):
        fields = [i, r["subject"], r["nonce"].hex(), r["ct"].hex(), prev]
        prev = hashlib.sha256(json.dumps(fields).encode()).hexdigest()
    return prev


if __name__ == "__main__":
    log = [write_event("patient:1", "diagnosis viewed by dr. X"),
           write_event("patient:2", "record exported")]
    head_before = chain_head(log)

    print("before erasure:")
    for r in log:
        print("  ", r["subject"], "->", read_event(r))

    del keystore["patient:1"]          # the erasure request
    print("\nafter destroying patient:1's key:")
    for r in log:
        try:
            print("  ", r["subject"], "->", read_event(r))
        except LookupError as e:
            print("  ", r["subject"], "->", e)

    head_after = chain_head(log)       # recomputed from the rows, not remembered
    if head_after != head_before:
        raise SystemExit("hash chain head changed: erasure modified the stored rows")
    print("\nrows still in the log:", len(log))
    # The head value itself changes on every run (random keys and nonces); what is
    # checked is that it is the same before and after the erasure.
    print("hash chain recomputed from the rows: head identical before and after erasure")
    print("what is gone is the ability to read one subject's content")
