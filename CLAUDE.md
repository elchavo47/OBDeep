# OBDeep

OBD-II diagnostics: iOS/iPadOS 16+ (SwiftUI), Android 8+ (plain Java, no Kotlin, no deps),
optional Python HTTPS backend for account + (disabled) ECU coding. Bundle/app id `com.aydworks.obdeep`.
Human docs are Turkish; keep README/docs in Turkish, code and this file in English.

## Map

```
iOS/App/            SwiftUI app. Biggest: Screens.swift, Session.swift, Adapter.swift (BLE/Wi-Fi/MFi)
  OBD.swift         ELM/OBD decoder  ┐ only these two form the SwiftPM core `OBDeepCore`
  Garage.swift      vehicle profiles ┘ (Foundation only, built + tested on Linux)
  *.lproj/          en + tr strings, keys must match
  VehicleCatalog.json  bundled offline make/model list (extend: scripts/extend_vehicle_catalog.py)
Tests/              XCTest, shared by SwiftPM (`OBDeepCore`) and Xcode (`OBDeep`) targets
  Fixtures/elm/     recorded ELM327 sessions, replayed by TranscriptTests.swift AND android/tests/ObdTest.java
android/app/src/main/java/com/aydworks/obdeep/
  Obd.java          Java port of the decoder (twin of OBD.swift)
  MainActivity.java all UI in code (~700 lines, no XML layouts) — grep, don't read whole
  Transport.java    BLE / Bluetooth Classic / Wi-Fi TCP
android/tests/      plain-javac decoder tests (no JUnit, no Gradle)
server/             PHP 8.1+ / MySQL coding server for shared hosting (replaces backend/). README.md is the install guide
  src/              App (router), Auth, Coding, Crypto (envelope + storage), Guard (limits, events), Db
  bin/              import.php (profiles → MySQL or SQL chunks), account.php, keys.php — CLI only
  data/             vehicle_map.json (series → human vehicle names), unmapped_series.tsv
backend/            legacy Python WSGI server, kept until the iOS app talks to server/
project.yml         XcodeGen source of truth for the Xcode project
docs/               API.md, SECURITY.md, TESTS.md (read only when the task touches them)
```

## Commands

| What | Command | Runs where |
|---|---|---|
| Server tests | `php server/tests/run.php` | PHP 8.1+ with sodium, pdo_sqlite |
| Legacy backend tests | `cd backend && python3 -m unittest -v` | anywhere (needs `cryptography`) |
| Swift core tests | `swift test` | Linux or macOS |
| Android decoder tests | `javac --release 17 -d /tmp/jt android/tests/ObdTest.java android/app/src/main/java/com/aydworks/obdeep/Obd.java && java -cp /tmp/jt com.aydworks.obdeep.ObdTest` | any JDK 17 |
| Android build + lint | `gradle -p android lintDebug assembleDebug` | needs Android SDK 35 |
| iOS project | `xcodegen generate` then Xcode / `xcodebuild -scheme OBDeep` | macOS only |

String key parity (en vs tr), empty output = OK:
`diff <(grep -o '^"[^"]*"' iOS/App/en.lproj/Localizable.strings | sort) <(grep -o '^"[^"]*"' iOS/App/tr.lproj/Localizable.strings | sort)`

No linter is configured for Swift or Python. CI: `.github/workflows/validate.yml` runs all of the above.
Without a Mac, iOS app code is verified only by CI; say so instead of claiming it builds.

## Rules the code doesn't tell you

- **Decoder twins.** `iOS/App/OBD.swift` and `android/.../Obd.java` must decode identically. A fix in one
  goes into the other, with a test on both sides (`Tests/ELMTests.swift`, `android/tests/ObdTest.java`).
- **Core stays Foundation-only.** `OBD.swift` and `Garage.swift` compile on Linux: no UIKit, SwiftUI,
  CoreBluetooth. A new file in `iOS/App/` goes into `Package.swift` `exclude` unless it belongs to the core.
- Keep the `#if SWIFT_PACKAGE` import switch at the top of every file in `Tests/`.
- **Generated, never edit:** `*.xcodeproj`, `iOS/Info.plist`. Change `project.yml` instead.
- **Every user-facing string** goes into both `en.lproj` and `tr.lproj` `Localizable.strings`.
- **ECU coding is disabled on purpose.** The mobile clients never write to an ECU; coding endpoints stay off
  until real rules and three independent keys exist (docs/SECURITY.md). Don't "fix" this by enabling it.
- Vehicle profiles come only from the catalog (no free-text form). Coding is online-only.
- Demo mode (`Session.startDemo`) never sets `connected`; anything that talks to the ECU must stay gated on `connected`.
- DTC clear needs the extra confirmation and the speed/RPM check. Don't weaken or bypass them.
- **The repository is public.** Never commit coding profiles, SQL dumps, `server/config/config.php` or keys.
  Server tests use synthetic profiles only.
- Server wire format must match `iOS/App/CodingEnvelope.swift` (see the comment on top of `server/src/Crypto.php`).
- Server never sends `source*`, `command_write` or `cafd_id`, and always reports `writable: false`.
- Server never logs bodies or the `Authorization` header. Every query is a prepared statement.
- An error thrown inside `Db::transaction` rolls back everything in it, including revocations and
  security events: commit those before throwing.
- Schema changes go into `server/schema/mysql.sql`; tests derive SQLite DDL from it (`tests/schema.php`).
- `brand.png`, `Brand.png`, `AppIcon.png` are the same 396 KB image in three places; change all three.

## How to work here (token hygiene)

1. **Search, then read a range.** Use Grep/Glob to find the symbol, then Read with `offset`/`limit`.
   Never read a whole file over ~200 lines (MainActivity.java, Screens.swift, Session.swift, app.py, coding.py).
2. **Never open** build output, `.gradle/`, `.build/`, `.venv/`, `__pycache__/`, `*.sqlite3`, `.env`,
   images (`*.png`, `*.webp`), or `.git/`. Read access to most of these is denied in `.claude/settings.json`.
3. **Broad exploration goes to a subagent** (`scout`, Haiku): codebase sweeps, "where is X used",
   reading CI logs, comparing the two decoders. It returns ≤10 lines; keep only the conclusion.
4. **Filter big output with code.** Pipe test logs, JSON, SQL results through `grep`/`tail`/`python -c`
   and bring back only the failing lines or matching rows.
5. **One task per session.** `/clear` before unrelated work. On a long task, `/compact <focus>` at about
   the halfway point, e.g. `/compact keep: decoder bug, failing test name, files touched`.
6. **Model by job:** Haiku for renames, lookups, formatting, simple subagents. Sonnet for everyday coding.
   Opus only for architecture, hard debugging (BLE/protocol timing, crypto flow), and planning.
