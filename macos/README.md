# MyFLAC for Mac

A small native Mac app (Swift, AppKit + WKWebView) around the web app at https://soiwibu.github.io/music/.
The music part is the web app itself, so web changes reach the Mac app on its next reload, with no new build.

Native parts:
- **Sign-in** (`Sources/Auth.swift`): Google refuses its sign-in page inside app web views. Navigations to
  `accounts.google.com/o/oauth2` are caught; the app signs in with `ASWebAuthenticationSession` + PKCE (iOS-type OAuth
  client, id in `google-client-id.txt`), keeps the refresh key in `~/Library/Application Support/MyFLAC/google.json`
  (0600) and gives the page `#access_token=…&state=…` like Google's page would. Quiet renewals (`prompt=none`) use the key.
- **Window**: closing it hides it (music plays on); Dock icon brings it back; ⌘Q quits.
- **Updates** (`Sources/Updater.swift`): reads `latest.json` from the `mac-latest` release (on open, every 6 h, on
  activation after 30 min), asks, downloads `MyFLAC.zip`, checks size + sha256, swaps the app in place, reopens.

Build: `.github/workflows/macos.yml` on a GitHub macOS runner (`build.sh`), then `ci/test.sh` (self test incl. a real
self-update). Pushes to `main` that touch `macos/` publish `MyFLAC.dmg`, `MyFLAC.zip` and `latest.json` to `mac-latest`;
put the update notes (Vietnamese, shown to the user) in `release-notes.txt`.
No paid Apple signature: ad-hoc signed, so the first opening needs System Settings → Privacy & Security → Open Anyway.
