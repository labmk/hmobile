# Security

## Report a problem

Use GitHub's private **Report a vulnerability** form on the repository's **Security** tab. Do not open a public
issue for a security problem, and do not put tokens or real account data in a report.

## Supported versions

Only the newest version receives fixes. Older ones are not patched.

## What the app protects

- Passphrases are typed once and never stored. The refresh token is kept in the iOS Keychain; the short access
  token stays in memory. Neither is written to logs, traces or the diagnostic report.
- The web view receives only the short-lived access cookie, never the refresh token, and only for HMC's own origin.
  Links to other sites open in Safari.
- Server addresses without a scheme use HTTPS. Plain `http://` is accepted only when typed, and iOS allows it
  for local-network addresses only.
- Each server and account has its own cache, offline copy and upload queue. Signing out removes that account's
  offline copy. A different account never sees it.
- The app trusts the server's contract and refuses what the contract does not allow. Business rules stay on the server.
- Tokens issued by the server are checked with the contract's Ed25519 rules.

## Accepted limits

- Anyone who unlocks the phone and the app can use a signed-in session.
- Offline copies and queued uploads sit in the app's private storage on the phone.
- A passkey is added on the server's web page in Safari, not in the app.
- The app cannot protect a server that is itself compromised.
