# Data on the phone

Everything sits in one encrypted database. Its password is random and locked with a key in the phone's secure hardware, so a copied file is useless on another device. Android's backups skip it.

| Data | Kept for |
|---|---|
| App records | Until you delete them |
| Connections | 7 days |
| Captures, with their markers and steps | 7 days |

**Settings** has a button that deletes all connections and captures at once. App records stay.

If you uninstall Backchatter, Android deletes the database and the key. There is no way to get the data back, unless you sent it to [your own server](../server/index.md).
