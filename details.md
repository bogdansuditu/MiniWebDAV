# Implementation details

## Build
- `MiniWebDAV.xcodeproj`: one macOS app target (macOS 26, Swift 6, strict concurrency complete, hardened runtime, not sandboxed). `Sources/MiniWebDAV` is a synchronized folder, so new files there join the target automatically.
- Info.plist is merged: `GENERATE_INFOPLIST_FILE = YES` plus `INFOPLIST_FILE = Resources/Info.plist`. Static keys (LSUIElement, local-network text, `_webdav._tcp`) live in the file; values set in the target's Info/General UI (`INFOPLIST_KEY_*`, e.g. category, display name) are merged in. With generation off, those UI values are silently ignored.
- Signing: automatic with the team set in Signing & Capabilities. Do not set `CODE_SIGN_IDENTITY = -`; it forces ad-hoc signing and archives fail with "No Team Found in Archive".
- `./build-app.sh` runs `xcodebuild` Release and copies the app to `build/MiniWebDAV.app` (signs with the project team; `SIGN_IDENTITY` overrides the identity).
- `Sources/MiniWebDAV/Localizable.xcstrings` is the String Catalog; Xcode fills it from `Text`/`Button` literals when building in the IDE.

## Architecture
- `ServerController` (@MainActor) → `WebDAVServer` actor → one `HTTPConnection` per `NWConnection`, each with its own serial queue; all file I/O and `WebDAVHandler` calls run on that queue.
- Listener start awaits `.ready`; `.failed`/`.waiting` (e.g. port in use) throws and cancels, shown inline as the error.
- Request bodies: PUT streams to a hidden `.miniwebdav-<uuid>` temp file in the destination directory (same volume) then `replaceItemAt`/`moveItem`; other bodies are buffered up to 8 MB (413 beyond). Temp files and `.DS_Store` are hidden from listings.
- A 401 or early PUT failure on a request with a body closes the connection instead of draining the body.

## Pitfalls
- Path safety: `..` above the root is rejected while parsing components; result is then resolved with `resolvingSymlinksInPath()` (parent-only for non-existent leaves, because that API doesn't resolve missing paths) and must stay under the equally resolved root (handles `/private` prefix differences).
- Locks are fake; LOCK refresh reuses the token from the `If` header.
- Keychain: uses the data protection keychain (`kSecUseDataProtectionKeychain`) with access group `$(AppIdentifierPrefix)eu.bskube.MiniWebDAV` from `Resources/MiniWebDAV.entitlements` (needs a team + provisioning profile; `build-app.sh` passes `-allowProvisioningUpdates`). The legacy file-based keychain ties items to each build's signature and prompts whenever Debug/Developer ID/ad-hoc builds differ. Without the entitlement, calls fail with -34018.
- Folder picker: `NSOpenPanel` cannot run modally from the MenuBarExtra window (the window closes on focus loss and dismisses the panel). `chooseFolder()` closes the window, then shows a floating panel with `begin`.

## UI system and interaction contract
- Window 320 pt, 16 pt padding, 14 pt section spacing; no custom backgrounds (system MenuBarExtra glass).
- Primary: `.glassProminent`, green Start / red Stop, `.controlSize(.large)`. Secondary (Choose…, Copy, Quit): `.glass`.
- Status pill: `Label` + `.glassEffect(.regular.tint(...), in: .capsule)`.
- Fields disabled while running or busy.

## Remaining limitations
- Folder deletion while running is detected only when the window opens.
