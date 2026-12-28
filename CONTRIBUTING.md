# Contributing

Thanks for helping. Small, focused changes are easiest to review.

## What you can do

- **Use it**: run, change, share and sell it under the [MIT licence](LICENSE). Keep the licence text with it.
- **Report a problem or ask for a feature**: open an issue. Remove names, addresses and keys from logs first.
- **Send a change**: fork the repository and open a pull request. For a larger change open an issue first.
- **Report a security problem**: privately, as [SECURITY.md](SECURITY.md) describes, never in an issue.

Only the maintainers merge. The checks of a first pull request start after a maintainer allows them; a pull
request is merged when they are green and the change fits the project, or closed with the reason. What you
send is published under the same licence.

## A change

1. Branch from `main`. One change per branch and pull request.
2. Run the checks. On a Mac with Xcode and a checkout of hmkit beside this repo, run `scripts/test`.
   `scripts/ci-check main` is what the forge runs on Linux and needs neither.
3. Move `VERSION` (x.yy.z): a fix or improvement moves the last number, a feature the middle one, a technology
   change the first. Add one line to `CHANGELOG.md`.
4. Use invented data only: no real names, addresses, photos or accounts in code, tests, fixtures or screenshots.
5. A new text needs German and Russian in `App/Common/Localizable.xcstrings`. `scripts/language-check` tells you
   what is missing.
6. Update the docs in the same change.

Setup, simulator probes and release steps are in [docs/development.md](docs/development.md). Report a
security problem as described in [SECURITY.md](SECURITY.md), never in a public issue.
