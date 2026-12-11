# Coding / DTC internals

Detailed rules for the coding write engine, the unverified-write gate, global search and the DTC
scan. CLAUDE.md keeps only the invariants and points here; read this when the task touches
`Session.swift` coding, `CodingAPI.swift`, `Coding.php`, or the DTC scan.

## Long writes: adapter firmware first, by hand only as fallback

`Session.sendCodingWrite` hands a 2E payload over 7 bytes to the adapter whole, with `ATCAF1`+`ATCFC1`
(set in `codingSession`), so the adapter's firmware streams the ISO-TP consecutive frames at the right
timing — the reliable path, matching CarCoding (`pcisizCokCerceveYuku` = payload without PCI). Only if the
adapter errors (`ERR75`/`?`/`BUFFER FULL`/no reply → `ecuAnswered` false) does `sendManualMultiFrame` frame
it itself (`ATCAF0`+`ATFCSM0`, consecutive frames back to back with `ATR0` so they stay inside the module's
inter-frame window, honouring the flow control's CTS/BS/overflow). An adapter-side error on both paths →
`CodingAccessError.slowAdapter`; an ECU reply (6E / 7F 2E xx) is never blamed on the adapter.

A clear native long-write firmware failure is cached for the current adapter connection. Some ELM clones send the
First Frame before returning `ERR75`; immediately starting a manual transfer can therefore receive `7F 2E 24` from
the ECU's abandoned request. The sequence-error retry now goes `10 01` → `10 03` to clear that state, unlocks again,
and skips the known-broken native path so the retry's first `2E` is the manual ISO-TP transfer.

The write sheet also has three explicit on-car diagnostic buttons in addition to the unchanged automatic button:
native ELM with read-before-login, manual ISO-TP with read-before-login, and manual ISO-TP from a clean session with
no DID read between session entry and security/write. They call `codingWriteTest`, never alter the automatic route,
and stamp the selected mode into the coding log so field results can be compared without guessing.

Before any coding session, the app now cancels **and awaits** the live PID poller. Task cancellation alone does not
release an `Adapter.command` that is already waiting for the ELM prompt; racing the first `ATSH` against that pending
command caused the intermittent "adapter is busy" failure. The write actions also reject a second Task created by a
fast double tap while the ready form is transitioning to its progress state.

Each coding sheet clears the shared transcript and starts a dedicated debug session at index zero. The adapter keeps
2,000 lines so a long identity/security/ISO-TP attempt cannot rotate underneath the viewer. A full-screen live log
provides horizontal and vertical scrolling, colour-coded TX/RX/errors, tail following, text selection, copy-all and
share; the compact form row and navigation-bar button keep it reachable in ready, working, success and error states.

For MQB modules that return `7F 2E 24` after a correctly reassembled manual long-coding request, two explicit VAG
fingerprint tests are available. One follows the protected engineering order `27` → `F198` tester ID → `F199` UTC
BCD date → target `2E`; the other follows captured OBDeleven traffic `F199` → `F198` → target `2E` without a login.
The tester ID is the stable six-byte ASCII value `OBDEEP`. Native ELM is hidden from the test UI after the field
adapter proved it always returns `ERR75`; the unchanged automatic route still retains its capability detection.

`codingWrite` re-reads the block in-session before the 2E and, on `7F 2E 24` (requestSequenceError, often
transient on multi-frame), retries once from a fresh extended session — the pattern CarCoding uses
(`writeDidRetry`). All UDS NRCs have Turkish text in `UDS.reason`.

## ECU write profiles

Writing is no longer hard-wired to one VAG module. The encrypted and signed `prepareWrite` response may include a
`profile` that describes the ECU-specific session, security level, preparation/finalisation steps and transport.
When it is absent, old server responses keep using the existing VAG-compatible path without any migration.

```json
{
  "profile": {
    "name": "mqb-long-coding",
    "session_command": "10 03",
    "read_before_security": true,
    "security": { "algorithm": "vag_additive", "level": "03" },
    "pre_write": [
      { "command": "31 01 FF 00", "expect": "71 01 FF 00", "optional": true }
    ],
    "post_write": [
      { "command": "11 01", "expect": "51 01", "optional": true, "delay_after_ms": 1000 }
    ],
    "transport": "automatic",
    "expected_data_length": 20,
    "retries": 1
  }
}
```

Supported transports are `automatic`, `manual_isotp`, `native_elm` and `stpx`. Security is currently `none` or
`vag_additive`; an unknown algorithm is rejected instead of guessing a key. Each step has bounded timeouts and may
declare an exact positive-response prefix. The engine validates DID and payload length, starts retries from a clean
session, handles buffered flow-control `WAIT` → `CTS`, honours block size and STmin, and verifies the DID by reading
it back after writing. Normal 11-bit and 29-bit physical CAN identifiers are supported; extended/mixed addressing
must be added as an explicit future profile because it consumes a payload byte.

**Not yet ported from CarCoding (Hermes v96 decompile), biggest first:** STN `STPX`/`STCSEGT1` hardware
segmentation (the fast, reliable path on STN adapters), native-ATCFC1 vs manual adapter-capability
detection + per-adapter quirk table (`slowFlowControl`, `noATCFC1`, `slowATZ`), periodic TesterPresent
(`02 3E 00`) keepalive on long ops, BMW E-series XOR coding checksum, SA2 seed/key algorithm, and transports
beyond BLE ELM (J2534, MVCI/ISO 22900, ENET/DoIP) and protocols (KWP/ISO 14230, TP2.0, K-line).

## Sessions and the write sheet

`codingSession` serialises on `codingActive` (the screen can run identity, read and write tasks together;
overlapping adapter commands throw busy). The write sheet derives the current label and the default choice
from the feature's own options, never from `valueOn/valueOff` when an options list is present (else the shown
value and the picker disagree and the server rejects the value).

Token refresh is **not** coalesced: two concurrent `/auth/refresh` calls rotate the refresh token at once and
the server revokes the session ("session ended for your security"); this occasional logout is left in on
purpose. A far-future `premium_until` (>50y, the server's "never expires" sentinel) shows as "Sınırsız".

## Unverified writes are gated

`Coding::prepare`/`module` allow a write only for a feature the car's module variant confirms (fit `match` or
`verified`); `unknown`/`other` return `409 unverified_profile` and show read-only, unless the panel's
`allow_unverified_writes` is on (default off). The app sends the part/dataset it read (F187/F19E) to `prepare`.
Map new `prepare` errors in `CodingAPI.request` — don't collapse them into `ClientError.response`.

## Global feature search

`Coding::search` (`POST /api/v1/coding/search`, stage `search`) scans every module of a generation and returns
`{module, feature}` matches by feature label/category, Turkish-folded (`Coding::fold`: case + diacritics). The
app (`CodingScreen`) searches modules and features together from one box, debounced; a feature hit opens
`FeatureWriteSheet` directly. Fit here is DB-based (no per-module identity); the real gate runs at prepare.

## DTC scan shows faults only

`UDS.troubleCodes` reads `19 02 FF` (all DTCs) but keeps only real faults (`status & 0x2F`:
testFailed/pending/confirmed/failedSinceClear); status 0x10 (testNotCompletedSinceLastClear) is a module's
monitored-but-not-failed DTC, not a fault, and is dropped — else a BCM lists hundreds of phantom codes.
`DiagnosticsScreen` shows only faulty modules as cards; clean and non-responding ones collapse to one line.
Both the module-scan panel and the generic `ReportView` (stored/pending/permanent + freeze frame + readiness,
the view demo mode fills) use one compact card language: a colour status dot (red active/permanent, orange
confirmed, yellow pending, gray past) and tinted rounded cards — keep the two in step when restyling either.

## Light channel editor (Leuchte, MQB BCM)

MQB central electronics (09) keep one data block per output channel: Leuchte 0–34 at DIDs 0550–0572. The first 16
bytes are, in order: load type, three light-control bytes (bit-packed, still raw), then four pairs of
[function, function, dim] for A/B, C/D, E/F, G/H. Each dim byte holds the dim value 0–100 in bits 0–6 and the pair's
dimming direction in bit 7 (0 = maximize, 1 = minimize; confirmed by toggling CD on a Golf 7 BCM). Longer blocks keep
their other bytes (the write patches one byte at its index).

- The server (`app/lib/Leuchte.php`) adds a `leuchte` catalogue (channels, fields, load types, light functions) to the
  first page of `/coding/module` only for a VAG central electronics module on an MQB series whose own profile already
  addresses a channel DID, and only while the panel setting `leuchte_editor` is on.
- Each field is the synthetic feature `leuchte:<channel>:<field>`, resolved in `Coding::locateFeature`; it goes
  through the normal prepare → write → result flow (backup, re-read verification, rollback, preconditions, 31347
  login). Types and functions are `enum` (undefined codes are refused), dim values are `numeric` with mask `7F`
  (bit 7 kept as read), dimming directions (`rab`/`rcd`/`ref`/`rgh`) are `enum` 00/80 with mask `80` on the same byte,
  the three control bytes are plain `numeric` bytes. A block write may set a dim and its direction together.
- Turning `leuchte_editor` off stops new writes; a restore of an earlier Leuchte write still resolves.
- App: `LeuchteEditor.swift` (channel list → channel view that reads the block once and shows every field) opens the
  usual `FeatureWriteSheet`, which for Leuchte fields names the current value and starts on it (never on "off").
  Once the block is read the channel view (cards per function pair, searchable option sheets, segmented dimming
  direction, unused pairs collapsed, "Değişti" badges with old → new, a sticky write bar with a change summary; the
  raw control bytes are not shown to users) is edited in place; the changes go out as one `leuchte:<channel>:block` write and the shared `CodingProgressCard` stepper
  shows the progress as a popup over the blurred view.

## Full module backup (VAG)

The server keeps per platform family (MQB, MLBevo, PQ26, PQ26 2020) and logical address the list of DIDs worth saving
(`data/module_backups.json`, server-side only, never in this repository) and sends it with the first page of
`/coding/module` as `backup: {dids, restorable, names}` (`dids`: every block a feature of the car's module variant
reads or writes, then the family list for the address) (`names`: DID → what the block holds, from every feature
of the module plus light channel / coding / identification blocks; snapshots keep the names they were taken with).

- App (`ModuleBackup.swift`): reads every listed DID in one coding session and stores a dated snapshot on the device
  (Application Support/ModuleBackups/<VIN>/<module>/). A snapshot is that moment, not a factory state; the first one of
  a module on a car is marked `first` and needs an explicit confirmation to delete. Snapshots can be shared.
- Compare reads the same DIDs again and lists the blocks that differ. Restore takes a fresh "before restore" snapshot
  first, then puts back each differing block (same length, never F1xx identification records) as the server feature
  `backup:<DID>` through the normal prepare → write → result path (preconditions with the engine off, signed command,
  server-side before/after copy, read-back verification). Safety-critical or locked modules are backup/compare only.
- The pre-OBDeep original of anything written with OBDeep stays in `coding_originals` on the server, independent of
  these snapshots.
