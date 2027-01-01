-- Whole packets lie in files under /data/packets. These tables say where, and hold no packet.
CREATE TABLE packet_runs (
  id           serial PRIMARY KEY,
  device       text NOT NULL REFERENCES devices(id),
  run          uuid NOT NULL,                -- the phone makes one each time its VPN starts
  got          int4multirange NOT NULL DEFAULT '{}',   -- the messages on disk
  seen         timestamptz NOT NULL DEFAULT now(),
  UNIQUE (device, run)
);
CREATE TABLE packet_files (
  id           bigserial PRIMARY KEY,        -- also its name
  run          integer NOT NULL REFERENCES packet_runs(id),
  size         bigint NOT NULL DEFAULT 0,    -- what counts. Anything behind it is a write that was cut off
  kept         boolean NOT NULL DEFAULT false,  -- only evidence is left in it
  first_us     bigint NOT NULL,
  last_us      bigint NOT NULL,
  received     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON packet_files (run, id);
CREATE TABLE packet_flows (                  -- one connection in one run
  run          integer NOT NULL REFERENCES packet_runs(id) ON DELETE CASCADE,
  n            bigint NOT NULL,
  record       uuid,                         -- its flow record, which comes when the connection ends
  app          text,
  host         text,
  packets      bigint NOT NULL DEFAULT 0,
  bytes        bigint NOT NULL DEFAULT 0,
  first_us     bigint,
  last_us      bigint,
  PRIMARY KEY (run, n)
);
CREATE INDEX ON packet_flows (record) WHERE record IS NOT NULL;
CREATE TABLE packet_chunks (                 -- the packets of one connection in one message
  run          integer NOT NULL,
  flow         bigint NOT NULL,
  seq          integer NOT NULL,
  file         bigint NOT NULL REFERENCES packet_files(id) ON DELETE CASCADE,
  pos          bigint NOT NULL,
  size         integer NOT NULL,
  packets      integer NOT NULL,
  first_us     bigint NOT NULL,
  last_us      bigint NOT NULL,
  PRIMARY KEY (run, flow, seq)
);
CREATE INDEX ON packet_chunks (file);
CREATE TABLE packet_gaps (                   -- what the phone dropped just before a message
  run          integer NOT NULL REFERENCES packet_runs(id) ON DELETE CASCADE,
  seq          integer NOT NULL,
  lost         bigint NOT NULL,
  PRIMARY KEY (run, seq)
);
