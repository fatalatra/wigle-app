# WiGLE Viewer

A small native macOS (SwiftUI + MapKit) viewer for the [WiGLE](https://wigle.net) wardriving database:
search networks on a map, filter by security type, cache results locally.

- Build: `./build.sh` (produces `WiGLE Viewer.app`).
- API credentials: enter your own WiGLE API name/token in the app settings; they are stored in
  `~/Library/Application Support/WiGLE Viewer/config.json` and never committed.
