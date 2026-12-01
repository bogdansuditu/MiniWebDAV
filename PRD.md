# MiniWebDAV — Product Requirements Document

**Version:** 1.0
**Date:** 2026-11-26
**Platform:** macOS 26 (Tahoe) and later
**Tech:** Swift 6, SwiftUI, Network.framework

---

## 1. Summary

MiniWebDAV is a tiny menu bar app that shares one folder from your Mac over WebDAV on the local network. You pick a folder, set a username and password, and press Start. Phones, tablets and other computers on the same network can then connect to `http://<mac-ip>:<port>/` with any WebDAV client, such as Files on iOS, Finder, Windows Explorer or Infuse.

## 2. Goals

- Share a single folder over WebDAV with as little setup as possible.
- Live only in the menu bar, with no Dock icon.
- Provide one small settings window that follows the macOS 26 Liquid Glass design language.
- Keep the implementation small and dependency-free.

## 3. Non-Goals

- HTTPS/TLS. The app serves plain HTTP only, because it is meant for trusted local networks.
- Multiple shared folders or multiple user accounts.
- Internet exposure, NAT traversal or UPnP.
- Full WebDAV class 2 compliance. LOCK/UNLOCK support is a stub (see §6.3).
- Bandwidth limits, logs UI, access history.
- Sandboxed App Store distribution in v1 (optional later, see §9).

## 4. User Stories

1. As a user, I click the menu bar icon and see whether the server is running.
2. As a user, I choose the folder to share using a standard folder picker.
3. As a user, I set a username and password that clients must use.
4. As a user, I start or stop the server with one control.
5. As a user, I see the address to type on my other device, and I can copy it.
6. As a user, my settings are remembered after I quit and relaunch the app.

## 5. User Experience

### 5.1 Menu Bar Item

- Uses `MenuBarExtra` with `.menuBarExtraStyle(.window)`, so clicking the icon opens a popover-style glass window directly.
- Icon is an SF Symbol: `externaldrive.connected.to.line.below` while running, and the same symbol with reduced opacity (or `externaldrive`) while stopped.
- `LSUIElement = YES` in Info.plist, so the app has no Dock icon and no main menu.

### 5.2 Window Layout (about 320 pt wide)

```
┌──────────────────────────────────────┐
│  MiniWebDAV                 ● Running │  header + status pill
├──────────────────────────────────────┤
│  Folder                              │
│  [📁 ~/Shared/Media        ] [Choose…]│
│                                      │
│  Username   [ alice              ]   │
│  Password   [ ••••••••           ]   │
│  Port       [ 8080 ]                 │
├──────────────────────────────────────┤
│  http://192.168.1.23:8080/   [Copy]  │  shown only when running
├──────────────────────────────────────┤
│  [        Start Server        ]      │  prominent glass button
│                              Quit    │
└──────────────────────────────────────┘
```

### 5.3 Liquid Glass Guidelines

- Rely on the system: the `MenuBarExtra` window already gets the Liquid Glass material, so do not add custom opaque backgrounds.
- Group controls in a `Form` with `.formStyle(.grouped)`, or in plain `VStack` sections. Do not nest glass inside glass.
- Primary action: `Button` with `.buttonStyle(.glassProminent)`, tinted (`.tint(.green)` to start, `.tint(.red)` to stop).
- Secondary actions (Choose…, Copy, Quit): `.buttonStyle(.glass)` or the default bordered style.
- Status pill: a small `Label` with `.glassEffect(.regular.tint(...), in: .capsule)`.
- Use SF Symbols, system fonts, and standard spacing. Support light and dark mode, Reduce Transparency and Increase Contrast automatically by using only system materials and colors.
- Disable the folder, username, password and port fields while the server is running.

### 5.4 Validation and States

| State     | Behavior |
|-----------|----------|
| No folder | Start is disabled; hint text says "Choose a folder to share". |
| Empty username or password | Start is disabled. |
| Port in use / bind fails | Show an inline error below the fields; the server stays stopped. |
| Folder deleted or moved while running | Requests return 404/409; the UI shows a warning on the next refresh. |
| Running   | Status pill is green, the URL row is visible, and the button changes to "Stop Server". |

## 6. Functional Requirements

### 6.1 Settings and Persistence

- **Folder:** chosen with `NSOpenPanel` (`canChooseDirectories = true`, `canChooseFiles = false`). Store the path, or a security-scoped bookmark if sandboxed, in `UserDefaults`.
- **Username:** stored in `UserDefaults`.
- **Password:** stored in the Keychain (`kSecClassGenericPassword`, service `MiniWebDAV`).
- **Port:** default `8080`, range 1024–65535, stored in `UserDefaults`.
- **Auto-start:** optional toggle "Start server on launch" (default off).

### 6.2 Networking

- Listen on all interfaces (IPv4 and IPv6) with `NWListener` over TCP.
- Plain HTTP/1.1, keep-alive supported, `Content-Length` and chunked request bodies supported.
- Advertise the service over Bonjour (`_webdav._tcp`) through `NWListener.service`, so clients that browse can find it. This is a nice-to-have.
- Show the primary IPv4 LAN address in the UI, found with `getifaddrs` (prefer `en0`/`en1`).
- The first time the app listens, macOS shows a Local Network / firewall prompt; this is expected.

### 6.3 WebDAV Methods (class 1, plus a class 2 stub)

| Method    | Behavior |
|-----------|----------|
| `OPTIONS` | `200`, `DAV: 1, 2`, `Allow:` list, `MS-Author-Via: DAV`. |
| `PROPFIND`| Depth `0` and `1` (treat `infinity` as `1`). Returns a `207 Multi-Status` with `displayname`, `resourcetype`, `getcontentlength`, `getlastmodified`, `creationdate`, `getcontenttype`, `getetag`. The request body may be ignored, so the server always returns this set ("allprop"). |
| `GET` / `HEAD` | Streams the file with `Content-Type`, `Content-Length`, `ETag`, `Last-Modified`. Supports a single `Range` (`206`). On a directory, returns `405` (no HTML listing), so the share is browsable only from WebDAV clients, not a web browser. |
| `PUT`     | Writes the file by streaming to a temp file, then moving it into place atomically. Returns `201` when created and `204` when overwritten. Returns `409` if the parent is missing. |
| `DELETE`  | Removes the file or the whole directory tree. Returns `204`. |
| `MKCOL`   | Creates a directory. Returns `201`, or `405` if it exists, or `409` if the parent is missing. |
| `COPY` / `MOVE` | Uses the `Destination` header (an absolute URL or a path) and the `Overwrite` header (`T` by default). Returns `201` or `204`, or `412` if overwrite is not allowed. |
| `LOCK` / `UNLOCK` | Fake locks: `LOCK` returns `200` with a generated `opaquelocktoken` and `UNLOCK` returns `204`. This is required for macOS Finder and Windows to mount the share read/write. |
| `PROPPATCH` | Returns `207` with every property marked `200 OK`, but changes nothing. This keeps Finder happy. |

### 6.4 Authentication

- HTTP Basic auth is required on every request except `OPTIONS`. `OPTIONS` stays open because some clients probe it without credentials.
- Respond `401` with `WWW-Authenticate: Basic realm="MiniWebDAV"`.
- Compare credentials in constant time.
- The UI clearly states that the connection is not encrypted (a small footnote: "Unencrypted HTTP — use on trusted networks only").

> Note for Windows clients: Windows rejects Basic auth over HTTP unless the registry value `BasicAuthLevel = 2` is set. Document this in the README; do not implement Digest in v1.

### 6.5 Path Safety

- Percent-decode the request path, normalize it, and resolve it against the root with `URL.standardizedFileURL.resolvingSymlinksInPath()`.
- Reject any path that resolves outside the shared root with `403`.
- Hide nothing by default, but skip `.DS_Store` in PROPFIND results (a nice-to-have).

## 7. Architecture

```
MiniWebDAVApp (SwiftUI @main)
 └─ MenuBarExtra(.window)
     └─ ContentView ──observes──▶ ServerController (@Observable, @MainActor)
                                    ├─ Settings (UserDefaults + Keychain)
                                    └─ WebDAVServer (actor)
                                         ├─ NWListener → HTTPConnection (per NWConnection)
                                         │     └─ HTTPParser (request line, headers, body stream)
                                         └─ WebDAVHandler (method → FileManager ops, XML builder)
```

**Files (target: about 1,000 lines total):**

| File | Responsibility |
|------|----------------|
| `MiniWebDAVApp.swift` | App entry point, `MenuBarExtra`. |
| `ContentView.swift` | The window UI. |
| `ServerController.swift` | UI state, start/stop, validation, IP lookup. |
| `Settings.swift` | Persistence and Keychain helpers. |
| `WebDAVServer.swift` | `NWListener`, connection lifecycle. |
| `HTTP.swift` | Minimal request parser and response writer. |
| `WebDAVHandler.swift` | Method implementations, auth, path resolution. |
| `PropfindXML.swift` | 207 Multi-Status XML generation (built from strings, escaped). |

**No third-party dependencies.** Use Network.framework, Foundation, and SwiftUI only.

## 8. Non-Functional Requirements

- **Performance:** stream files in 64 KB chunks and never load a whole file into memory. Handle at least 4 concurrent clients and multi-GB files.
- **Footprint:** idle memory under 30 MB; no CPU use while idle.
- **Concurrency:** Swift 6 strict concurrency; file I/O stays off the main actor.
- **Reliability:** stopping the server cancels the listener and all connections within 1 second.
- **Localization:** English only for v1; strings live in a String Catalog.

## 9. Distribution and Entitlements

- **v1:** Developer ID–signed, notarized, non-sandboxed app (simplest file access).
- **If sandboxed later:** `com.apple.security.network.server`, `com.apple.security.files.user-selected.read-write`, plus security-scoped bookmarks for the folder.
- Info.plist: `LSUIElement = YES`, `NSLocalNetworkUsageDescription`, `NSBonjourServices = [_webdav._tcp]`.

## 10. Acceptance Criteria

1. The app launches with only a menu bar icon and no Dock icon.
2. Clicking the icon opens the glass window with folder, username, password, port and a Start button.
3. After Start, these clients can browse, download, upload, rename, create folders and delete in the shared folder:
   - iOS/iPadOS Files → "Connect to Server" → `http://<ip>:8080`
   - macOS Finder → ⌘K → `http://<ip>:8080`
   - `curl -u user:pass -X PROPFIND -H "Depth: 1" http://<ip>:8080/` returns 207
   - rclone or Cyberduck
4. Wrong credentials get `401`; a path with `../` cannot reach outside the folder.
5. Stop closes the port; further connections are refused.
6. Settings survive a relaunch, and the password is stored in the Keychain, not in UserDefaults.

## Implementation Status

- Implemented (pending user acceptance per §10): menu bar app, settings window, persistence/Keychain, all §6.3 methods, Basic auth, path safety, Bonjour, streaming.
- Partial: Developer ID signing/notarization not configured (ad-hoc by default).

## 11. Future Ideas (out of scope)

- Optional HTTPS with a self-signed certificate.
- Read-only mode toggle.
- QR code for the URL.
- Launch at login (`SMAppService`).
- Multiple shares and accounts.
