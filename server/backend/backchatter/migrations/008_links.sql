-- Which connection of the phone's own a flow ran over: the id of a wifi.link record, 'mobile', or nothing when the phone didn't say
-- or said something else. Must be the same expression as LINK in links.py.
DROP INDEX IF EXISTS records_link;
CREATE INDEX records_link ON records ((CASE WHEN body->>'link' ~ '^(mobile|[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12})$' THEN body->>'link' ELSE '' END), device, at DESC)
  WHERE kind='flow';
