CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- Devices ---------------------------------------------------------------
CREATE TABLE devices (
  id           text PRIMARY KEY,
  name         text NOT NULL,
  kind         text NOT NULL DEFAULT 'phone',
  model        text,
  sign_key     bytea NOT NULL,              -- ECDSA P-256, SubjectPublicKeyInfo
  seal_key     bytea NOT NULL,              -- X25519, what the server encrypts to
  approves     boolean NOT NULL DEFAULT false,
  state        text NOT NULL DEFAULT 'pending' CHECK (state IN ('pending','active','removed')),
  digits       text NOT NULL,
  paired_at    timestamptz NOT NULL DEFAULT now(),
  last_seen    timestamptz,
  last_route   text
);

CREATE TABLE batches (
  device       text NOT NULL REFERENCES devices(id),
  id           uuid NOT NULL,
  received     timestamptz NOT NULL DEFAULT now(),
  route        text NOT NULL,
  live         boolean NOT NULL DEFAULT false,
  bytes        integer NOT NULL,
  stored       integer NOT NULL,
  duplicates   integer NOT NULL,
  refused      integer NOT NULL,
  receipt      jsonb NOT NULL,
  PRIMARY KEY (device, id)
);
CREATE INDEX ON batches (received DESC);

CREATE TABLE refusals (
  id           bigserial PRIMARY KEY,
  device       text NOT NULL REFERENCES devices(id),
  record       text,
  kind         text,
  reason       text NOT NULL,
  at           timestamptz NOT NULL DEFAULT now(),
  seen         boolean NOT NULL DEFAULT false
);

-- Everything the devices send -------------------------------------------
CREATE TABLE records (
  id           uuid PRIMARY KEY,
  device       text NOT NULL REFERENCES devices(id),
  kind         text NOT NULL,
  v            integer NOT NULL DEFAULT 1,
  rev          integer NOT NULL DEFAULT 0,
  at           timestamptz NOT NULL,
  received     timestamptz NOT NULL DEFAULT now(),
  session      uuid,
  labels       text[] NOT NULL DEFAULT '{}',
  lat          double precision,
  lon          double precision,
  rounded_m    integer,
  app          text,
  host         text,
  body         jsonb NOT NULL,
  sealed       bytea,                        -- encrypted to the contents key
  evidence     boolean NOT NULL DEFAULT false,
  bytes        integer NOT NULL,
  words        text NOT NULL DEFAULT ''
);
CREATE INDEX records_kind    ON records (kind, at DESC, id DESC);
CREATE INDEX records_at      ON records (at DESC, id DESC);
CREATE INDEX records_app     ON records (app, kind, at DESC)  WHERE app IS NOT NULL;
CREATE INDEX records_host    ON records (host, at DESC)       WHERE host IS NOT NULL;
CREATE INDEX records_session ON records (session, at)         WHERE session IS NOT NULL;
CREATE INDEX records_place   ON records (kind, lat, lon)      WHERE lat IS NOT NULL;
CREATE INDEX records_words   ON records USING gin (words gin_trgm_ops);

-- Large items, stored on disk under their SHA-256 ------------------------
CREATE TABLE files (
  sha          text PRIMARY KEY,
  device       text REFERENCES devices(id),
  size         bigint NOT NULL,
  parts        integer NOT NULL,
  have         integer[] NOT NULL DEFAULT '{}',
  complete     boolean NOT NULL DEFAULT false,
  parent       text REFERENCES files(sha) ON DELETE SET NULL,   -- an edited copy points at its original
  note         text,
  at           timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE record_files (
  record       uuid NOT NULL REFERENCES records(id) ON DELETE CASCADE,
  sha          text NOT NULL,
  PRIMARY KEY (record, sha)
);
CREATE INDEX ON record_files (sha);

-- Investigations ---------------------------------------------------------
CREATE TABLE findings (
  id           uuid PRIMARY KEY,
  device       text REFERENCES devices(id),
  app          text,
  target       text,
  title        text NOT NULL,
  detail       text NOT NULL DEFAULT '',
  severity     text NOT NULL DEFAULT 'wait' CHECK (severity IN ('stop','leak','wait','ok')),
  area         text,
  state        text NOT NULL DEFAULT 'open' CHECK (state IN ('suggested','open','accepted','fixed','dismissed')),
  by           text NOT NULL DEFAULT 'check',
  model        text,
  tool         text,
  facts        jsonb NOT NULL DEFAULT '{}',
  next         text NOT NULL DEFAULT '',
  evidence     uuid[] NOT NULL DEFAULT '{}',
  run          uuid,
  rev          integer NOT NULL DEFAULT 0,
  at           timestamptz NOT NULL,
  changed      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON findings (state, at DESC);

CREATE TABLE collections (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name         text NOT NULL,
  why          text NOT NULL DEFAULT '',
  scope        jsonb NOT NULL DEFAULT '{}',
  done         text[] NOT NULL DEFAULT '{}',
  at           timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE collection_items (
  collection   uuid NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
  ref_kind     text NOT NULL,                -- record, finding, app, server, run
  ref          text NOT NULL,
  title        text NOT NULL,
  note         text NOT NULL DEFAULT '',
  sha          text,                         -- fingerprint of what was added, at that moment
  at           timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (collection, ref_kind, ref)
);

-- NFC library ------------------------------------------------------------
CREATE TABLE tags (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name         text NOT NULL,
  type         text NOT NULL,
  ndef         bytea NOT NULL,               -- encrypted with the server's own key
  lock         boolean NOT NULL DEFAULT false,
  written      integer NOT NULL DEFAULT 0,
  made_on      text NOT NULL DEFAULT 'web',
  rev          integer NOT NULL DEFAULT 1,
  changed      timestamptz NOT NULL DEFAULT now()
);

-- Radio ------------------------------------------------------------------
CREATE TABLE decoders (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name         text NOT NULL,
  fields       jsonb NOT NULL,
  at           timestamptz NOT NULL DEFAULT now()
);

-- Satellites and reference data fetched by the worker ---------------------
CREATE TABLE orbits (
  norad        integer NOT NULL,
  epoch        timestamptz NOT NULL,
  name         text NOT NULL,
  omm          jsonb NOT NULL,
  PRIMARY KEY (norad, epoch)
);

-- AI ---------------------------------------------------------------------
CREATE TABLE ai_providers (
  id           text PRIMARY KEY,
  enabled      boolean NOT NULL DEFAULT false,
  key          bytea,                        -- encrypted so that only the AI worker can read it
  last4        text,
  model        text,
  monthly_cap  numeric NOT NULL DEFAULT 10,
  checked      timestamptz,
  note         text
);
INSERT INTO ai_providers (id) VALUES ('ollama'), ('claude'), ('openai'), ('gemini');

CREATE TABLE ai_runs (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  question     text NOT NULL,
  source       jsonb NOT NULL,
  provider     text NOT NULL,
  model        text NOT NULL,
  cap          numeric NOT NULL DEFAULT 1,
  state        text NOT NULL DEFAULT 'building'
               CHECK (state IN ('building','waiting','queued','running','needs_you','finished','failed','stopped')),
  why          text,
  answer       text,
  records      integer NOT NULL DEFAULT 0,
  bytes        integer NOT NULL DEFAULT 0,
  tokens_in    bigint NOT NULL DEFAULT 0,
  tokens_out   bigint NOT NULL DEFAULT 0,
  cost         numeric,
  price_in     numeric,
  price_out    numeric,
  at           timestamptz NOT NULL DEFAULT now(),
  started      timestamptz,
  ended        timestamptz
);
CREATE TABLE ai_pack (
  run          uuid NOT NULL REFERENCES ai_runs(id) ON DELETE CASCADE,
  n            integer NOT NULL,
  record       uuid NOT NULL,
  kind         text NOT NULL,
  at           timestamptz NOT NULL,
  app          text,
  host         text,
  line         jsonb NOT NULL,
  PRIMARY KEY (run, n)
);
CREATE TABLE ai_steps (
  run          uuid NOT NULL REFERENCES ai_runs(id) ON DELETE CASCADE,
  n            integer NOT NULL,
  title        text NOT NULL,
  tool         text NOT NULL,
  args         jsonb NOT NULL,
  result       text NOT NULL,
  ok           boolean NOT NULL DEFAULT true,
  at           timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (run, n)
);

-- Access -----------------------------------------------------------------
CREATE TABLE passkeys (
  id           bytea PRIMARY KEY,
  name         text NOT NULL,
  public_key   bytea NOT NULL,
  sign_count   bigint NOT NULL DEFAULT 0,
  transports   text[] NOT NULL DEFAULT '{}',
  synced       boolean NOT NULL DEFAULT false,
  wrap         text,                         -- the contents key, wrapped by this passkey in the browser
  at           timestamptz NOT NULL DEFAULT now(),
  used         timestamptz
);
CREATE TABLE browsers (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  secret       bytea NOT NULL,
  previous     bytea,
  rotated      timestamptz NOT NULL DEFAULT now(),
  confirmed    timestamptz DEFAULT now(),  -- when the newest secret was first used
  passkey      bytea REFERENCES passkeys(id) ON DELETE CASCADE,
  name         text NOT NULL,
  trusted_days integer,                      -- null: ends with the browser, or after 1 hour idle
  route        text NOT NULL,
  address      text,
  proved       timestamptz NOT NULL DEFAULT now(),
  at           timestamptz NOT NULL DEFAULT now(),
  seen         timestamptz NOT NULL DEFAULT now(),
  ended        timestamptz
);
CREATE TABLE recovery_codes (
  hash         bytea PRIMARY KEY,
  used         timestamptz
);
CREATE TABLE audit (
  id           bigserial PRIMARY KEY,
  at           timestamptz NOT NULL DEFAULT now(),
  who          text NOT NULL,
  what         text NOT NULL,
  detail       jsonb NOT NULL DEFAULT '{}'
);
-- The log can be added to, never changed.
CREATE FUNCTION audit_is_fixed() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION 'the audit log cannot be changed'; END $$;
CREATE TRIGGER audit_fixed BEFORE UPDATE OR DELETE ON audit
  FOR EACH ROW EXECUTE FUNCTION audit_is_fixed();

-- Cleaning, jobs, settings -------------------------------------------------
CREATE TABLE labels (                        -- the same address always gets the same label
  kind         text NOT NULL,
  hash         bytea NOT NULL,
  n            integer NOT NULL,
  PRIMARY KEY (kind, hash)
);
CREATE TABLE cleanings (
  id           bigserial PRIMARY KEY,
  at           timestamptz NOT NULL DEFAULT now(),
  deleted      jsonb NOT NULL DEFAULT '{}',
  rounded      integer NOT NULL DEFAULT 0,
  files        integer NOT NULL DEFAULT 0,
  seconds      real NOT NULL DEFAULT 0
);
CREATE TABLE jobs (
  name         text PRIMARY KEY,
  last         timestamptz,
  ok           boolean,
  note         text
);
CREATE TABLE settings (
  key          text PRIMARY KEY,
  value        jsonb NOT NULL
);
