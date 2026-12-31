# Developing the app

## What you need

- A Mac with Xcode (iOS 17 SDK or newer) and the iOS Simulator. Linux can run only the forge checks below.
- An [HMKit](https://github.com/labmk/hmkit) checkout for the SDK tests. From the HMobile checkout, run
  `git clone https://github.com/labmk/hmkit.git ../hmkit` or set `HMKIT` to an existing checkout.
- An Apple developer team to run on a phone.

## Layout

- `Sources/HMSDK/`, `Tests/`: the Swift package (the contract client). `contract/<x.y>/`: pinned contract.
- `App/HMobile.xcodeproj`: the app, `HMShare` (share extension), `HMWidgets`, `HMobilePinchUITests` (simulator probes).
- `scripts/`: gates and one probe per feature. `docs/fixtures/`: invented declarations used by the probes.

## Build and run in the simulator

```sh
xcodebuild -project App/HMobile.xcodeproj -scheme HMobile \
  -destination 'platform=iOS Simulator,id=<udid>' -derivedDataPath /tmp/hmobile-dd build
xcrun simctl install <udid> /tmp/hmobile-dd/Build/Products/Debug-iphonesimulator/HMobile.app
```

- Choose a simulator by its id: more than one may be booted, and `booted` picks any.
- Keep build output short (`| tail -30`, or grep for `error`).
- Signing: copy `App/Config/Local.xcconfig.example` to `Local.xcconfig` (gitignored). Set your team id and a bundle id
  your team can register. `BundleID.xcconfig` sets the default and `Local.xcconfig` can override it.
  The app, extensions and UI-test target share `HM_BUNDLE_ID`. With a free Apple account leave push out, as the
  example explains.
- Nothing in the project file carries a version. `App/Config/stamp-version` writes `VERSION` into Info.plist.

## Run on a phone

The phone must show as `available` in `xcrun devicectl list devices`, otherwise `-allowProvisioningUpdates` fails.

```sh
xcodebuild -project App/HMobile.xcodeproj -scheme HMobile -configuration Release \
  -destination id=<phone udid> -allowProvisioningUpdates -derivedDataPath /tmp/hmobile-dd-phone build
xcrun devicectl device install app --device <phone udid> /tmp/hmobile-dd-phone/Build/Products/Release-iphoneos/HMobile.app
```

- A free team's profile expires after seven days. A reinstall can cancel uploads that are in flight.
- Crash logs: `devicectl device info files --domain-type systemCrashLogs`, then `devicectl device copy from`.

## TestFlight

Internal testers need no Apple review; a build expires 90 days after upload.

```sh
xcodebuild -project App/HMobile.xcodeproj -scheme HMobile -configuration Release \
  -destination 'generic/platform=iOS' -allowProvisioningUpdates \
  -archivePath /tmp/hmobile.xcarchive archive
```

Open the archive in Organizer and distribute to TestFlight. Archive merged `main`. The build number comes from
`VERSION`, so a second upload needs a new version. `PrivacyInfo.xcprivacy` (in `App/Common` and `App/HMWidgets`)
lists required-reason APIs: a new one is added there.

## Tests and gates

- `scripts/test` is the full gate: it reads `contract/<x.y>/PIN`, checks the vendored files against that hmkit
  commit, extracts that commit's `tools/mock-hmc`, and runs the Swift tests: the token vectors offline, the contract
  rules and the client end to end against the mock on a local port. If the HMKit checkout is missing, the command
  stops with the clone command and the `HMKIT` override. The pinned revision comes from `contract/<x.y>/PIN`.
  `scripts/test -Xswiftc -O` also runs the optimised build, which shows release-only crashes.
- `scripts/ci-check main` is what the forge CI runs on Linux: version moved, pins well formed, bundled schema equals the
  newest pin, `scripts/web-settings-check`, `scripts/language-check`.
- `scripts/sdk-conformance --output <new dir>` writes a machine-readable report for every shared case at the pin.
- `scripts/language-check <DerivedData>` also compares the catalog with every text the compiler found: run it after
  a build that adds or removes texts.
- Merge only on green forge CI and a passing `scripts/test` on a Mac.

## Simulator probes

Each `scripts/<feature>-probe` drives one feature in a throwaway simulator with invented data and a loopback fake
server, and checks requests independently of the screen. Build the shared `HMobilePinch` test scheme once
(`build-for-testing`), then pass its products or derived-data folder as `--runner` and a new folder as `--output`.

- Most take `--large` (dark, maximum text size) or `--appearance dark`. Output folders must not exist.
- A passing report names the source revision and app hash and needs a clean checkout (`--allow-dirty` for work in
  progress; the report still says dirty).
- Each run uses a fresh origin and a disposable app with Photos revoked and Uploads asserted off.
- Gallery pinch: `scripts/pinch-fixture.py` serves invented patterned images. Run `scripts/pinch-probe --fixture five|three|whole`
  then `run HEAD --full`. `--focus fast:2:5` diagnoses one case. Run the full matrix before release. Set both default and maximum
  XCTest time allowances for a long matrix.
- Connection panel: `scripts/status-overlay-probe` checks that an ordinary member sees connection health when counts are unavailable.
- HMeme heart: `scripts/media-trip-probe --app hmeme --carried-heart` checks two favourite taps at the same screen point during an online carried write.
- Calendar: `scripts/calendar-scroll-probe` (options `--swipe-and-hold`, `--pinch`, `--tasks`, `--paging-cache Week|Month`).
- Use `scripts/native-test-cost --output <file> <logs>` to compare XCTest durations across local runs.
- An online fixture that replaces the pinned demo's views must list those actual entities and omit demo sync routes
  it does not implement; otherwise the complete-copy guard rightly locks writes.
- Performance: `scripts/scroll-hitch-probe` compares two runs on one simulator; never compare with a phone. On a phone,
  `ScrollHitchMeter` writes one line per gallery scroll to the upload log, and
  `xcrun xctrace record --template 'Animation Hitches' --attach HMobile` shows each late frame.

- Live Photo fixtures in `App/HMobilePinchUITests/LiveShareFixtures` hold invented pixels only. Regenerate them on a Mac with
  `xcrun --sdk macosx swift scripts/make-live-share-fixture.swift <output-directory>`.

## Against a mock HMC

`hmkit/tools/mock-hmc --audience http://127.0.0.1:8791` (check the port is free). Enter that address in the app.
The demo user is alice with passphrase alice-pass. The mock logs no requests; add logging in a scratch copy or
read its `/_hmc/api/receipts`. SVG thumbnails do not decode in the app: use PNG. Also check list and detail layouts against a real HMC with a test account.

## Against a real HMC

- Before a simulator signs in to a real HMC, uninstall and reinstall the app,
  `xcrun simctl privacy <udid> revoke photos <bundle id>`, and confirm Home shows Uploads off. These steps prevent queued photos from reaching a real library.
- Use a test account. Never put a passphrase in a committed script or comment.
- Debug launch arguments: `-hmcOrigin <url>`, `-hmSignIn <user>:<passphrase>`, `-hmWriteReport`, `-hmLanguage de`,
  `-hmForcedSyncPlugged` (the simulator reports no battery).
- Logs: `NSLog("X ...")` then `xcrun simctl spawn <udid> log show --last 5m --predicate 'eventMessage BEGINSWITH "X"'`.

## Simulator tips

- Screenshot: `xcrun simctl io <udid> screenshot /tmp/s.png`. Pinch in Simulator.app is Option plus drag.
- Taps right after launch are lost: wait about 3 s. Text typed right after a sheet opens is lost.
  A SwiftUI Toggle ignores tool taps: a short swipe works. A segmented picker needs a tap held 0.15 s.
- Never run an lldb expression in a backgrounded app: it hangs and wedges the simulator. Use a breakpoint whose
  commands end in `process detach` and `quit`.

## SwiftUI implementation constraints

- `EntityView.task` re-runs on return from a detail: reloads are guarded by query.
- Pushed screens do not inherit the theme from Home's stack: `ItemPager` applies it.
- Sheet prefill goes inside the sheet's item; a separate `@State` set beside it opens empty.
- SwiftUI buttons on the tree canvas block pinch: taps use UIKit recognizers.
- A horizontal ScrollView in `.safeAreaInset` reserved height and drew nothing: use an HStack.
- `.navigationTitle("")` on an inner view blanks the host's title.
- Do not key the gallery's metadata reader by the next cursor: SwiftUI may start its replacement before the old call
  clears its loading flag, and the reader stalls.
- Leading phase spacers in the gallery can leave empty first-row cells while grid bounds still look full: count the
  leading row independently.
- A `performChanges` block written in a MainActor view inherits that isolation and traps on PhotoKit's queue.

## Adding a text

SwiftUI literals need nothing. Put German and Russian into `App/Common/Localizable.xcstrings`. Take HMC's own word where
the web has one. Not translated: logs, telemetry, the diagnostic report. iOS's own prompts follow the phone; usage
texts are in `App/HMobile/InfoPlist.xcstrings`.

## Making a change

1. Branch from `main`. Keep one task per branch.
2. Move `VERSION` (x.yy.z): a fix or improvement moves z, a feature moves yy, a technology change moves x.
   Add a line to `CHANGELOG.md`.
3. Update the docs in the same change. Use invented data only.
4. Run `scripts/test` on a Mac and open a pull request. CI must be green.

## Verify offline behaviour

Use the [offline guide](user.md#work-offline) to check what users can access.
Review [storage and sync](architecture.md) before changing how the client handles pending edits.
Test with fictional records. Disconnect after sync, restart, open a saved item and edit it.
Reconnect and check that the server applies the edit once. Repeat with a concurrent edit and
check that the user can resolve the conflict.

Use `scripts/carried-probe --runner <path> --output <new-directory>` with the native runner.
Use `--files` for a tree attachment or `--trip-files` for a trip document. Both use a fictional file
in the simulator's local Files provider and check that its contents remain available after reconnecting
and restarting offline. The simulator cannot establish whether iOS grants background processing time on a phone.
