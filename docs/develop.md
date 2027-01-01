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

You need the Flutter version named in `.flutter-version`, JDK 17 or newer and the Android SDK.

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

## Security scans

On Linux with an x86-64 processor, with curl and uv installed:

```sh
security/install.sh ~/scanners
PATH=~/scanners:$PATH security/scan.sh
```

Name a part to run only that one, such as `security/scan.sh secrets`. The parts are `rules`, `code`, `secrets`, `deps`, `workflows` and `guardrails`.

## On GitHub

| Workflow | Runs when | Does |
|---|---|---|
| App | The app changes | Dart analysis and tests, Kotlin tests, permission check, library vulnerabilities |
| Device | The app changes | Runs the app in Android 12 and 15 emulators and checks it from the outside |
| Server | The server changes | Backend tests on real Postgres and Redis, USB reader tests, web build |
| Firmware | The firmware changes | Tests in the simulator, then a build for both chips |
| Security | Every push, and Mondays | See [Security](security.md#what-github-checks) |
| Docs | The docs change | Builds this site. A release also publishes it |
| Release server | A release is published | Builds the containers for Intel and ARM, starts them once, then publishes them on ghcr.io |
| Release app | A release is published | Builds the signed APK and adds it to the release |

Started by hand, **Device** has two options: `pictures` photographs every page, and `soak` uses the app for 20 minutes to look for a freeze.

Name release tags like `v1.0.0`. The release build needs two repository secrets: `ANDROID_KEYSTORE_BASE64`, the signing key file as Base64, and `ANDROID_KEYSTORE_PASSWORD`.

GitHub keeps new container packages private. After the first release, set each `backchatter-` package to public once, in its package settings. Otherwise `docker compose` can't download them without signing in.

## Docs

```sh
pip install --require-hashes -r docs/requirements.txt
mkdocs serve
```

`mkdocs build --strict` fails on a broken link. The two message formats are pulled in from `server/PROTOCOL.md` and `firmware/PROTOCOL.md`, so edit them there.
