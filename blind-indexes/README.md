# Blind indexes on encrypted fields · Python + PostgreSQL

Companion artifact for the article [*Searching Encrypted Data Without Decrypting It: Blind Indexes in Practice*](https://renovell.com/en/blog/blind-indexes-in-practice) (in Spanish: [*Buscar sobre datos cifrados sin descifrarlos: índices ciegos en la práctica*](https://renovell.com/es/blog/indices-ciegos-en-la-practica)).

Field-level AES-GCM with an HMAC blind index, plus the measurements the article reports.

## Run it

```bash
pip install cryptography
python measure.py          # collisions, low-cardinality leak, rotation
psql -f schema.sql         # 300k rows + the two indexes, for the query plans
```

## What each script shows

| Script | Finding |
|---|---|
| `crypto.py` | AES-GCM with AAD bound to tenant + table + column, and the truncatable HMAC blind index |
| `measure.py` | Truncation collision table, the low-cardinality distribution leak, and the silent rotation failure |
| `schema.sql` | 300k rows with realistic emails, a unique blind index and a plaintext index: both equality plans, the duplicate-key error (expected), `ORDER BY` on each column, the `IN (...)` lookups over 1/2/3/5 key versions, and the disk sizes |

## The three findings worth reproducing

1. **Equality costs nothing.** `Index Scan`, 4 buffers, identical to the plaintext index.
2. **Low cardinality leaks the whole distribution.** 5 distinct blind indexes over 10k rows,
   with exact frequencies. Truncating to blur only works at 16 bits, and then every lookup
   returns ~4 rows to decrypt and filter.
3. **The blind index cannot be rotated lazily.** After rotating its key, lookups return
   **zero rows with no error**. The fix is `IN (...)` over every live version, which grows
   with each rotation and never shrinks on its own.

Measured on PostgreSQL 18.4, cryptography 48.0.0, Python 3.12.10.

## CI

`ci.sh` runs `measure.py` and `schema.sql` (on a throwaway database at `$PGHOST`) and fails
unless the article's figures reproduce: exact plans and buffers (4 = 4; 1/2/3/5 versions -> 4/7/10/16),
the duplicate-key error, the `ORDER BY` rows, 90 · 17 · 20 MB, 28.3 / 56.3 bytes, the 5-group
distribution and the silent rotation; the random-key truncation table only within statistical bounds.
