# HMC for iPhone and iPad

**Use your [HMC](https://github.com/labmk/HMC) apps on iPhone and iPad.**

Browse photos, scan documents and upload files to your home server. You can read saved trips
and family trees offline. Supported edits sync when you reconnect. Large originals and live
services may require a connection.

**Available as source code.** You need a Mac and Xcode to build the app. It is not available
in Apple’s App Store. Enter your own HMC server address on the sign-in screen. The default
address in this checkout is a placeholder.

## Everyday tasks

- One sign-in for every app on your HMC: username and passphrase, or a passkey.
- Home with a tile for each app, your own order, a default app and count badges.
- Native screens for photos, trips, family tree, calendar, news, cards, finances and archive. Other apps open
  as their web page inside the app.
- Photo and file upload to your server, by share sheet or from chosen albums, with a visible queue and receipts.
- Free up space: remove photos from the phone that the server already holds.
- Offline use for trips, family trees and other apps that support it, with changes sent later.
- Push messages for an administrator when something needs attention.
- English, German and Russian, following your household's language.

## Build from source

1. On a Mac, install Xcode (iOS 17 SDK or newer).
2. Clone this repository: `git clone https://github.com/labmk/hmobile.git`
3. Copy `App/Config/Local.xcconfig.example` to `App/Config/Local.xcconfig`. Fill in your Apple team id and a
   bundle id your team can register.
4. Open `App/HMobile.xcodeproj` in Xcode, choose the `HMobile` scheme and your phone, and press Run.
5. Open the app, type your HMC address, your username and passphrase.

The commands for the simulator, a phone and TestFlight are in [Developing the app](docs/development.md).
A free Apple account cannot sign for push messages.

## Limits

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
