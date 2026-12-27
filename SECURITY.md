# Security

## Reporting a problem

Please do not write the details of a security problem in a public issue, because others could use them before it is fixed. Open an [issue](https://github.com/shivambhotika/dowse/issues) that says only that you found one, and ask for a private way to send the details.

Never send real private files, passwords or keys. Made-up examples are enough.

## Which versions get fixes

Only the newest version of each app. Downloads are at https://dowse-mac.vercel.app.

## What matters most

- Anything that lets someone read files through the phone server without a connected phone.
- Anything that shows private papers, passwords or keys to an AI app that was not allowed to see them.
- Anything that moves or removes files without the undo history.
- Any network connection that skips the switch or the list in Settings.

## How Dowse is protected

The Mac app is signed and checked by Apple. Phones connect over HTTPS and check the Mac's own certificate, using a code that works once and ends after five minutes. All network use in the Mac app goes through one gate (`Engine/NetworkGate`), and all file changes through one history (`Engine/Ledger`). Automatic tests check that no code goes around them.
