# Code map

| Functionality | File | Used by |
|---|---|---|
| `MiniWebDAVApp` – `MenuBarExtra(.window)`, menu bar icon | `Sources/MiniWebDAV/MiniWebDAVApp.swift` | app entry |
| `ContentView` – window UI (header/pill, fields, URL row, Start/Stop, Quit); `StatusLabelStyle` | `Sources/MiniWebDAV/ContentView.swift` | `MiniWebDAVApp` |
| `ServerController` – settings state, `canStart`, `start()/stop()/toggle()`, `refresh()` (folder warning, address), `chooseFolder()`, `copyAddress()`, `primaryIPv4()` | `Sources/MiniWebDAV/ServerController.swift` | `ContentView`, `MiniWebDAVApp` |
| `Settings` – UserDefaults (folder, username, port, autoStart); `Keychain.loadPassword/savePassword` | `Sources/MiniWebDAV/Settings.swift` | `ServerController` |
| `WebDAVServer` (actor) – `start(port:handler:)`, `stop()`, connection registry; `Once`, `ServerError` | `Sources/MiniWebDAV/WebDAVServer.swift` | `ServerController` |
| `HTTPConnection` – header read, auth gate, `100 Continue`, body pump (length/chunked), `respond`, 64 KB `streamFile`, keep-alive | `Sources/MiniWebDAV/WebDAVServer.swift` | `WebDAVServer` |
| `HTTPRequest` (parse, `keepAlive`, `bodyMode`), `HTTPResponse` (`text`, `xml`, `serializedHead`), `HTTPDate` | `Sources/MiniWebDAV/HTTP.swift` | connection, handler |
| `WebDAVHandler` – `isAuthorized`, `unauthorized`, path `components/resolve/href`, `handle` dispatch, GET/HEAD+Range, PROPFIND, PROPPATCH, `preparePut/finishPut`, DELETE, MKCOL, COPY/MOVE, LOCK; `FileInfo`, `HTTPResponseError` | `Sources/MiniWebDAV/WebDAVHandler.swift` | `HTTPConnection` |
| `PropfindXML` – `escape`, `multistatus`, `proppatchResponse`, `lockResponse`; XML parser delegates | `Sources/MiniWebDAV/PropfindXML.swift` | `WebDAVHandler` |
| Xcode app target and build settings | `MiniWebDAV.xcodeproj` | Xcode, `build-app.sh` |
| Release build to `build/MiniWebDAV.app` | `build-app.sh`, `Resources/Info.plist` | developer |
| String Catalog | `Sources/MiniWebDAV/Localizable.xcstrings` | Xcode localization |
