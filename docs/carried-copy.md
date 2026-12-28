# Carried HMTrip and HMTree data

Outcome: automatically carry every authorized declared kind and required resource,
keep the last complete usable copy, and retain offline writes until reconciled.
Full business data, search, references, local maps/exports and ordinary editing
must survive a cold start without a network. Photos may remain optional only
when declared; originals and complete booking resources are required.

Plan:
1. Pin the sync declaration and public protocol deliberately from spec §16.
2. Add typed public sync reads and mutation results retaining ETag, Location,
   conflict current values and tombstones. Run every pinned sync case.
3. Implement per-origin/account/app durable snapshots, resumable staging,
   hash-verified resource storage and atomic complete-or-previous publication.
4. Persist ordered UUID operations, local ids, drafts and attachment manifests
   before saved state. Retry only eligible failures; retain conflicts visibly.
5. Integrate account-scoped startup/home metadata, app reads/search/resources
   and module editing through the store. Auto-sync on availability; distinguish
   network loss from explicit refusal. Keep remote-only features truthful.
6. Exercise invented multi-page data, interrupted resources, restart, hash and
   disk failures, account changes, permission scope changes and exact intended
   writes. Qualify SDK/native flows, signed release and physical acceptance.

No browser cache, visited-page cache or manual original-file list counts as this
feature. Backend rollout and app capability matrices remain server-owned. Never
infer a private path or server-derived value; local pending projections must be
clearly drafts. Real phone content is not test data.

## Store API and integration responsibilities

`CarriedStore` owns a single identity namespace and must have one active owner per
origin/account/app. Construct that identity from the verified signed-in account;
a caller may never pair another account's authenticated client with the store.
The native session must gate opening a namespace and lock its owner at sign-out,
including cancelling in-flight loads. A stored access refusal stays locked across
restart until a successful authorized snapshot. Network errors preserve the copy.

The store stages pages durably, downloads every required resource into verified
content objects and publishes the usable manifest atomically. Its first complete
walk is followed immediately by a delta walk. Optional originals may be absent;
required damaged/missing objects report an integrity failure rather than returning
bytes. Callers retain the previous complete snapshot while progress reports the
stage. Metadata may travel with the snapshot and is checked against its declaration.
The outbox and UI do not follow automatically from constructing this store.

`CarriedStoreTests` uses the pinned HTTP mock to check cold reopen, resumed page
cursors and resources, corruption repair, separate accounts, durable refusal,
stale cursors and an obstruction in owned storage. That last check proves a write
failure. `scripts/carried-disk-full` separately fills a bounded invented mounted
volume to real ENOSPC, checks cold snapshot/draft retention and rejected new
saves/picks, then frees space and qualifies delivery recovery. It refuses a host
volume. The opt-in `LiveSyncReadiness` suite has
its own environment switch so a read-only delivery check never enables ingest.
It prints aggregate counts, persists no account content and qualifies only the
snapshot/delta protocol. An empty live dataset cannot qualify populated resources.

## Native integration continuation

Recheck the live wire and pin item-reference inputs and into-only upload semantics
before exposing the newest tree forms. Keep ordered writes and local-id rewrites
in a durable owner beside the complete snapshot. Native reads must go through the
same identity-scoped owner, including cold-start launcher metadata and resources.
A successful foundation test is not an offline-feature release. Qualify the
populated cold-offline story and convergence before shipping the full feature.

## Durable outbox boundary

`CarriedOutbox` owns a persisted operation ledger beside its snapshot. It keeps
UUIDs, drafts, resolved wire content, retry deadlines, accepted identities and
revision chains across restart. It rewrites only declared item inputs and local
targets after Location; plain text is untouched. Conflicts keep both the draft and
current item. Lost or malformed answers stay uncertain and cannot be discarded
as if they were never sent. An answer that stays unreadable for three attempts may be
removed from the list by the person, with a note that the server may have applied it
(hmobile#443). Replacing a conflict draft requires a new operation.

The foundation currently serializes the whole queue; a blocked operation pauses
later work. Native session ownership, visible draft/conflict resolution, typed
item pickers and automatic scheduling now consume this foundation. Attachment
staging now uses the delivered public wire. The native file picker keeps provider
bytes in the account-scoped outbox before Save. Each file has a stable UUID and
hash, followed by the action's separate replay UUID. A lost stage or action
answer retains those exact identities. Pending changes can open the owned
original offline. Discard retains remote stage cleanup until reconnect.
The ledger alone is not offline write functionality. Do not install or claim this
as a complete always-available release before the native story is qualified.

Booking import prefers the selected trip's declared `documents` file action, using
that same owned provider retention and outbox. The generic ingress sheet remains
only for older declarations without this action. Verify cancelling the action,
picking an invented PDF offline, cold reopening its complete pending original,
lost stage/action replies and exactly one import into the selected trip. After
convergence its declared document must remain readable cold and offline.

The selected contract pin includes public staging, typed file constraints,
choice-filter kinds, item-input metadata and into-only ingest.
The generic app menu must not offer an unqualified upload for an into-only app.
The new routing case runs through public SDK calls against the pinned mock.

## Native capability boundary

The session owns one library per verified origin and account. Home restores the
last authorized launcher before contacting HMC. Its availability/foreground loop
walks both carried apps without opening them. Contract and views travel with a
complete snapshot; native lists, detail, declared resources, itinerary references
and local text search use that snapshot. Local list order is deterministic by
its declared date/title, not an undocumented server ranking.

| Feature | Carried reads | Durable writes | Remaining qualification or dependency |
| --- | --- | --- | --- |
| Launcher and app declarations | Yes, scoped to verified account | Not applicable | Native cold-start probe |
| Trips, records, people, trees and declared kinds | Complete snapshot and local queries | Ordinary declared single-item actions | Full native app matrix |
| PDFs, previews, passes and graph resources | Required bytes hash-verified | Not applicable | Full deployed resource matrix |
| Edits, creates and deletes | Pending projections distinguished from confirmed values | Persisted UUID ledger | Native entity recreation, lost-answer replay and offline deletion qualified; complete deployed action matrix remains |
| Related-item POST commands | Parent remains intact; draft visible in Pending changes | Queued public action | New related item appears after reconciliation; no invented parent fields |
| Conflicts | Current server values and retained draft | Explicit new operation against shown revision | Native validation correction, deleted-item recreation and explicit concurrent-edit choice qualified; complete deployed failure matrix remains |
| Typed item inputs | Declared kind, local and server ids | Local ids rewritten only in declared inputs | Native picker matrix |
| Maps | Coordinates, carried graph and the trip's declared map image | Ordinary declared edits | Trip SVG opens/shares from carried bytes; country-outline geography is bundled; street detail needs internet |
| Local exports | Only export resources declared required by sync | Not applicable | Server export declarations/local native exporters unfinished |
| Photo originals | Optional resources may be absent | Not implemented | User allows HMTrip photo originals to be excluded |
| Attachments | Existing documents and pending owned originals | Public staged files and atomic attach actions | Native provider/cold replay qualified in the issue record; physical OS acceptance remains |
| AI, weather and live feeds | Existing stored data only | Remote dependency remains explicit | Full remote-only flow matrix |
| Background refresh | Last complete snapshot survives suspension | Durable queue survives suspension | Foreground availability plus a separate iOS processing request; actual background window requires phone evidence |

A successful cold-read or SDK test is a slice, not full issue acceptance. Full
native attachment qualification, exports, complete deployed action/failure coverage and background behavior
must be completed or explicitly scoped before this is an always-available release.
The current branch remains an integration branch until those gates are resolved.

## Native qualification

Build the shared native runner, then run `scripts/carried-probe --runner <path>
--output <new-directory>`. The optional `--appearance dark --large` exercises
maximum accessibility text with the same native story. The pinned loopback fixture
carries multiple trips and trees over bounded pages while neither app is opened.
It then disconnects every application socket, cold-starts, opens an unvisited trip,
previews both PDF pages, searches an unvisited person, changes a declared item
selection and name, restarts before reconnect, and independently checks the exact
UUID/revision/form and resulting server item. Uploaded files and real accounts are
not involved. Requested and installed executable hashes must match.

The SDK transport-denial cases independently reject any accidental HTTP read,
retain local ids through create/edit/delete, and exercise explicit conflicts and
caller cancellation. These do not prove that iOS granted a background window.
That part remains a physical-device check, as for photo processing windows.

Refused drafts can be corrected explicitly in Pending changes, preserving all
previous intended fields while creating a new operation UUID. A deleted item's
draft never reappears as an authorized record. When its entity declares a create,
Recreate opens that form for review and creates a new local/server identity;
it does not reuse the deleted server id. Unsupported create operations are not
inferred from private routes. An uncertain send must still reconcile its original
UUID before any discard or replacement.

The `--conflict` native scenario refuses the queued edit with declared 412 current
values, restarts while unresolved, and requires Keep my draft. The fixture checks
zero accepted writes before that choice, a new UUID and the shown revision on the
replacement, exactly one committed mutation, and independently reads final values.

The optional `--browser` starts a synthetic system-browser PKCE sign-in rather
than passing fixture credentials at launch. It verifies that this alternate
authentication path activates the same verified carried account and automatic
unopened-app sync. Subsequent disconnected launches must restore that identity
from the stored session. An actual passkey ceremony remains separate.

Pending changes uses the same value-route navigation as item details and stays
open while sync revisions update. Its controls retain a full touch target while
status text changes; a small caption must not be the only tappable area.

The `--recovery` qualification adds an explicit validation refusal and retained
correction, a concurrent tombstone and review/cancel before offline recreation.
It restarts before the create is sent, loses the accepted create's response,
restarts with that uncertain operation, and reconciles its original UUID and
wire content. It then cancels a delete, queues the confirmed delete offline,
restarts and checks the exact server identity/revision and final tombstone.
The independent fixture requires no accepted write before explicit recreation,
no duplicate create, no resurrection and no business reads while disconnected.
This extends client qualification; it does not settle attachment or choice-create
contracts or prove an iOS background execution window.

The recovery story is qualified in light appearance and dark appearance with
maximum accessibility text. Scroll the pending-change list to reach controls
outside the viewport. Native confirmation cancellation follows its actual system
presentation: a popover can be dismissed outside its bounds without a separate
Cancel button. `--delete-check` isolates that read/cancel path and independently
requires no outgoing business write.

`--upgrade-from <older-simulator-app>` starts on a separately built older app.
After the offline edit is stored and the process stops, the fixture installs the
new app without uninstalling. The cold launch must recover the carried data and
pending edit, then finish the same reconciliation story. Packaged build numbers
and executable hashes are checked independently; a same-build reinstall does not
qualify as an upgrade. This tests an in-place Simulator update, not an App Store
or physical-device update.

XCTest can install the app from `DependentProductPaths` before the first launch,
even when `UITargetAppPath` names another artifact. The probe points those paths
at the older app, installs it again after XCTest preparation, and reads back the
installed build before the initial launch and before the upgrade. A UI story
alone cannot qualify an upgrade whose earlier data was created by the newer app.


The next independent qualification slice uses two invented accounts on the same
origin, sharing item ids but different visible values. Drive native sign-out and
sign-in, rather than changing fixture credentials behind an existing session.
Keep an offline edit for the first account, sign out offline and cold-start at
the sign-in screen. The second account must carry only its own rows and no first
account draft, including a disconnected cold restart. Returning to the first
account must restore and reconcile that draft exactly once under its original
identity. The fixture records authenticated subjects beside reads and writes;
it rejects a first-account draft sent as the second account. This qualifies the
native account boundary without requiring a new server feature or real accounts.

The resumed light-appearance account story passes: native offline sign-out and
signed-out restart, a second account's cold disconnected detail, no foreign
pending change, then the original account's retained draft reconciled exactly
once. The fixture rejects writes under the wrong authenticated subject.
The first resumed run is excluded because Save Password consumed its first
post-login tile tap; the runner now triggers its interruption monitor with a
neutral header tap before opening an app. This is Simulator account-boundary
evidence, not a physical background or attachment check.

## Public files and choices

`--files` uses the Simulator's real Files provider with an invented text file,
then creates a tree choice and a person offline, attaches that file, cold-starts
before sending and loses both accepted stage and attach replies. The fixture
requires the resolved tree query and person target, unchanged operation/file
UUIDs, exact bytes, no duplicate attach and a final cold carried original.
The independent native report qualifies this story, including the original
opened before sending and again after final offline restart. Earlier failed
picker queries, lazy-row visibility and Quick Look text-type assumptions are
excluded. The issue records exact revisions and packaged runtime hashes.

An earlier run also exposed a startup ordering defect: a request before launcher
metadata existed consumed the sync throttle without reading any app. Requests
now wait for the launcher. The next run independently observes complete walks
of both unopened apps before its later navigation failure.

Entity creates retain selected choice-filter queries. Declared `of` supplies the
kind used to resolve a local choice id before sending; unrelated text is never
rewritten. Choice creation itself uses its declared path, ETag and Location,
while the pending item uses the target kind's declared title field.

Read-only deployed inspection found no tree membership field on carried people
or unions, so local tree filtering cannot be inferred from private graph/model
semantics. hmtree#153
requests declared authorized membership and typed GEDCOM file descriptors.
The server's earlier offline closure does not qualify these native surfaces.

The trip's declared map image now opens from its tool row using carried bytes.
SVG renders as an image in an isolated, script-free renderer with no cookies,
navigation or external resources. Native sharing keeps the original SVG bytes;
raster maps export as PNG. The normal carried probe includes a synthetic vector
map, independent colored-pixel evidence and native sharing before the existing
cold full-PDF story. Keep its complete report distinct from a visually verified
map or successful data fetch.

## Network waits and per-app failures

Every native request has a total response-body deadline in addition to
Foundation's inactivity timeout. A real loopback fixture drips incomplete sync,
download, stage and action replies. Tests retain the previous usable snapshot,
release the walk, preserve uncertain identities and reconcile accepted work.
Removing the total bound fails the independent timing assertion.
A resource download's total bound scales with its declared size (the request's
minute, or the bytes at 32 KB/s): a flat minute failed large files on LTE and VPN
(hmobile#237). A failed refresh now names its cause beside the notice.

A walk hashes each object once per process and counts progress by size, not by hash: hashing
every object after every download made each sync quadratic, and Home's spinner ran for minutes
(hmobile#238, 0.94.1). Up to four resources download at once, in the default service class
(`.background` let iOS throttle a sync the person waits for). A timeout names the path and its
bound instead of "NSURLErrorDomain error -1001". Every walk logs `carried: <app> synced in N s`
or `failed after N s: <cause>` to the upload log, so a shared report shows it. Home's light
spins only for a sync the person started (Sync now, Retry) or while an app has no complete copy;
the routine refresh on return to the app stays silent. The light's popover title follows the
light, and a running or failed sync shows as its own row.

A failed send waits before its next attempt (10 s, doubling up to an hour). A sync the person asks
for (Sync now, Retry, Retry connection, pulling Home) clears that wait and sends every change that
does not depend on another one (hmobile#445); automatic syncs keep it, except the
first after launch and on regained network.

The app wakes itself when the wait ends, so a change does not need another sync to go. A send
that failed for want of a connection waits a minute at most: right after a reconnect iOS still
reports "offline" for a moment.

A write's `ETag` is accepted strong or weak. Away from home the answer passes Cloudflare, which
compresses it and marks the tag weak (`W/"1118"`); the revision in it is the same (hmobile#443).

Metadata failures precede the store walk. Their notices remain per app, beside
the carried content, until that app recovers or is removed; Home shows only a mark on that
app's tile (accessibility value "Sync needs attention"), never a banner (
hmobile#252: a red banner after each wake read as a breakage while the copy still opened).
The mark appears only once the app has failed for 3 minutes without a success in between
(`FailureMarks`); the app's own notice shows the cause at once. Probes pass
`-hmCarriedMarkDelay 0`.
A walk that fails while reading on a transport error is retried once, silently, on a new
URLSession (`AppClient.withFreshConnection`): the first walk after the phone wakes can hang on a
pooled connection that died during sleep until its bound cuts it. Only the retry's failure
marks the tile; the log shows `carried: <app> retrying on a fresh connection`. A failed write is
never retried there, its uncertainty belongs to the outbox.

The OS background sync (`BGProcessingTask` `.carried.sync`, asked for 15 minutes after the app
leaves the screen) logs `carried: background window` when iOS starts it and `background window
ended complete|incomplete after N s` or `expired` when it stops. Only these lines in a phone's
diagnostic report prove that iOS granted the window: a simulator trigger does not (hmobile#165). A healthy
second app cannot clear the first app's failure. The normal native scenario
checks this sequence before its disconnected cold-start story.

The `--passes` story cold-opens a never-visited trip's QR, Aztec and PDF417 cards
and original Wallet files after full sync and socket disconnection. Rendered
barcode samples are decoded independently with zxing-cpp, including dark/maximum
text. Run this optional probe with `uv run --with pillow --with zxing-cpp python
scripts/carried-probe --runner <path> --output <new-directory> --passes`.
Its `--blank-pass-symbols` mutation must fail the aggregate decoder check even
when native navigation succeeds; source PNG decoding alone is insufficient.
These invented unsigned originals qualify offline opening/sharing, not Wallet
installation. `--trip-files` separately checks real PDF-provider import and replay.

## Prepared booking edits without a model

Outcome: an unavailable remote proposal must leave the carried booking editable.
Use the public prepared wish action, retain its current place/address/remark, and
require explicit Save before queuing. Cancel must send no mutation. Verify cold
offline preparation failure, manual edit, restart before reconnection, lost write
reply replay under the same UUID/revision, and the final cold carried values.
The independent fixture rejects unexpected methods, fields, paths or revisions;
remote proposal attempts are counted separately from local business reads.
The fixture action in `fixtures/hmtrip-prepared-edit.json` is the public deployed
HMTrip wish edit declaration, sampled read-only with the test account. Run
`scripts/carried-probe --runner <path> --output <new-directory> --prepared-edit`;
add `--appearance dark --large` for the accessibility presentation.

## A geographic map carried with the app

Outcome: authorized coordinates stay geographically readable without downloaded
system tiles or a previously visited region. Carry a pinned country-outline asset
in the app, use native MapKit pan/zoom and existing cluster/detail routes, and
load every local item in one read, without the remote-page safety cap (hmobile#455).
Street detail remains an explicitly online alternative; country outlines do not
pretend to contain local roads. Verify cold offline rendering with independently
counted land/water pixels, a person beyond the old cap, native pan/zoom, cluster
opening, the inline detail map and detail Back in both themes and at large text sizes.

The public source and hash are pinned in `carried-world-source.json`. Its
[Natural Earth license](https://www.naturalearthdata.com/about/terms-of-use/)
permits redistribution. `scripts/carried-world-build <downloaded-source> --check`
reproduces the asset exactly; no download happens in the application.
`scripts/carried-probe --runner <path> --output <new-directory> --world-map`
qualifies the bundled canvas separately from the declared trip SVG. The fixture
contains more people than the remote map cap and checks its final singleton,
cluster members and native camera motion. Pixel scans use the map's screenshot,
not a cached system tile or the source geometry. Street rendering remains outside
this disconnected qualification. Physical gesture acceptance remains separate.

A declared choice filter without a matching public item field has no local
membership semantics. Preserve the unfiltered copy and use the declared remote
list as a compatibility read; disconnection must surface its failure rather than
inventing an empty filtered tree. The SDK check requires that remote read to be
attempted, rejects it with a synthetic offline transport, and then cold-reads the
unfiltered copy without more HTTP. This does not settle the server membership
request: full filtered offline parity still depends on the public declaration.

### Related trip commands and boolean edits

The next bounded native action slice uses the public wish, note, gap-ignore and
trip-edit declarations pinned in `fixtures/hmtrip-carried-actions.json`. Its
outcome is durable explicit commands across cold restart, without inventing
related records before reconciliation or merging their fields into the parent.
Cancel writes nothing. Reconnection must preserve the same wish operation after
a lost accepted answer, send later commands in order, advance the parent revision
for archiving and leave exactly the intended related records and boolean values.
`scripts/carried-probe --trip-actions` independently checks wire bodies, revisions,
UUID replay and the final cold offline related-item routes. This remains a
Simulator slice rather than physical background acceptance.

Revision conflicts are compared only with the public fields the pending edit
writes, captured from the carried item including preceding pending edits. If
those fields are unchanged in a newer conflict answer, a replacement operation
uses a new UUID and that revision, retaining its exact intent. The refused UUID
stays in the ledger. Changed fields, missing expected values on older ledgers,
commands and file inputs retain explicit review. A bounded drain stops repeated
revision churn rather than silently retrying forever. A lost replacement answer
replays that replacement unchanged after restart.

The native `--trip-actions --trip-revision-conflict` variation changes the public
trip name before its queued archive. Archiving must finish under a replacement
UUID at the shown revision without presenting a false conflict, while retaining
the changed name. The related wish still exercises exact lost-answer replay.

### Existing-person relationship commands and links

Outcome: choose an unvisited carried person through the public typed spouse
input, retain that command and a subsequent ordinary links edit offline, and
send only the chosen identity and changed link after reconnect. Cancel writes
nothing. A lost accepted relationship answer must replay unchanged, then advance
the anchor revision for the queued links edit. Cold final details must preserve
both the relationship and untouched contact values, without a business read.

The deployed action and field subset is pinned in
`fixtures/hmtree-carried-actions.json`. Run `scripts/carried-probe --tree-actions`
in both themes, including maximum text. The fixture uses the complete unfiltered
person copy; it does not qualify missing public tree membership or Places sync.
Those declarations remain server dependencies rather than inferred local data.

The `--tree-actions --tree-detach` variation starts with an existing relationship,
selects its declared spouse enum and person id, then retains the detached-link
command across restart and uncertain delivery. It must remove the reciprocal
references without deleting either person or losing the later contact edit.
The relationship remains confirmed until reconciliation; a pending command does
not fabricate the server's derived family structure.

Typed item inputs use a pushed choice page. When the referenced entity declares
search, the page searches the complete loaded choice list without requiring a
connection to a carried kind. Back leaves the outer form draft intact; choosing
changes only the typed id, and only the outer Save queues the action. Loading,
read failure and Retry remain visible. Qualification must include a never-opened
person selected through search, Back without selection, explicit Cancel, and the
cold outbox/reconciliation stories in both themes and at maximum text.


The deployed relative-create fixture pins HMTree's public `add_child` and person
`edit` declarations, including enum choices and string birth values. The tree
create variant of the carried probe checks Cancel, typed child input, a later
sparse parent edit, cold retained drafts and lost-answer replay. A related create
must not project the child's fields into the parent. Server-returned names and
relationships are used only after reconciliation; no private name or membership
formula is inferred. This extends the form matrix rather than claiming that every
deployed action is qualified.

Simulator acceptance is sufficient for reproducible native forms, cold offline
reads and durable mutation delivery. Actual OS background execution and physical
PhotoKit behavior remain separate device gates.


The timed-booking variant pins the deployed journey action and datetime fields.
It explicitly sets both native date/time controls while disconnected, preserves
their RFC3339 selections in a cold draft, and replays an uncertain create without
changing its UUID or body. The fixture independently bounds both selected times
by the control window and checks the offset-bearing wire format, ordered values,
exact route and sparse string inputs. Final cold detail clocks must agree with
the accepted instants. Cancel makes no queued write. This qualifies explicit
Set and carried datetime round-trip, not every calendar-picker gesture.

## Standalone person identity qualification

The deployed entity create is pinned independently of relative commands in
`fixtures/hmtree-person-create.json`. Run the native probe with `--person-create`
to exercise its given name, surname, sex and literal birth inputs. Cancel must
queue nothing. Save retains a local person, and an edit before reconnection
targets that retained identity. No server-computed display name is synthesized. Until a declared title is known,
the native list, detail and typed picker say Pending item instead of exposing
the internal local identity.
The fixture deliberately supplies a title unrelated to a client name formula.

After a cold disconnected restart, retain the edit, lose the accepted create
answer, restart again and reconcile its frozen UUID. The subsequent edit must
use the returned server identity and revision. Final cold search/detail must
contain one resolved person, the untouched create fields and the edited note,
with no surviving local duplicate or business HTTP reads. Light and maximum-text
dark variants qualify this behavior without a redundant phone check.

## Gap remedy qualification

A trip warning must expose its declared detail and conditional remedies through
the native itinerary. Qualify Connect only for a journey break and Add a stay
only for unaccounted nights, using the public forms. Cancel writes nothing.
Disconnected commands survive restart, replay a lost accepted answer exactly,
and converge to new bookings with the obsolete warnings removed. A remedy can
return the refreshed trip rather than its target gap; never project an accepted
item POST response as the target kind. Keep the last confirmed copy until sync
publishes the actual affected kinds and tombstones.

## Booking record actions

The bounded `--trip-actions --record-actions` probe pins public booking fields and
actions in `fixtures/hmtrip-record-actions.json`. Its outcome is a retained booking
note, sparse category edit and explicit deletion, including populated Cancel and
delete Cancel, cold offline restart, lost accepted note response, exact UUID
replay and authoritative note/reference/tombstone convergence. The editable booking
must retain its untouched address and remark; a queued deleted booking must remain
hidden after restart without breaking its parent itinerary. Final cold native
reference navigation must reach the created note. Both themes and maximum text
qualify deterministic behavior, separately from actual OS background scheduling.

Entity callback destinations and reference details use the same shared native
page route as resource previews.
Mixing a value-based item reference with an already presented item-bound route
of the same type recreated the parent above the note. The cold note check must
assert its body and Back through the original booking to the itinerary, so a
correct title or initialized hidden destination cannot qualify navigation.

Prepared-action fallback notices belong inside the form's scrolling list. A
fixed warning above the editor consumed its usable keyboard viewport at maximum
accessibility text. The native record variation now re-resolves the actual form
input after focus and checks sparse editing with the warning in the same list.

## Public tree creation and dependent identity

The tree-creation probe pins the deployed choice filter and tree-management
entity in `fixtures/hmtree-tree-creation.json`. The two public create routes
are distinct: the filter returns a choice, while Settings returns a tree item.
Qualify Cancel, a retained rename and boolean, archive/unarchive commands,
then a second tree created through the choice filter and a new person carrying
that local tree in its query. Lose the first accepted create answer, restart
the process before retry, and require an identical replay before dependent
operations use the resolved identity and current revision. Final cold reads
must contain the renamed tree and exactly one created person.

The public person declaration still omits tree membership. The fixture does
not add a fabricated field to fix that omission: selected-tree reads may try
the declared remote compatibility path and visibly fail while disconnected.
Clear to All for local browsing. Record those scoped compatibility attempts
separately from unexpected business reads; full filtered parity still needs
the owning server enabler.

### Trip creation and remaining declared tools

Qualify the public trip entity in `fixtures/hmtrip-trip-lifecycle.json` through
its native itinerary entry point. A cancelled populated create must do nothing.
Create a trip offline, retain dependent notes and every manual category before
reconnecting, restart cold, and reconcile a lost create answer using the same
operation identity. Resolve dependent paths to the confirmed trip, then prove
final cold itinerary and notes. Verify explicit AI submission and staged original
bytes separately; extraction is remote, and Save retains the submitted request
rather than promising locally generated bookings. Use both appearances and
maximum text, keeping existing accepted resource and conflict evidence scoped.

The confirmed trip's public identity also replaces its retained native selection
and transient create row. Neither reconnect nor a cold start should require
manual reselection, and the trip menu must contain only the confirmed row.
Resolve through the durable Location ledger, never by comparing titles.

Published carried revisions also invalidate the open itinerary and supporting
notes, even when trip and reference identities stay unchanged. The independent
`--trip-refresh` scenario publishes booking and note changes without a local
write, verifies the already open trip, then repeats and cold-opens offline.
Editable action drafts keep their captured form values; refresh targets the
read-only trip projection.

## Apps without a sync declaration

A native app may create its account-scoped reader before its public contract is
loaded. After a valid declaration explicitly omits sync, the host detaches that
unused reader and keeps online views and actions on their normal authenticated
routes. Absence of a first snapshot must not turn an online-only Save into a
locked-copy error. This does not bypass a refused or locked existing snapshot:
its metadata read still fails before capability discovery and remains fail-closed.
Online tree fixtures independently capture refusal, retry and exact writes;
carried fixtures continue to qualify refusal and durable offline drafts.
