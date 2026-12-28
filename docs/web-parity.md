# iOS web parity

hmobile#318 records acceptance of the
inventory and the operator’s mkphone check. The inventory compares the deployed
web UI at phone width with the authenticated iPhone Simulator. Native rows name
the client entry points. Web-view rows name the mounted entry points. Missing
journeys link to their implementation issues. The rows about administration
record read-only navigation and the controls on the forms.

## Settings and administration

Settings and administration are HMC’s web pages only, see
[settings pages](architecture.md). Account and the upload journeys stay native.

The Test HMC has an ordinary
member and a synthetic administrator.
The ordinary member sees Account in HMC’s menu and has a separate Upload
entry. HMC composes each app’s administration for the administrator.
HMC #676 records the role
checks. The simulator used a fresh install with Photos revoked and Uploads off.

## HMC

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| Home and launcher, Search every app, Info | native | The HMC mark returns to the launcher. Search opens from Home. Info is in the account menu. The Test HMC member opened each app listed below. |
| Account email, passphrase and passkeys | native | Home → Account menu → Account. Passkeys appears when HMC advertises support. See [passkey acceptance](architecture.md) for credential and device checks. |
| Account profile, including name and date fields used by apps | web-view | Home → Account menu → Account → Profile settings. It opens HMC’s authenticated `/_hmc/account` form. Back returns to native Account. |
| Upload, receipts and Undo | native | Home → App settings → Uploads and Receipts. The receipt list filters by app, method, status and filename, opens linked items and offers Undo on eligible receipts. Receipt filter evidence |
| Routing Activity time presets and date range | web-view | Receipts → Routing Activity opens HMC’s member page with presets and custom dates. Back returns to the native filters. hmobile#374 |
| Attention, acknowledge and dismiss | native | Home → connection status → Needs attention. The administrator sees the history and its available actions. The ordinary member receives no HMC Attention page. See [Attention actions](architecture.md). |
| Household location, energy, language and theme | web-view | Home → Settings menu → Settings → Household. The administrator opened the mounted form on the iPhone 17 Simulator. |
| AI tokens and Models | web-view | Settings → AI tokens or Models. The iPhone 17 Simulator opened both. Models groups its controls under Tier, By purpose and Catalogue. |
| Alarms, Attention notifications and upload limits | web-view | Settings → Alarms, Attention notifications or Upload. The iPhone 17 Simulator opened each form. The native App settings → Uploads page holds the phone’s own upload preferences. |
| Routing rules, copy rules and activity | web-view | Home → Settings menu → Settings → Routing as administrator. The mounted Routing page exposes Rules, Activity and the add and check controls. |
| People, including person and passkey policy controls | web-view | Home → Settings menu → People. The administrator opened the roster in iOS. The person’s own passkey management is under native Account. |
| Installed apps, App Store, app settings and lifecycle controls | web-view | Home → Settings menu → Apps. Expand an installed app to see HMC controls, the app’s sections and links to configuration, logs or metrics when declared. Lifecycle controls are administrator actions. |
| System, services, backups, observability and diagnostic reports | web-view | Home → Settings menu → System. The administrator opened System and Diagnostic reports in iOS. System groups controls under Keep it running, Access, Devices and files, Records and Advanced. |
| File manager and audit | web-view | Home → Settings menu → System, or Search settings. An audit link in Attention opens HMC’s Audit with its filter. |
| App-owned file forms | web-view | Search settings opens HMC’s page with the form, including HMFoto/HMeme archive import and translation upload and HMTree translations. |
| App configuration | web-view | Home → Settings menu → Apps → the app → Settings, or Search settings, which opens the page at the field. |

HMC’s web Settings and System use their exact routes without a trailing slash.
The published-route regression check
opens People, Apps, Settings and System from the same iOS menu against strict
routes. HMC’s API coverage map
identifies JSON routes and exemptions for server-side actions.

## HMBI

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| Calendar Day, 3 days, Work week, Week, Month and Year, swiping over days, pinching and Today | native | HMBI → Calendar, the view under the options. [Calendar touch scrolling](architecture.md) names the probe that exercises them. |
| Calendar search and open a match | native | Search at the bottom. An invented result opened and returned to the held date. |
| Search narrowed to Events or Tasks | web-view | Tasks searches its own list. HMBI → Tools → Open on the web → Search chooses Events, Tasks or All. |
| Create, edit and delete an event | native | Hold a slot to open New event with its start and end. Tools → New event does the same without a time. An event's page edits its fields and deletes it. The fixture checked the submitted held times. |
| Event recurrence, all-day dates and skipped days | native | An event's rows. Deleting one date of a series offers Only this date. `scripts/calendar-repeats-probe` against HMBI 3.24.0: an edited title left the times and the skipped day as they were, and each save sent its own field alone. Extra dates and the time zone are typed on the web. |
| Create, rename, complete and delete a task | native | The Simulator exercised the deployed task declaration with invented data and independently checked the edited title, completion flag and removed ID. |
| Task due dates, recurrence and skipped days | native | A task's rows, from HMBI 3.24.0 on. The same probe made a task weekly, left a day out and finished it: it stayed, due a week later. |
| Reminders and rules | web-view | HMBI → Tools → Open on the web → Reminders. The signed-in Simulator switched between Direct and Rules and found New Rule. |
| Personal language, security, calendar export and connected services | web-view | HMBI → Account menu → Account, as on the web. The authenticated form has Profile, Language, Security and your data, Calendar file and Connected services. Its controls cover CalDAV sync, calendar feeds and Schulmanager Online. |
| About | web-view | HMBI → Tools → Open on the web → Account menu → About. |
| Review documents and submit from the file picker | web-view | HMBI → Review → Add from a document. The Simulator located the entry. On an isolated deployment it accepted an invented proposal and rejected another, creating only the accepted event. |
| Document input from iOS sharing | native-only | HMC in the system share sheet. A synthetic UTF-8 schedule went through HMBI’s Schedule choice, delivered and produced matching Review proposals. Share acceptance |
| Administer sources, exposures, drop-ins and Telegram | web-view | HMC Settings menu → Apps → HMBI → Secrets and plugins as administrator. App settings, People, status, logs and metrics are on the same installed-app panel. |

## HMFoto and HMeme

Test HMC runs HMedia with Memes. HMFoto is a separate deployment. The HMFoto
native fixture exercised Account, Tools and Upload in light and dark at the
largest text size. Earlier deployed checks opened the HMFoto and HMeme roots
and both mounted entries. Media evidence

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| HMFoto Photos and timeline grouping, search, filters, Places, Albums and People | native | Open HMFoto from Home. Existing iOS gallery, people, grouping and paging probes cover the named entry points. |
| HMFoto item viewer, save, share and Photos deletion | native | The viewer supports media actions and matches device deletion to the original. The operator confirmed deletion from Photos on mkphone. hmobile#296 |
| HMFoto/HMeme archive import and translations | web-view | Settings menu → Apps → the installed app, or Search settings. The authenticated Simulator reached HMFoto’s Import an archive page. |
| HMeme / HMedia Memes, Random and Upload | web-view | HMedia → Tools → Open on the web. The mounted controls switch between the meme list, Random and Upload. |
| Make a meme and Ask AI | web-view | The deployed HMedia menu exposes both in the mounted meme app. The empty test archive establishes access to its controls. |

## HMTrip

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| Trip timeline, switch, create or edit a trip, open itinerary records | native | The trip fixture exercised switching from Timeline and opening a record. See [trip capabilities](architecture.md) for the corresponding lifecycle and booking forms. |
| Documents, gaps, photos, notes, passes, search, import and export | native | Warnings stand in their day, files and notes under Documents, the rest in Tools. [Trip tool checks](architecture.md) verify files, native Back and refusal. Wallet uses the iOS share sheet. |
| Personal settings and My trips | web-view | HMTrip → Account menu → Account, as on the web. It opens the mounted form for profile, language, AI support and My trips. |
| Trips & membership and recent extractions | web-view | HMC Settings menu → Apps → expand HMTrip → Trips & membership or Recent extractions. The synthetic administrator opened membership in iOS. |
| Deals and remembered filters | web-view | HMTrip → Tools → Deals. The mounted HMTrip header also offers Deals. Each entry opens the server page fresh so filters follow the signed-in person. hmobile#373 |

## HMTree

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| Trees, people, families and places | native | The member opened HMTree on iOS. The invented tree and summary fixtures verify opening a person, navigating the tree and returning; `scripts/trees-probe` runs a new tree, choosing a person and archiving against HMTree itself. |
| Tree, Map and Timeline | web-view | HMTree → Tools → Open on the web. The mounted root renders the three modes. |
| Administration, translations and logs | web-view | HMC Settings menu → Apps → HMTree. Search settings also exposes the declared translations form. |

## HMNews

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| Now, topics and publisher articles | native | Open a topic in Now to see its machine-written digest and paged Sources. Tap an article to open its publisher. Older servers offer the first source and mounted Topic. |
| Threads and rules | native | HMNews → Follow: list, forms with live matches, remove. Follow and Mute on a topic. Needs HMNews 0.18.0; before it, the web page. |
| Dashboard, feed list, Send to apps and About | web-view | HMNews → Follow → All feeds and Send to apps; HMNews → Tools for the dashboard. |
| Feeds and other instance configuration | web-view | HMC Settings menu → Apps → HMNews as administrator. |

## HMArchive

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| Folders, Review, search, moving, deleting, new folders | native | `scripts/archive-folders-probe` against HMArchive 2.35.0: every answer of Review, Select, the folder page, search, largest text and no connection. |
| Rename, merge and remove folders, intake and filing rules | web-view | Tools → Operations. Operations exposes Send and folder rules by document kind. |
| Personal account, Ways in and About | web-view | HMArchive → App settings opens the mounted Account page. About is in the mounted account menu. |
| Intake configuration, layout, migration and refile | web-view | HMC Settings menu → Apps → HMArchive as administrator. Intake is under Secrets and plugins. Layout, migration and refile are under App specifics. |

## HMFin

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| Month list, month detail and filtered bookings | native | Tap income, spending or a spending group to see the matching bookings. Tap an individual booking for its amount, date and details. Its Change category button works offline too; HMFin makes a rule of the change. Older servers open the same filters in HMFin Search. |
| Documents: list by state and kind, original, new document, delete | native | HMFin → Documents. Needs an HMFin that declares `document`; an older one keeps the month list alone. |
| Document review: accept, discard, edit, read again | web-view | HMFin → Tools → Open on the web. |
| Watch: list, summary, source links, topic, delete | native | HMFin → Accounts → Watch. Finance records have no Share button. |
| Accounts: range, chips, balances, in and out, groups, bookings behind them | native | HMFin opens on it ([docs/architecture.md](architecture.md)). Needs HMFin 2.34.0. Data completeness needs 2.35.0. |
| Investments: value, held, awards, statements, per year, trades, prices | native | HMFin → Investments. Needs HMFin 2.34.0. Trades and prices can be added, trades typed in can be removed. |
| Plan, Tax return and Search | web-view | HMFin → Tools → Open on the web. Tax return offers a CSV download. |
| Send a document | web-view | Send in the mounted HMFin bar opens the shared upload journey. Text processing is tracked in HMFin #69. |
| Instance configuration | web-view | HMC Settings menu → Apps → HMFin as administrator. |

## HMChatOps and HMCrunchy

| Deployed journey | iOS status | Entry point and evidence |
| --- | --- | --- |
| HMChatOps landing | web-view | The member opens the mounted landing page from Home. The synthetic fixture showed a landing page with no operational content. |
| HMCrunchy Reports and About | web-view | The member opens the mounted Reports page. It offers report templates and About. |
| Instance configuration | web-view | HMC Settings menu → Apps → HMChatOps or HMCrunchy as administrator. |

## Verification boundaries

- The operator confirmed on mkphone on 2026-12-20 that HMC Household, HMBI
  Account and HMTrip Trips & membership all opened correctly. Physical
  verification.
- The read-only audit left model and integration changes, credential changes,
  app lifecycle actions and host operations untouched. Tests that exercise
  writes use disposable records or a local mock.
- The empty synthetic collections leave HMArchive
  filed-document readback, populated HMTree edits and HMCrunchy report execution
  outside the root-page evidence. The HMBI Review click opened the document
  entry. An actual document transfer through that picker was outside that check.
- HMBI publishes Calendar, Timeline, School and Reminders walls as kiosk pages.
  The deployed personal calendar has its own view controls and does not link to
  those kiosk pages.
- Android #72 tracks the
  separate Android inventory.
