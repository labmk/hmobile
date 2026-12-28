# HMC for iPhone and iPad

This is the phone app for [HMC](https://github.com/labmk/HMC). HMC is a control panel for a small home
server that installs, updates and backs up apps like photos, trips, a calendar or a family tree.
This app puts all of those apps in one place on your iPhone or iPad, and sends your photos and files to your server.

Your data stays on your own server. The app talks only to the HMC address you type in. This repository is the
app's source. The app is called **HMC** on the phone; the project is named hmobile.

## What you get

- One sign-in for every app on your HMC: username and passphrase, or a passkey.
- Home with a tile for each app, your own order, a default app and count badges.
- Native screens for photos, trips, family tree, calendar, news, cards, finances and archive. Other apps open
  as their web page inside the app.
- Photo and file upload to your server, by share sheet or from chosen albums, with a visible queue and receipts.
- Free up space: remove photos from the phone that the server already holds.
- Offline use for trips, family trees and other apps that support it, with changes sent later.
- Push messages for an administrator when something needs attention.
- English, German and Russian, following your household's language.

## Install

You need an HMC server first. In HMC you can add apps from its **App Store**; the phone app talks to that server.
The app is not on the App Store. Today you build it yourself:

1. On a Mac, install Xcode (iOS 17 SDK or newer).
2. Clone this repository: `git clone https://github.com/labmk/hmobile.git`
3. Copy `App/Config/Local.xcconfig.example` to `App/Config/Local.xcconfig`. Fill in your Apple team id and a
   bundle id your team can register.
4. Open `App/HMobile.xcodeproj` in Xcode, choose the `HMobile` scheme and your phone, and press Run.
5. Open the app, type your HMC address, your username and passphrase.

The commands for the simulator, a phone and TestFlight are in [Developing the app](docs/development.md).
A free Apple account cannot sign for push messages. The first screen offers a public demo server if you have none.

## Limits

- It is a client: with no HMC server it has nothing to show.
- Settings and administration open HMC's own web pages. They are not native screens.
- Upload timing is up to iOS: it gives background time only at moments of its own.
- Offline copies never hold live results such as AI answers, weather or street-level maps.
- There is no Android build here: see [hmdroid](https://github.com/labmk/hmdroid).
- Behaviour on a real phone is checked by hand. The repository's automated checks use the simulator.

## Documentation

- [Using the app](docs/user.md)
- [How it is built](docs/architecture.md)
- [Developing it](docs/development.md)
- [Changes](CHANGELOG.md)
- [Security](SECURITY.md) and [contributing](CONTRIBUTING.md)

## Licence

MIT, see [LICENSE](LICENSE). Others' work: [third-party notices](THIRD-PARTY.md).

Made with AI, directed by a human: [AI declaration](AI-DECLARATION.md).
