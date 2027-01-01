-- The network address a browser on the plain LAN address is tied to. Null for every other browser.
ALTER TABLE browsers ADD COLUMN lan text;
