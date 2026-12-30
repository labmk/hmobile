# Using the app

The app is called **HMC** on the phone. It shows the apps your HMC server runs (photos, trips, calendar and
others) in one place. Words used here: an **app** is one program on your server, such as HMFoto (photos).
**Home** is the screen with one tile per app. **Attention** is the list of things the server wants an
administrator to look at. An **offline copy** is a complete copy of an app's data kept on the phone.

## Sign in

1. Open the app. The first screen asks for **Username**, a passphrase and the HMC address.
2. Type the address as you would in a browser. Without `http://` or `https://` the app uses HTTPS.
3. Press and hold the eye button to see the passphrase. It hides again when you let go.
4. Press sign in. Home shows one tile per app you may use.

- Plain `http://` works only if you type it, and only for addresses on your own network.
- If the server offers passkeys, a passkey button appears beside the passphrase. It opens the system browser.
  Cancel returns to the passphrase form. A server error never removes the passphrase route.
- Before the first sign in the app uses the phone's language. After it, the app follows the language of
  your HMC household: English, German or Russian. A language without translation shows English.
- Web pages inside the app follow the household's language too.
- In native forms, field names, hints and choices appear in that language when the app provides translations.

## Open an app and move around

- Press a tile to open an app. Press the HMC mark to return Home.
- Swipe from the left edge to go back one step. On a web page this goes back in the page's history
  first, then Home.
- Some apps are native screens, some are the server's own web page inside the app. Links that leave your
  HMC open in Safari.
- Dates are day first, times use 24 hours and weeks start on Monday, whatever the phone's region says.
  Currency, temperature and distance are shown as the server sends them.
- Pull down on Home to refresh. While the server is unreachable a **Reconnecting** bar shows and reads are
  retried. A failed save is never repeated for you: check the state, then try again.

## Arrange Home

1. Press and hold an app tile. Choose **Open first**, **Stop opening first** or **Rearrange**.
2. In rearrange mode drag a tile onto another tile's place, then press **Done**.
3. VoiceOver users have **Move to first tile**.

- Links on Home offer Rearrange only.
- Order and default app belong to your account on the server and show on every phone.
- The default app opens once per launch. Changing it takes effect at the next cold start.
- An older HMC keeps its normal launcher and gets no preference writes.

## See what needs attention

- The connection light on Home opens a small list: **HMC needs attention** and connection status.
  A count above zero opens Attention. A bad connection offers Retry.
- Only an administrator has an Attention list. Members see no count.
- Each item has **Details** (read only), an action and **Acknowledge**. Acknowledging says you have seen it. It
  does not fix the cause. Swipe also acknowledges.
- An update starts with one tap in its row. Stopping or restarting an app asks you to type the declared word.
  A red item asks for a reason.
- After an HMC update the page keeps a waiting bar until the server reports the new version. If the version does
  not appear, it says so and you can check again. It never sends the update twice.
- An up arrow on an app's tile means an unacknowledged update offer.
- Push: **App settings › Notifications › Needs attention** sends new items to an administrator's phone while
  the app is closed. iOS asks for permission when you switch it on. It needs an HMC with a push key.

## Count badges

- Each tile and the phone icon show counts from one snapshot of the server. A zero shows no badge.
- A question mark means the number is not current or unknown. The total says so too.
- If iOS refuses badge permission, Home still counts and says why.
- The Uploads button counts files waiting or sending, and failures you have not dismissed.

## Settings and administration

HMC's own settings, People, Apps, System and the App Store are the server's web pages, opened signed in
inside the app.

1. Press the cog. Choose **People**, **Apps**, **Settings** or **System**. **Add an app** on Home opens the App Store.
2. To find a setting, use **Search settings**. A result opens the page at that field.

- These pages follow the phone's text size, up to twice the standard size.
- Account, Info, the phone's upload settings, Attention and an app's own forms (add, edit, share) are native.

## Account

Home › account menu › **Account**.

- Change your email and passphrase. Other profile fields open HMC's own page.
- If passkeys are offered, list, rename and remove your own. Removing one replaces the session tokens.
- Adding a passkey happens in Safari on HMC's page. The app shows which account to expect.

## Send photos and files to HMC (uploads)

Uploads start **off**. Signing in asks for no photo permission.

1. Open **App settings › Uploads** and choose the albums to send. iOS asks for Photos access then.
2. Turn automatic upload on. New photos go to HMC when iOS allows it.
3. Open **Uploads** from Home to see the queue, results and failures. Failures stay above the history.

- iOS gives no continuous background time. Uploads run when the app is open, when the library changes and in
  windows iOS grants. The screen says "uploads when iOS lets it".
- The pause/play button holds the queue. A pause survives restarts. Items already handed to iOS finish.
- A file with no answer from the server stays queued and is retried later with increasing waits.
- Large files go in parts when HMC says so. A stopped transfer resends only the missing parts.
- Each HMC and person has its own queue. HEIC photos may be stored by the server as JPEG; a receipt means
  the server took the file, not that the original bytes were kept.
- **Forced sync** (off by default, shown once albums are chosen) keeps sending while the phone is on Wi-Fi,
  charging, with the app open and the screen kept awake. The row says what it waits for. When all is sent it
  rescans every five minutes.
- **Receipts** lists what HMC did with each upload. Swipe to undo an eligible one.
- Photos sent from a chosen **Favorites** album mark the new photo as a favorite once. This is not a
  continuing sync of hearts.

## Share to HMC from another app

1. In any app, press Share and choose HMC. Photos, Live Photos, PDFs, Wallet passes, files, links and selected
   text work. Selected text arrives as `Shared text.txt`.
2. Choose a destination. **Let HMC decide** is checked first. After a successful send, the app remembers the
   last destination for your account.
3. Press **Send** (top right) or Cancel. Cancel removes the temporary copies.

- Only apps that accept every selected file's type and size are listed.
- A Live Photo goes as its still and movie together. If only one part went, the result says so: check Uploads
  before sharing again.
- A file over the server's size for one request waits for the app to open and then goes in parts.
- If the server's check of an app fails, the app is named with Retry.

## Fix metadata on photos already sent

**App settings › Uploads › Fix metadata**. One toggle per repair; **Start** runs those that are on. Keep the
app open, the screen stays awake, and leaving the screen stops it.

- **Fix dates** sends the photo's capture date for photos sent without one (screenshots, messenger pictures).
- **Fix geo** sends the photo's place for files without their own GPS. Needs an HMC with the 1.56 contract.
- **Overwrite** replaces the date and place already on HMC and resends every live photo.
- **Overwrite manually changed metadata** also replaces dates and places edited by hand. It needs Overwrite.
  An overwrite can be undone through its receipt.
- There is no Fix faces: iOS offers no public way to read Photos' people.
- Checking may download originals from iCloud, so it never runs by itself.

## Free up space

**App settings › Storage › Free up space** deletes from the phone photos and videos HMC already holds.

1. Set filters: older than a number of days (30 by default), keep favorites, keep chosen albums, photos or videos only.
2. Press **Check**. The app exports each original on the phone without the network and compares its hash with HMC.
   You can cancel.
3. The review shows how many go, how much space returns and how many stay for each reason. Press **Delete**.
4. iOS asks its own confirmation once for the batch.

- Live Photos and edited photos always stay: only their original still was uploaded.
- An original that is only in iCloud is skipped.
- Deleted items stay in Recently Deleted for 30 days. With iCloud Photos on they leave all your devices, and
  HMC holds the only copy.
- Needs full Photos access. Limited access says so.

## Storage on this phone

**App settings › Storage** lists every app and what it keeps.

- **Clear cached data** drops pictures and lists of one app or all. For all it also clears the web file cache.
  Cookies and what a web page stored stay. It never signs you out or touches unsent changes.
- **Remove offline copy** erases an app's offline copy. Unsent changes stay. The app then reads online.
  **Keep an offline copy** downloads it again; **Download offline copy again** does both.
- A cache holds up to 400 MB of pictures, oldest removed first.

## Work offline

HMTrip, HMTree and every app that declares sync carry a complete copy automatically, per server and account.

- Open apps, search and read with no network. Pictures too large to carry may be missing.
- Edits, new items, deletes and attached files wait in **Pending changes**, each with a stable identity,
  and are sent when the server is back. Pending items are marked as drafts.
- If the server's copy changed meanwhile, you see both and choose: keep my draft, or take the server's.
  A refused draft can be corrected. A deleted item can be recreated as a new one.
- A change with no readable answer after three tries may be removed from the list by you, with a note that the
  server may have applied it.
- Sign-out removes that account's copy. A different account never sees it.
- Live things (AI, weather, street-level maps, HMFin figures) need a network.
- Home shows a failed offline copy under its app with **Retry sync**. The last complete copy stays usable.
- Offline lists are ordered by their declared date or title, not by the server's ranking.

## Photos (HMFoto)

- Sections: Photographs, Places, Albums, People. Controls float over the pictures: sections and Search at
  the bottom, view options and Select at the top, the date while scrolling.
- Pinch to change columns. The held picture stays under your fingers. Heading, favorites and order are in
  the view options. A newest/oldest direction button sits beside Search. Albums keep their server order.
- **Tools** hold upload, the web page, create actions, Ask and **Describe a photo**, **Remove dust and glare**.
- **Describe** shows your text and, if different, a **Model proposal** with **Use proposal**. Only Save
  saves. Cancel and errors never save.
- **Select** mode offers Add to album, Remove from album, New album when the server declares them.
- Albums page: New album, Rename, Edit photos, Delete. Deleting an album never deletes photos.
- People: faces with names. Edit a name in place and press **Save name**. A person opens their photographs.
- Places: pins on a map; the offline map is a country overview. **My location** asks permission and keeps nothing.
- Live Photos downloaded to Photos keep their still and movie paired.
- **Photos mirror** (App settings): copy HMFoto collections into Photos as albums. Off by default for each
  account. Needs full Photos access. Removing a collection removes only the album, never photos. Disabling keeps
  albums. **Sync albums now** retries at once. iOS may ask to confirm album removal.
- Photo date and capture date use the file's date; screenshots no longer sort under their upload day.

## Memes (HMeme)

Sections **Random** and **Memes**. The dice shows another meme on each roll or left swipe. **Make a meme**
draws words on a picture on the phone, then saves a PNG. Saving a template and the white strip stay on the web.

## Trips (HMTrip)

- Sections: Timeline, Map, Documents. Trips are tabs under the header, next trip first; archived trips are
  under the options.
- Timeline: connected cards by day. During a trip it opens at today with the next journey open and its
  boarding pass on the card. Warnings stand in their day with an answer and **Ignore**.
- A card expands to confirmation and documents. Tap a field to edit just that field. Notes are rows in the page.
- Boarding passes are swipeable cards with the scannable code, the original file and Wallet. Wallet appears only
  when iOS supports it.
- Map: numbered pins in day order. Without a network the trip's own map picture shows.
- Documents: originals keep their bytes and names for preview, share and Save to Files. Add a document, import
  files, or **Tell the AI** (text becomes a note, a file becomes a document; the server extracts later).
- Search in the open trip finds bookings, documents and notes while you type.
- Deleting asks for confirmation. A cancelled deletion changes nothing.

## Family tree (HMTree)

- Sections Tree, Map, Timeline. **Living only** (nobody with a death date or older than 110) is an option kept per device.
- **Tools › Trees and families**: create, rename, archive and unarchive trees. There is no delete.
- An account with no tree shows **No tree yet** and **Create a tree**. An empty tree shows **No people yet**.

## Calendar and tasks (HMBI)

- Sections Calendar, Tasks, Review (Review is the web page). Search is at the bottom right, Tools makes an event or task.
- Day, 3 days, Work week and Week are one strip: swipe over days, pinch to change width, pinch in far to open Month,
  out of Month to return. Phones open with 3 days. Today shows only when out of sight.
- Hold an empty place (0.4 s) to add an event, or hold an event to move it. Cancel never saves.
- Month and Year: tap a date for its schedule. Month shows titles and spans. The Year grid scrolls without a read.
- Tasks groups into Overdue, Today, Later and No date. A task due at midnight is overdue only from the next day.
- In the event form, **All day** and **Repeats** are editable. A series says that every repeat goes when deleted.

## Other apps

- **HMNews**: News and Follow. Follow lists threads and rules with forms and what they match now. Feeds and
  Send to apps are web pages. Needs HMNews with Follow support; older ones keep their own page.
- **HMCards**: Cards and Scans. See Scan a card.
- **HMFin**: Accounts and Invest are native; Plan and Papers are web pages. See HMFin.
- **HMArchive**: Folders, Newest, Review. See Archive.
- **HMGames**: its web page fills the screen.
- Native screens sit under the same bars as the web: sections, options, Search and Tools. A page of the app can
  also appear under native bars.

## Scan a card (HMCards)

1. Open HMCards. The camera is in the corner. Photograph a card or choose a photo.
2. Pick the card from up to three matches, or search by name or number.
3. Choose language and variant. The value then shows with its source and date.
4. Add it to a child's collection. With one child it is added without asking.

- The photo is turned upright, limited to 2600 pixels and sent without place or time. Its place goes beside it,
  if the phone knows it. Without permission the scan is sent anyway.
- A refused photo shows the server's reason and offers the camera again.
- Scans are never carried or queued offline. Cards and collections are carried.
- A parent sees every child's tab; a child sees only their own.

## Archive (HMArchive)

- Folders: a folder in a folder is its own page. Options narrow documents, never folders. Every move opens the
  same page of folders: no path is typed.
- Review asks one card at a time: the likely folder with one tap, another folder, read again, or a new folder.
- Moves, new folders and answers go straight to the server, never through a queue. Offline, opened folders are
  readable without their tools and Review says it waits.
- Select several documents to move or delete; send one to another app. Search finds folders, names, senders and text.

## HMFin

- The range stands under the name. Options set it: ten ready ranges, or From and To (at most 30 years).
  Swipe sideways on the name to move by its own length.
- Chips choose accounts. They are kept for you by HMFin and shared with the web.
- Tap or slide on a chart for a line and a box; In and Out open those bookings. Bars per month up to 24 months,
  per quarter up to 60, per year beyond.
- Amounts keep the source currency and use European separators. Charts draw euro lines only. Invest can stay flat until a newer price is recorded.
- Figures are live. Carried months, watched notes and documents can open offline.
- Needs HMFin with the new figure routes; older ones keep the lists they serve. Plan, Taxes, Search and document
  review stay on the web.

## Scan a document

The Scan shortcut captures a PDF. Review chooses the destination app and the file name (Invoice, Receipt,
Statement suggestions, or a dated Scan). **Add** copies it to the durable upload queue. Cancel sends nothing.

## Advanced mode and diagnostics

**App settings** has an advanced mode for a test period. It records a trace (timings, network, headers, metrics),
MetricKit reports and a one-file diagnostic report. Share the report or send it to HMC. **Take back** undoes the
last N photo uploads on HMC and forgets them so album sync sends them again.

## Limits

- Settings and administration are web pages, not native.
- Photo sending works in the foreground or in windows iOS grants; there is no promise of background timing.
- Offline copies never hold live AI results, weather feeds or street-level maps.
- HMFoto's merge, hide and not-in-photo person controls are not offered.
- Passkeys are added in Safari, not in the app.
- Behaviour on a real phone has to be checked by a person; the repo's automated checks use a simulator.
