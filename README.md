# MiniWebDAV

A tiny macOS menu bar app that shares one folder over WebDAV on your local network. Pick a folder, set a username and password, press **Start**, and connect from any WebDAV client.

## Features

- Menu bar only (no Dock icon), with a small Liquid Glass settings window.
- Shares a single folder at `http://<mac-ip>:<port>/`; the address is shown with a Copy button.
- HTTP Basic authentication; the password is stored in the Keychain.
- WebDAV methods: `OPTIONS`, `PROPFIND` (Depth 0/1), `GET`/`HEAD` with byte ranges, `PUT`, `DELETE`, `MKCOL`, `COPY`, `MOVE`, `PROPPATCH` (accepted, no-op) and `LOCK`/`UNLOCK` (stub locks, enough for Finder and Windows to mount read/write).
- Streams files in 64 KB chunks, so multi-GB files work; uploads are written atomically.
- Paths are confined to the shared folder (`../` and outward symlinks get `403`).
- Folders can't be browsed in a web browser (no HTML listing); use a WebDAV client.
- Advertised over Bonjour as `_webdav._tcp`.
- Settings persist across launches; optional "Start server on launch".

## Requirements

- macOS 26 (Tahoe) or later
- Xcode 26 or later to build

## Build

Open `MiniWebDAV.xcodeproj` in Xcode, set your team under **Signing & Capabilities**, and run. The Keychain access group requires a team-signed build.

From the command line:

```bash
./build-app.sh
```

This builds Release with `xcodebuild` and copies the app to `build/MiniWebDAV.app`.

## Usage

1. Click the menu bar icon.
2. Choose a folder, enter a username, password and port (default `8080`, range 1024–65535).
3. Press **Start Server**. Allow the Local Network prompt the first time.
4. Connect from another device:
   - **Finder:** ⌘K → `http://<ip>:8080`
   - **iOS/iPadOS Files:** Browse → ⋯ → Connect to Server → `http://<ip>:8080`
   - **curl:** `curl -u user:pass -X PROPFIND -H "Depth: 1" http://<ip>:8080/`
   - rclone, Cyberduck, Infuse or any other WebDAV client

### Windows

Windows refuses Basic auth over plain HTTP by default. Set this registry value and restart the WebClient service:

```
HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\WebClient\Parameters
BasicAuthLevel (DWORD) = 2
```

## Security

The server speaks **unencrypted HTTP**: the password and files cross the network in clear text. Use it only on trusted local networks and never expose the port to the internet.

## Project layout

See [map.md](map.md) for a code index, [details.md](details.md) for implementation notes and [PRD.md](PRD.md) for product requirements.

## License

Not yet specified.
