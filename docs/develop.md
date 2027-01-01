# Build from source

| Folder | What it is |
|---|---|
| `lib/` | The app's screens, in Dart |
| `android/` | Recording, decryption and storage, in Kotlin |
| `server/backend/` | API, ingest and workers, in Python |
| `server/web/` | Web interface, in Next.js |
| `server/reader/` | Helper for a USB tag reader |
| `firmware/` | Board firmware, simulator and tests, in C |
| `docs/` | This site |

## App

You need Flutter with Dart 3.14.4 or newer, JDK 17 and the Android SDK.

```sh
flutter pub get
flutter run
```

Tests:

```sh
flutter test
cd android && ./gradlew :app:testDebugUnitTest
```

Without `BACKCHATTER_KEYSTORE` in the environment, a build isn't signed with the release key. Android won't install a release over such a build: you have to uninstall first, which deletes its data.

## Server

The backend needs Python 3.12 or newer, [uv](https://docs.astral.sh/uv/), Postgres 18 and Redis 8.

```sh
cd server/backend
uv sync --locked
uv run pytest
```

The tests need a real Postgres, as a user who may create databases, and a real Redis. Name them in `TEST_DATABASE_URL` and `TEST_REDIS_URL`.

Web interface:

```sh
cd server/web
npm ci
npm run check
npm run dev
```

## Firmware

```sh
cd firmware
pip install pyserial
IDF_PATH=~/esp-idf make test
```

This tests on your computer. [Flash the board](board/flash.md) covers the real build.

## Docs

```sh
pip install --require-hashes -r docs/requirements.txt
mkdocs serve
```

`mkdocs build --strict` fails on a broken link. The two message formats are pulled in from `server/PROTOCOL.md` and `firmware/PROTOCOL.md`, so edit them there.
