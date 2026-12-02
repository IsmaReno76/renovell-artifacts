-- 300k rows for comparing query plans. Core functions only: no pgcrypto needed.
-- Deterministic: every value derives from the row number, so re-running gives the same data.
--
-- Stand-ins, because the database never sees keys in the real design:
--   * email_bidx  = first 16 bytes of sha256('k<version>:' || email). In production it is a
--                   truncated HMAC computed by the application (crypto.py); the shape on disk
--                   (16 fixed bytes, uniformly distributed) is the same.
--   * email_ct    = pseudo-random bytes of the exact size AES-GCM produces for the email:
--                   len(plaintext) + 16-byte tag. With the 12-byte nonce in email_nonce, each
--                   row stores 12 + len(plaintext) + 16 bytes, as crypto.py does. The bytes are
--                   not a real ciphertext; only their length matters for the disk measurement.
DROP TABLE IF EXISTS patients;
CREATE TABLE patients (
  id           bigserial PRIMARY KEY,
  tenant_id    uuid NOT NULL,
  email_ct     bytea NOT NULL,      -- AES-GCM ciphertext + tag
  email_nonce  bytea NOT NULL,      -- 12-byte nonce
  key_version  smallint NOT NULL,
  email_bidx   bytea NOT NULL,      -- truncated HMAC (16 bytes)
  email_plain  text                 -- ONLY to compare plans; would not exist in production
);

-- Realistic addresses: firstname.lastname<n>@domain, 20 to 30 characters.
INSERT INTO patients (tenant_id, email_ct, email_nonce, key_version, email_bidx, email_plain)
SELECT '11111111-1111-1111-1111-111111111111',
       substring(sha256(('ct'||i)::bytea) || sha256(('ct2'||i)::bytea) for length(e) + 16),
       substring(sha256(('n'||i)::bytea) for 12),
       1,
       substring(sha256(('k1:'||e)::bytea) for 16),
       e
FROM generate_series(1, 300000) AS i,
     LATERAL (SELECT (ARRAY['ana','luis','maria','jorge','lucia','pablo','elena','david',
                            'carmen','javier','laura','sergio','marta','raul','sara',
                            'alberto','irene','daniel','paula','manuel'])[i % 20 + 1]
                  || '.' ||
                     (ARRAY['garcia','lopez','martin','sanchez','perez','gomez','ruiz',
                            'diaz','moreno','alonso','romero','navarro','torres',
                            'dominguez','vazquez','ramos','gil','serrano','blanco',
                            'molina'])[(i / 20) % 20 + 1]
                  || i || '@' ||
                     (ARRAY['gmail.com','hotmail.com','outlook.es','yahoo.es',
                            'empresa.com'])[(i / 400) % 5 + 1] AS e) AS addr;

CREATE INDEX idx_plain ON patients (tenant_id, email_plain);
CREATE UNIQUE INDEX uq_bidx ON patients (tenant_id, email_bidx);   -- serves lookups AND uniqueness
ANALYZE patients;

-- What the generated data looks like.
SELECT round(avg(length(email_plain)), 1) AS avg_email_chars,
       min(length(email_plain))           AS min_chars,
       max(length(email_plain))           AS max_chars,
       round(avg(length(email_ct) + length(email_nonce)), 1) AS avg_stored_cipher_bytes
FROM patients;
SELECT email_plain FROM patients WHERE id IN (1, 150000, 300000) ORDER BY id;

-- Equality via the blind index: Index Scan, 4 buffers.
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM patients
WHERE tenant_id = '11111111-1111-1111-1111-111111111111'
  AND email_bidx = substring(sha256('k1:ana.garcia150000@gmail.com'::bytea) for 16);

-- The same equality in plaintext, for comparison. Identical plan.
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM patients
WHERE tenant_id = '11111111-1111-1111-1111-111111111111'
  AND email_plain = 'ana.garcia150000@gmail.com';

-- Uniqueness: the unique blind index rejects a second row with the same email.
-- The error is the expected output, so this one statement is allowed to fail.
\set ON_ERROR_STOP 0
INSERT INTO patients (tenant_id, email_ct, email_nonce, key_version, email_bidx)
SELECT tenant_id, email_ct, email_nonce, key_version, email_bidx FROM patients WHERE id = 150000;
\set ON_ERROR_STOP 1

-- ORDER BY on a blind index does not fail: it orders by HMAC. Plausible and meaningless.
SELECT b.email_plain AS "ORDER BY email_bidx", p.email_plain AS "ORDER BY email_plain"
FROM (SELECT email_plain, row_number() OVER (ORDER BY email_bidx) AS n
      FROM patients ORDER BY email_bidx LIMIT 3) b
JOIN (SELECT email_plain, row_number() OVER (ORDER BY email_plain) AS n
      FROM patients ORDER BY email_plain LIMIT 3) p USING (n)
ORDER BY n;

-- After rotating the blind-index key, a lookup must try every live version: IN (...).
-- The row was written with version 1; each extra version adds one index search.
-- 1 live version
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM patients
WHERE tenant_id = '11111111-1111-1111-1111-111111111111'
  AND email_bidx IN (substring(sha256('k1:ana.garcia150000@gmail.com'::bytea) for 16));

-- 2 live versions
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM patients
WHERE tenant_id = '11111111-1111-1111-1111-111111111111'
  AND email_bidx IN (substring(sha256('k1:ana.garcia150000@gmail.com'::bytea) for 16),
                     substring(sha256('k2:ana.garcia150000@gmail.com'::bytea) for 16));

-- 3 live versions
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM patients
WHERE tenant_id = '11111111-1111-1111-1111-111111111111'
  AND email_bidx IN (substring(sha256('k1:ana.garcia150000@gmail.com'::bytea) for 16),
                     substring(sha256('k2:ana.garcia150000@gmail.com'::bytea) for 16),
                     substring(sha256('k3:ana.garcia150000@gmail.com'::bytea) for 16));

-- 5 live versions
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM patients
WHERE tenant_id = '11111111-1111-1111-1111-111111111111'
  AND email_bidx IN (substring(sha256('k1:ana.garcia150000@gmail.com'::bytea) for 16),
                     substring(sha256('k2:ana.garcia150000@gmail.com'::bytea) for 16),
                     substring(sha256('k3:ana.garcia150000@gmail.com'::bytea) for 16),
                     substring(sha256('k4:ana.garcia150000@gmail.com'::bytea) for 16),
                     substring(sha256('k5:ana.garcia150000@gmail.com'::bytea) for 16));

-- Disk cost of each index, and of the table.
SELECT pg_size_pretty(pg_total_relation_size('patients')) AS total,
       pg_size_pretty(pg_relation_size('patients'))       AS heap,
       pg_size_pretty(pg_relation_size('uq_bidx'))        AS blind_index,
       pg_size_pretty(pg_relation_size('idx_plain'))      AS text_index;
