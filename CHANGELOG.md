# Changelog

## 1.75.2

- Scan a card from a Live Photo in the library; before, the app answered that the photo cannot be read.

## 1.75.1

- Release the shared sign-in lock when iOS background time expires. Home reloads on reconnect while active and checks again on return.

## 1.75.0

- A photo of several cards opens a list of all of them, each with its name and price.
- A tap on a card opens its details. Back returns to the list. Needs HMCards 0.09.0.

## 1.74.0

- A scanned card shows its picture, name, set and price without questions. Language and variant are filled in and changed there; **Another card** shows the other matches.
- A card that is not certain is picked with one tap. An HMCards before 0.08.0 still asks for language and variant.
- The facts open from a fold; the link to scan the next card is gone.

## 1.73.5

- Update Simulator attachment checks for Files selection and direct previews.

## 1.73.4

- Apps with offline copies turned off open online again once the server restores access.

## 1.73.3

- The app, extensions and simulator checks use the configured bundle ID.
- The SDK test command explains how to set up a missing HMKit checkout.

## 1.73.2

- First sign-in asks for your household's HMC address.

## 1.73.1

- Build the iOS client, enter a server address and check what remains available offline.

## 1.73.0

- Native action forms show translated labels, hints and choices where the app supplies them.

## 1.72.1

- HMFin amounts and chart readouts use the same European separators as Plan.
- Invest explains why a value chart can stay flat between recorded prices.

## 1.72.0

- The SDK reads localized action labels, help and enum names with English and plain-text fallbacks.

## 1.71.1

- HMeme keeps the updated heart when an online favourite is picked up by sync.
- Simulator checks cover unavailable member counts and stable HMeme controls during online favourites.

## 1.71.0

- `CONTRIBUTING.md` says what anyone can do with the project and how a change gets in.

## 1.70.9

- `AI-DECLARATION.md` says what a human does and what AI does: requirements, development, testing.
- The third-party notices name the world outline.

## 1.70.8

- `THIRD-PARTY.md` lists what comes from others, with its licence.

## 1.70.7

- The title of an HMC page no longer comes back a second time when the page updates itself after 30 seconds.

## 1.70.6

- Web pages inside the app are in the household's language, not the phone's; HMC's Settings no longer shows its title twice.
- The share sheet no longer says Grafana or Vaultwarden could not be checked: neither takes files, so neither is asked.

## 1.70.5

- The family tree layout taken from HMTree is under MIT, as HMTree is now; its files still said AGPL.

## 1.70.1

- The README, user guide, architecture and development notes are rewritten for a reader new to the project.
- Old plans, audits and per-feature notes are folded into those three guides.
