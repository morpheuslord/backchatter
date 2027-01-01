-- Key logs (SSLKEYLOGFILE) and what they open. Names start with packet_, so backups leave them out like the packets.
ALTER TABLE packet_flows ADD COLUMN looked boolean NOT NULL DEFAULT false;
CREATE INDEX packet_flows_new ON packet_flows (run, n) WHERE NOT looked;
CREATE TABLE packet_tls (                    -- what the first packets of a connection say about it
  run          integer NOT NULL,
  n            bigint NOT NULL,
  state        text NOT NULL CHECK (state IN ('open','missing','nostart','misfit','gap','quic','other')),
  why          text NOT NULL DEFAULT '',
  random       bytea,                        -- the client random, by which a key log names a connection
  name         text,                         -- the server name it asks for
  tried        bigint NOT NULL DEFAULT 0,    -- how many packets it had when its keys were last tried
  PRIMARY KEY (run, n),
  FOREIGN KEY (run, n) REFERENCES packet_flows (run, n) ON DELETE CASCADE
);
CREATE INDEX ON packet_tls (random) WHERE random IS NOT NULL;
CREATE TABLE packet_keys (
  random       bytea NOT NULL,
  label        text NOT NULL,
  secret       bytea NOT NULL,               -- encrypted with the packets' key
  at           timestamptz NOT NULL DEFAULT now(),
  matched      boolean NOT NULL DEFAULT false,
  PRIMARY KEY (random, label)
);
