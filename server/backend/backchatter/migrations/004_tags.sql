-- What the phone hears over Bluetooth. Most of it belongs to people nearby, so it lives apart from the records: nothing that
-- searches, exports, analyses or marks records can reach it, and the nightly backup leaves this table's rows out.
CREATE TABLE ble_rows (
  id           uuid PRIMARY KEY,
  device       text NOT NULL REFERENCES devices(id),
  at           timestamptz NOT NULL,
  address      text NOT NULL,
  dbm          integer,
  lat          double precision,
  lon          double precision,
  rounded_m    integer,
  body         jsonb NOT NULL
);
CREATE INDEX ON ble_rows (at);
CREATE INDEX ON ble_rows (address, at DESC);

-- Everything reads through this view. It never shows anything older than a day, also when the worker that deletes is down.
CREATE VIEW ble AS SELECT * FROM ble_rows WHERE at > now() - interval '1 day';
