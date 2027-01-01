-- Numbers that pages add up. New records are checked on arrival, and what an older version let in goes here.
UPDATE records SET body=body-'dbm' WHERE kind IN ('wifi.seen','tower.seen') AND body->>'dbm' !~ '^-?[0-9]{1,3}$';
UPDATE records SET body=body-'channel' WHERE kind IN ('wifi.seen') AND body->>'channel' !~ '^[0-9]{1,3}$';
UPDATE records SET body=body-'ta' WHERE kind IN ('tower.seen') AND body->>'ta' !~ '^[0-9]{1,4}$';
UPDATE records SET body=body-'in' WHERE kind IN ('flow','http') AND body->>'in' !~ '^[0-9]{1,15}$';
UPDATE records SET body=body-'out' WHERE kind IN ('flow','http') AND body->>'out' !~ '^[0-9]{1,15}$';
UPDATE records SET body=body-'ms' WHERE kind IN ('flow','http') AND body->>'ms' !~ '^[0-9]{1,15}$';
UPDATE records SET body=body-'status' WHERE kind IN ('http') AND body->>'status' !~ '^[0-9]{1,3}$';
