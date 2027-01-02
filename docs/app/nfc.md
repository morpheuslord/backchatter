# NFC and RFID

!!! warning "Not tried with real tags yet"

    Check a tag that matters with a second phone.

Open **Tools**, then **NFC tags and cards**.

## Read a tag

1. Tap **Read**.
2. Hold the tag to the back of the phone for a second.

You see its chip, ID, contents and raw bytes, with the meaning of each byte. Save it to the library, or copy it to another tag.

Of bank cards Backchatter keeps only the kind and brand, of passports only the kind. It doesn't read their numbers or names.

## Record many

**Record** keeps every tag or card you hold to the phone until you stop, with its time. Stay on the page, because Android stops handing over tags when you leave it. You can save a recording as a file. The file holds what the tags say, Wi-Fi passwords included.

## Make a tag

Pick what it should do, fill in the fields, then tap **Save and write**. Writing needs the Lab, which opens with your fingerprint.

| Tag | When someone holds a phone to it |
|---|---|
| Web link | Opens a page |
| Text | Shows a note |
| Wi-Fi login | Joins your network |
| Contact | Offers your details |
| Phone number | Starts a call |
| E-mail | Starts an e-mail |
| Open an app | Starts one app |

The phone can also show a tag from your library to another phone, as long as that page is open.

Writing copies the contents, not the ID. A door or travel card that checks its ID or a secret key can't be copied this way.

## RFID cards

Open **Tools**, then **RFID and radio**. It has three tabs:

- **Scan** reads a key fob, door card or travel card at 13.56 MHz as you hold it to the phone.
- **Record** keeps every card you hold there, one row each.
- **Library** has your recordings and saved tags. The NFC tool uses the same library.

From **Library**, you can write a saved tag to a blank one, or show it from this phone. Both work at 13.56 MHz only. Nothing is written or sent at other frequencies, because that needs hardware Backchatter doesn't support.

To read a MIFARE or NTAG card block by block, use the [add-on board](../board/index.md) with an [RC522 reader](../board/wiring.md#rc522-reader).

Cards at other frequencies need a reader on the USB-C port. Cheap readers that type the card number like a keyboard work: tap **See the whole spectrum**, then the keyboard symbol, and hold a card to the reader. While that page is open, it records everything a plugged-in keyboard types, so don't type a password there.

Smart card readers and software radios, such as an RTL-SDR, are recognised but can't be used yet.
