-- Numbers that pages add up. New records are checked on arrival. What an older version let in is rounded, or goes if it is no such number.
-- Evidence stays exactly as it came, and the pages read it with care.
UPDATE records SET body=CASE WHEN body->>'dbm' ~ '^-?[0-9]{1,3}[.][0-9]{1,30}$' THEN jsonb_set(body,'{dbm}',to_jsonb(round((body->>'dbm')::numeric))) ELSE body-'dbm' END
  WHERE kind IN ('wifi.seen','tower.seen') AND NOT evidence AND body->>'dbm' !~ '^-?[0-9]{1,3}$';
UPDATE records SET body=CASE WHEN body->>'channel' ~ '^[0-9]{1,3}[.][0-9]{1,30}$' THEN jsonb_set(body,'{channel}',to_jsonb(round((body->>'channel')::numeric))) ELSE body-'channel' END
  WHERE kind IN ('wifi.seen') AND NOT evidence AND body->>'channel' !~ '^[0-9]{1,3}$';
UPDATE records SET body=CASE WHEN body->>'ta' ~ '^[0-9]{1,4}[.][0-9]{1,30}$' THEN jsonb_set(body,'{ta}',to_jsonb(round((body->>'ta')::numeric))) ELSE body-'ta' END
  WHERE kind IN ('tower.seen') AND NOT evidence AND body->>'ta' !~ '^[0-9]{1,4}$';
UPDATE records SET body=CASE WHEN body->>'in' ~ '^[0-9]{1,15}[.][0-9]{1,30}$' THEN jsonb_set(body,'{in}',to_jsonb(round((body->>'in')::numeric))) ELSE body-'in' END
  WHERE kind IN ('flow','http') AND NOT evidence AND body->>'in' !~ '^[0-9]{1,15}$';
UPDATE records SET body=CASE WHEN body->>'out' ~ '^[0-9]{1,15}[.][0-9]{1,30}$' THEN jsonb_set(body,'{out}',to_jsonb(round((body->>'out')::numeric))) ELSE body-'out' END
  WHERE kind IN ('flow','http') AND NOT evidence AND body->>'out' !~ '^[0-9]{1,15}$';
UPDATE records SET body=CASE WHEN body->>'ms' ~ '^[0-9]{1,15}[.][0-9]{1,30}$' THEN jsonb_set(body,'{ms}',to_jsonb(round((body->>'ms')::numeric))) ELSE body-'ms' END
  WHERE kind IN ('flow','http') AND NOT evidence AND body->>'ms' !~ '^[0-9]{1,15}$';
UPDATE records SET body=CASE WHEN body->>'status' ~ '^[0-9]{1,3}[.][0-9]{1,30}$' THEN jsonb_set(body,'{status}',to_jsonb(round((body->>'status')::numeric))) ELSE body-'status' END
  WHERE kind IN ('http') AND NOT evidence AND body->>'status' !~ '^[0-9]{1,3}$';
