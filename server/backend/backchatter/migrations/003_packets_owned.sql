-- The chunks of connections that are evidence. They outlive every limit.
CREATE VIEW packet_owned AS SELECT c.* FROM packet_chunks c WHERE EXISTS (
  SELECT 1 FROM packet_flows f JOIN packet_runs u ON u.id=f.run JOIN records r ON r.id=f.record AND r.device=u.device
  WHERE f.run=c.run AND f.n=c.flow AND r.evidence);
