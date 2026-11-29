# Cipherbook Browser Extension

Manifest V3 autofill extension for the self-hosted Cipherbook VPS protocol.

## Build

```powershell
npm install
npm run typecheck
npm test
npm run build
```

The loadable extension is written to `dist/`.

## Load locally

1. Open `chrome://extensions` or `edge://extensions`.
2. Enable developer mode.
3. Choose **Load unpacked**.
4. Select this directory's `dist/` folder.

## Pair

1. Unlock Cipherbook on Windows or Android.
2. Create a one-time VPS pairing code.
3. Open the extension settings page.
4. Enter the HTTPS VPS URL, pairing code, and sync master password.
5. Confirm the browser host-permission prompt.

The extension pairs as a `vault:read` device. It never uploads a vault revision.

Candidate matching uses the exact page origin, including the port. A login saved for
`https://example.com` is not offered on a different subdomain or scheme.

## Security notes

- No remote JavaScript is loaded.
- Plaintext vault data and `syncDEK` stay in `chrome.storage.session`.
- The persisted device token is wrapped by the VPS-derived `syncKEK`.
- Fast unlock uses a local Passkey PRF result and degrades to the master password.
- Filling always requires selecting a credential and never submits a form automatically.

See [`../docs/browser-extension.md`](../docs/browser-extension.md) for the full boundary.
