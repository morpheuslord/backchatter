-- Which connection of the phone's own a flow ran over: the id of a wifi.link record, 'mobile', or nothing when the phone didn't say.
CREATE INDEX records_link ON records ((coalesce(body->>'link','')), device, at DESC) WHERE kind='flow';
