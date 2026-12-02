"""Every number the article reports. Run it and check them."""
import os
from collections import Counter

from crypto import FieldCrypto

KEYS = {1: os.urandom(32), 2: os.urandom(32)}
BLIND = {1: os.urandom(32), 2: os.urandom(32)}
AAD = b"tenant=1111|table=patients|col=email"


def aead_binds_the_ciphertext_to_its_place() -> None:
    print("== AES-GCM: the AAD binds the ciphertext to tenant + table + column ==")
    fc = FieldCrypto(KEYS, BLIND, current=1)
    row = fc.encrypt("ana@example.com", AAD)
    print("  correct AAD  ->", fc.decrypt(row, AAD))
    try:
        fc.decrypt(row, b"tenant=2222|table=patients|col=email")
    except Exception as exc:
        print(f"  another tenant's AAD -> {type(exc).__name__}: does not decrypt")


def the_hmac_normalises_nothing() -> None:
    print("\n== The blind index normalises nothing for you ==")
    fc = FieldCrypto(KEYS, BLIND, current=1)
    a = fc.blind_index("ana@example.com")
    print("  same text -> same index:      ", a == fc.blind_index("ana@example.com"))
    print("  different text -> different index:", a != fc.blind_index("bob@example.com"))
    print("  case-insensitive by itself?   ", fc.blind_index("ANA@EXAMPLE.COM") == a)
    print("  -> normalisation is your job, and changing it invalidates every stored index")


def truncation_collisions(n: int = 200_000) -> None:
    print(f"\n== Truncating the blind index: measured over {n:,} distinct values ==")
    fc = FieldCrypto(KEYS, BLIND, current=1)
    values = [f"user{i}@example.com" for i in range(n)]
    print(f"  {'bits':>5} {'distinct':>10} {'collisions':>11} {'rows per lookup':>17}")
    for bits in (16, 24, 32, 48, 64, 128):
        counts = Counter(fc.blind_index(v, bits=bits) for v in values)
        per_lookup = sum(c * c for c in counts.values()) / n
        print(f"  {bits:>5} {len(counts):>10,} {n - len(counts):>11,} {per_lookup:>17.2f}")
    print("  -> blurring only starts at 16 bits, and costs ~4x rows to decrypt per lookup")


def low_cardinality_leaks_the_distribution() -> None:
    print("\n== The leak that remains: low cardinality ==")
    fc = FieldCrypto(KEYS, BLIND, current=1)
    column = (["active"] * 6000 + ["discharged"] * 2500 + ["referred"] * 1000
              + ["deceased"] * 400 + ["closed"] * 100)
    counts = Counter(fc.blind_index(v) for v in column)
    print(f"  rows: {len(column):,} · distinct values in the column: {len(set(column))}")
    print(f"  distinct blind indexes: {len(counts)}  <- the exact number is visible")
    for i, (digest, n) in enumerate(counts.most_common(), 1):
        print(f"    group {i}: {n:>5} rows ({100 * n / len(column):>4.1f}%)  {digest.hex()[:12]}…")
    print("  -> nothing decrypts, but the structure IS the data in a 5-value column")


def rotating_the_blind_index_key_breaks_lookups_silently() -> None:
    print("\n== Rotation: the ciphertext survives, the lookup does not ==")
    fc1 = FieldCrypto(KEYS, BLIND, current=1)
    table = [
        {"id": i, "enc": fc1.encrypt(f"u{i}@x.com", AAD), "bidx": fc1.blind_index(f"u{i}@x.com")}
        for i in range(5)
    ]
    fc2 = FieldCrypto(KEYS, BLIND, current=2)   # key rotated; app now writes with v2

    print("  row 0 key_version:", table[0]["enc"].key_version,
          "· still decrypts:", fc2.decrypt(table[0]["enc"], AAD))

    target = "u3@x.com"
    hits = [r for r in table if r["bidx"] == fc2.blind_index(target)]
    print(f"  looking up {target} with the v2 index -> {len(hits)} rows")
    print("  no exception, no error. Zero rows for a record that is right there.")

    candidates = {fc2.blind_index(target, version=v) for v in (1, 2)}
    hits = [r for r in table if r["bidx"] in candidates]
    print(f"  looking up across live versions [1, 2] -> {len(hits)} row(s)")
    print("  -> the query becomes IN (...), one entry per live version, and never shrinks")


if __name__ == "__main__":
    aead_binds_the_ciphertext_to_its_place()
    the_hmac_normalises_nothing()
    truncation_collisions()
    low_cardinality_leaks_the_distribution()
    rotating_the_blind_index_key_breaks_lookups_silently()
