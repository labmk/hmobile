# Architecture

## Context

The app is a client of an HMC server. HMC is the single endpoint for every app it manages: sign-in, upload,
native access, search and push go through it. An app with no HMC is reached directly with the same SDK.

- One Swift SDK (`HMSDK`) speaks the app contract. Managed and direct mode differ only in base URL and token. An app that advertises `managed_by` is
  reached only through that HMC; one without it directly.
- The SDK is built from the text contract in `contract/<x.y>/spec.md`, not from any server's code. The contract is pinned by version and hmkit commit
  (`contract/<x.y>/PIN`); the files are byte-identical to that commit. Re-pin deliberately; never follow main.
- Views form inputs expose household-language labels, help and enum names through SDK accessors.
  The original strings and enum values remain available to the renderer and action request.
- Business rules stay on the server. The phone holds no passwords, only device credentials in the Keychain.
- Content is shown in three tiers: generic native views driven by the contract (list, detail, gallery, timeline, map, search); bespoke native modules
  (tree canvas, photo gallery, trip itinerary, calendar, finance, card scan, archive, news follow); and the mounted app's own web page in a web view,
  so a new app works on day one.
- Settings and administration are HMC's web pages. The app holds no native copy of People, Apps, Settings, System, the App Store or an app's settings;
  a copy drifts from the page it copies. Account, uploads, Attention and an app's own forms stay native. `scripts/web-settings-check` fails when a
  source calls the routes a native copy would need. Change HMC's page instead of adding an exception.
- A reader refuses a manifest key it does not know at its own minor or lower, and ignores it at a higher minor of the same major. An unknown view
  field type is dropped, an unknown role makes the entity undrawable.
- The person sees "HMC". Names a person never reads stay hmobile: repo, targets, scheme, module, bundle and Keychain ids (changing them signs the
  phone out and orphans the App Group), and the `HMobile/<version>` User-Agent HMC keys on. This app's own settings are called "App settings".

## Building blocks

| Block | Where |
|---|---|
| SDK: contract, token verifier, HMC client, app client, views, person API, upload index, sync | `Sources/HMSDK/` |
| Session: one HMC session, refresh token in the Keychain per HMC host | `App/HMobile/Session.swift` |
| Sign-in, Home launcher, account, settings, Attention, receipts, take back | `App/HMobile/*View.swift` |
| Mounted web view | `App/HMobile/WebAppView.swift` |
| Share extension | `App/HMShare/` |
| Widgets | `App/HMWidgets/` |
| Theme tokens, diagnostics (trace, MetricKit, report) | `App/Common/ThemeTokens.swift`, `App/HMobile/Telemetry.swift` |
| Build config, ATS exception, version stamping | `App/Config/` |
| Simulator test runner | `App/HMobilePinchUITests/` |

Apps are put under shared bars by `AppHome` and `AppViewsModel.sectioned`. `FloatingBars` draws HMFoto, HMeme,
HMbi and HMTrip; the section grid is the same in every section and a section only leaves things out.

## Session and web view

- The web view gets `hm_access` only, never `hm_refresh`. Refresh tokens rotate and a reused one revokes the family, so a second holder would sign the
  phone out. The session re-sets the cookie a minute before expiry.
- The app, share extension and widgets serialize refresh through `refresh.lock`. Each waits for an iOS expiring activity before taking the lock.
  Expiry cancels the request and releases the lock. A reply received after expiry cannot change the stored token. If HMC already rotated the token,
  a later request can use HMC's recovery for a lost rotation reply.
- The web view says `HMobile/<version>` in its User-Agent so HMC and `<hm-bar>` leave their own bar out. Native first: a page gets a web view only
  until HMC has an API for it.
- Links off HMC's origin open in Safari. Only frames from HMC's origin may open dialogs or a new window. Downloads use WebKit, redirects off the
  origin are refused, filenames are reduced to one path component and temporary files are removed after sharing, cancel, failure or teardown.
- Left-edge swipe: a native first screen pops to Home, pushed screens pop one level, a web view uses its own history first (`canGoBack` at release;
  commit at 30 percent width or 600 pt/s), then Home. One edge handler per pooled web view; none stacks. Scroll pans wait for the native edge
  recognizer.
- `WebBars` reads the shared bars a page drew and hides them on the element (the apps' content policy refuses an outside style sheet), so native bars
  press what the page's held. The page gets no bridge into the app.
- Plain http is allowed to local addresses only (`NSAllowsLocalNetworking`).
- Sign-in normalises the address: missing host, unsupported scheme, embedded credentials, whitespace, query and fragment are rejected; errors never
  echo input. The reveal control remasks on release, cancel, focus loss, deactivation and teardown, and does not copy or persist the secret. Passkey
  sign-in uses the system browser with S256 PKCE, a fresh state per attempt bound to the origin, a fixed callback validated before the single-use code
  is exchanged, and no cookies in token requests.

## Data

### Carried copy and outbox

- `CarriedStore` keeps one namespace per verified origin, account and app (random disk names). A user label alone cannot unlock cached content; legacy
  files without a marker are discarded. Sign-out, a rejected resume, expiry and account replacement detach the in-memory lease before cleanup; late
  responses cannot publish into a new one.
- It stages sync pages durably, downloads required resources into hash-verified content objects and publishes the manifest atomically, complete or
  previous. The first complete walk is followed by a delta walk. Optional originals may be absent; a damaged required object reports an integrity
  failure. A stored access refusal stays locked across restarts until an authorised snapshot; network errors keep the copy.
- `CarriedOutbox` persists ordered operations: UUID, draft, resolved wire content, retry deadlines, accepted identities, revision chains. It rewrites
  only declared item inputs and local targets after `Location`. A lost answer stays uncertain and cannot be discarded as unsent. A conflict keeps
  draft and current item; replacing it is a new operation. The whole queue is serialised: a blocked operation pauses later work.
- Picked files are copied into the account-scoped outbox before Save, each with a stable UUID and hash, then the action's own replay UUID. Booking
  import prefers the declared `documents` file action.
- Pending projections are drafts, not confirmed values. Local search covers declared fields and declared text. Deleted items are recreated as new
  identities. No private route or server-derived value is inferred.
- Removing an offline copy writes `removed.json` first so a cut-short removal finishes at next open. The running sync is cancelled before the erase;
  the outbox and its attachments stay. The app opens through live authenticated reads while its copy is off.
- Home keeps launcher and carried walks separate; a failed walk is attributed to its app and offers Retry sync. A Home pull bypasses the sync
  throttle; if a walk is active one follow-up is kept.
- Background: a foreground availability loop plus an OS processing request; iOS decides whether it runs.
- Launcher counts and live HMFin figures are never carried.

### Caches (`KeptState`)

| What | Where | Life |
|---|---|---|
| Image bytes up to 8 MB | Caches/hm-images, by app base and rel | 400 MB, oldest first, trimmed at launch |
| A list as last drawn | memory; first 2500 items in Caches/hm-lists | until replaced |
| Map areas, Places pins | memory | session |

- Cache files are named `<app>-<entry>`, both hashed. Image rels are stable, so a kept image is never re-read.
- A list opens on its kept copy and reads page one behind; pull to refresh replaces.
- A map entity may declare `map.path`: every placed item in one answer with an `ETag`; `304` keeps the kept index. Without it, and with no carried
  copy, Places pages the list.
- A carried copy reads its own files; `CarriedReader.whole` gives all placed items in one read, and a list reloads only when its own app's copy
  changed (`CarriedRevisions`).

### Uploads

- The queue sits in the App Group at `Uploads/<name>/<user>`. `<name>` is the bare host for https on the default port, otherwise
  `<scheme>-<host>-<port>`. An `owner` file holds the canonical origin; a directory stamped for another origin is never used. A legacy queue is
  adopted only by the last signed-in origin; otherwise moved aside to `<host>.legacy-<n>`, never deleted. App and share extension open it through
  `Shared.queueDirectory`.
- Sources go through the upload index and content claims first; the original's sha256 is the identity.
- Retry: no answer or a gateway-unavailable response stays queued with its identity, with a capped backoff deadline in the ledger. Transient failures
  are counted apart from the refusal budget. A missing staged source is a visible failure. Authentication and permanent refusals keep their handling.
  The engine owns one wake-up with a generation so an older timer cannot replace a newer one.
- Parts: when `GET apps` says `upload.parts` and the file is over `parts_above`, upload in parts (home or away; the client never decides on
  `via_edge`). Without `parts_above` it splits past `max_bytes`; over `hmc_max_bytes` it waits; with `parts` false a file over `max_bytes` waits. The
  part size is the one `POST ingest/uploads` answers. Steps run as background upload tasks: start, a `PUT` per part (64 MiB default), `complete` with
  a small JSON body file. `GET ingest/uploads/<id>` refreshes what HMC has. 409 names missing parts; 404 starts again (HMC answers `duplicate` for
  held bytes); 400 fails the entry. The share extension queues a big file instead.
- Hinted uploads (favorites) first stage without targets, then submit a second task to HMC's declared `automatic` destinations, adding the hint only
  to targets advertising it. An older server keeps `auto`.
- `taken` (contract 1.55) carries the asset's creation date (`yyyy-MM-dd'T'HH:mm:ssxxxxx`); `place` (1.56) the location. The share extension sends
  neither. Repair passes keep progress per toggle choice.
- User pause is durable and separate from authentication pause; the queue and the extension serialise their last task-creation check with pause
  changes.
- Forced sync runs only with unmetered network, charging and an active scene; it keeps the queue deeper and the screen awake because iOS starts
  handed-over uploads at its own moment.
- Free up space confirms by content: originals exported without network access, hashed, and equal to a live upload-index row's sha256 (and size where
  HMC has it). `PHAsset` deletion runs in a `nonisolated` function: a closure written in a MainActor view trapped on PhotoKit's queue.

## Interfaces

- HMC client API: login, rotating refresh, logout, me, apps, keys; one renewal per 401. Login, refresh and arbitrary writes are never replayed. Reads
  in the foreground use capped backoff; the body deadline includes waits; a prolonged outage ends at the deadline.
- Safe reads of Home share one owner for pull, becoming active and path changes while active. A caller's cancellation cannot cancel the owned request or turn success
  into an offline warning.
- Badges: one authenticated snapshot validated for shape, arithmetic and freshness. A current zero has no badge; a failed or stale row has a question
  mark. Transport failure may keep the previous snapshot marked stale; a definitive refusal or malformed snapshot discards it. Logout, another account
  or origin clears it; generation checks reject late replies. Write signals from the web view invalidate it without bodies or credentials.
  Unacknowledged update offers add an up arrow only, never to the total.
- Home preferences (order, default app) write one named field at a time; unidentified tile keys keep their exact slots. Writes wait for confirmation
  and are not replayed.
- Attention: header fields and the running tag are optional; Details never follows a repair link. Only declared same-origin HTTP(S) destinations
  without userinfo may receive the session. HMC's own update opens System›Version or runs inline; polling reads the running version only and never
  repeats the submission. Unknown actions open their declared destination and start no operation. Details, Cancel and reads never write.
- Declared choices use enum pickers with exact wire strings; empty routing reads "First app that accepts the type"; open strings stay editable only
  when the server declares string.
- Prepared action forms (Describe): the proposal request is cancellable; the existing text stays in the input; only Save invokes the action; results
  after cancellation are ignored; initial value types and secret exclusion are validated before display.
- Directed sharing: the chooser reads the person's app list and each app's validated contract, offers only apps accepting every resource's type and
  size, never guesses a fallback from list order. The remembered destination is a visible default only: Send always carries what is checked. Explicit
  targets persist through pause and retry and never become automatic routing; an account change stops preparation. Live Photos are exported with
  matching content identifiers before the chooser; both parts must fit one destination.
- Push (contract 2.35): installation id is a UUID in App Group defaults; the token goes to HMC at every start, new token, passphrase change and
  reconnect while HMC lacks it, and is never logged. Production or development comes from the build's profile (`PushEnvironment`). Sign-out removes
  the installation, then unregisters with iOS. A tap carries the item key only. `App/Config/App.entitlements` holds `aps-environment` (development;
  TestFlight signs production); extensions keep `Shared.entitlements`. A free Apple account cannot sign for push.
- Photos mirror: ownership by an album's local identifier, never its title; durable creation intents record PhotoKit's placeholder identifier before
  submission; only ios-local and ios-cloud sources resolving to an asset in this library are reused; downloads are checked against hash, length and
  MIME before import; all transfers finish before album replacement. Member URIs must be the first item kind HMFoto declares; a literal `photo` once
  refused every live album. Consent and state belong to the verified account and full origin.
- `HMSDK.EuropeanFormat` owns day-first dates, 24-hour time and Monday-first calendars; ISO wire values are unchanged.
- Text: SwiftUI literals translate by themselves; a `String` goes through `translated(...)`. German and Russian live in
  `App/Common/Localizable.xcstrings`; numbers in text are plural forms. `scripts/language-check` fails on a gap, missing plural or changed
  placeholder. HMFin and HMCards keep their words beside their pages.
- `WebLanguage` makes web pages follow the household's language. WebKit asks in the phone's, so the language is added to a page's request, to
  the requests its script makes and to what the script reads. A followed link is stopped and sent again with it. The answer to a form sent
  without a redirect stays in the phone's language: WebKit does not hand over a form's body.

## Quality rules

- Native first, but never invent what a server did not declare: no private routes, scraped HTML, fake AI or client-generated booking facts. Missing
  capabilities remove controls.
- Reads and cancels write nothing; an uncertain write is reconciled by its identity before any discard. Uploads never start from sign-in, a cancelled
  picker or a received share.
- Visible work has a bar: measured bytes or counts when known, an unmeasured moving segment otherwise, never a percent from elapsed time. Uploaded
  bytes mean "waiting for the server", only a receipt means done. Respect Reduce Motion, text size and light and dark.
- Touch targets 44 pt, safe areas, Dynamic Type. Pictures fill the window; spacers inside the scroll content, not content margins, keep rows clear of
  bars (margins shift pinch anchors).
- The gallery requests metadata ahead of images in a bounded window driven by visible tiles; image requests are bounded, coalesced, prioritised for
  what is visible and cancelled on exit. Generations reject obsolete responses and repeated cursors stop automatic reads.
- Hot paths avoid per-redraw work (gallery sections are built once per list). Hitch ratio under 5 ms/s is smooth, over 10 is felt; only a phone's
  number counts.
- Calendar: one UIScrollView holds the hours; a drag goes over days or hours, never both; all-day rows change height only at rest; the web draws the
  same strip, so a rule change belongs in both.
- HMFin amounts retain the currency and sign of the source. Native monetary text uses the web's European separators regardless of device region.
  `accounts` is always sent (empty means none, leaving it out means all). The Invest chart renders the server's recorded-value steps.
- Credentials: Keychain only; never in logs, reports or traces, which record fixed paths and outcome categories.
- No real person's data in a repo, fixture or screenshot; probes never touch a real account's library.

## Deployment

The artefact is an iOS app built in Xcode (iOS 17), with a share extension and widgets, distributed by direct
install or TestFlight. `stamp-version` writes `VERSION` into Info.plist; the build number is the digits without dots.
The forge CI checks what needs neither Xcode nor the pinned hmkit: version moved, contract pins well formed,
the bundled schema equals the newest pin, no native settings copy, translations complete. The full gate
(`scripts/test`) and every simulator probe run on a Mac.
