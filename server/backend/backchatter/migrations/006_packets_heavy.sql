-- A connection made to cost too much work is given up, and says so.
ALTER TABLE packet_tls DROP CONSTRAINT packet_tls_state_check;
ALTER TABLE packet_tls ADD CONSTRAINT packet_tls_state_check CHECK (state IN ('open','missing','nostart','misfit','gap','quic','other','heavy'));
