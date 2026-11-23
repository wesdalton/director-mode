# Director (iOS 27)

Native SwiftUI implementation of **Director Mode**, built from [`../Director-iOS-27-Implementation-Spec.md`](../Director-iOS-27-Implementation-Spec.md).
Two nearby iPhones: the **Photographer** holds the camera; the **Subject** sees the live view, keeps or deletes each shot,
frames the next one, and the Photographer's camera guides them (Step closer → Aim → Rotate) until it matches.

## Requirements

- Xcode 27.0 or newer with the iOS 27 SDK (built and tested with Xcode 27.0 / 27A266a, Swift 6.4; the spec pins 27.2).
- Two physical iPhones on iOS 27 for the real loop. The simulator has no camera; see "Testing without phones".
- Signing: the target uses team `24536YTF5N` and a placeholder bundle ID (`devplaceholder.….Director-Mode`). Set your own
  team and bundle identifier under *Signing & Capabilities* before installing on a device.

## Run it

| Goal | How |
|---|---|
| Real app on two phones | Scheme **Director Mode**. Install on both phones. On one, tap *Start a session*; on the other, *Join a session* and scan the code. |
| Presentation demo (one device or simulator) | Scheme **Director Mode Demo** (passes `-DirectorDemo`). Settings → *Demo states D01–D24* has every entry point. |
| Demo autoplay (for recording) | Add `-DemoStart subject -DemoAutoplay` (or `photographer`) to the demo scheme's arguments. |

Demo mode exists only in **Debug** builds (`DIRECTOR_DEMO` compilation condition) and only turns on with the launch
argument. It uses a separate in-memory history, a separate media folder, a labeled synthetic camera ("SYNTHETIC DEMO
SCENE") and a scripted partner, all driven through the same reducers and session controllers as live mode. Release
builds contain no demo code.

Both phones need Wi-Fi turned on (they don't need to join a network). They connect directly through Bonjour, using
peer-to-peer Wi-Fi when available. If a direct link fails, put both phones on the same Wi-Fi and retry. iOS asks for
Local Network permission the first time you start or join a session.

## Layout

```
Director Mode/
  Director Mode/              ← app target (file-system synchronized; new files join automatically)
    App/                      composition root (AppModel), RootView, tabs
    Domain/                   pure Swift: IDs, geometry, guidance reducer, session authority, wire protocol, export
    DesignSystem/             tokens (colors/type/spacing), Inter registration, Lucide icons, shared components
    Services/                 Camera (AVFoundation/Vision/CoreMotion), Transport (Network), Persistence (SwiftData,
                              Keychain), Media (MediaVault, PhotoKit, preview renderer)
    Session/                  SessionController (+Photographer, +Subject, +Export)
    Features/                 Home, Pairing, Session (camera/live/review/editor/end), Gallery, History, Settings
    Demo/                     demo-only harness (#if DIRECTOR_DEMO)
    Resources/                Inter fonts, PrivacyInfo.xcprivacy, Localizable.xcstrings
  Config/Info.plist           Bonjour service + launch screen (other keys are build settings)
  Package.swift, Tests/       Swift Testing package for the Domain sources
  Scripts/                    build/test/simulator helpers
  Documentation/              ADRs, validation ledger, asset licenses
```

## Tests and scripts

```bash
swift test                          # 41 domain tests (geometry §13.4 fixture, guidance, authority, protocol, export)
Scripts/build-sim.sh [Release]      # simulator build, prints diagnostics only
Scripts/screens.sh                  # static demo screenshots on the iOS 27 simulator
Scripts/two-sim-smoke.sh            # live transport between two simulators (TLS-PSK, scripted participants)
Scripts/remote.sh "<cmd>"           # from the Linux box: rsync to the build Mac and run <cmd> there
```

`two-sim-smoke.sh` uses Debug-only harness flags (`-AutoStart`, `-JoinURL`, `-SyntheticCamera`, `-LiveAutopilot`,
`-AutoExport`). It runs the real live transport and session code. A synthetic camera stands in for the missing simulator
camera, and the QR URL is passed in directly instead of being scanned.

## What is and isn't verified

See [`Documentation/Validation/acceptance-ledger.md`](Documentation/Validation/acceptance-ledger.md). In short:
the domain tests pass, Debug, Release and device builds compile with no warnings, and the full loop ran between two
simulators over the live transport. Nothing has run on physical iPhones yet. That includes the camera, Vision
tracking accuracy, peer-to-peer Wi-Fi, Photos on device, background/reconnect and performance budgets.

Deliberate deviations from the spec are in [`Documentation/ADRs`](Documentation/ADRs).

## AI attribution

The implementation code in this folder was written with an AI coding assistant (Factory Droid, Claude), working from
the team's specification. Design decisions come from the team's spec, Figma and research documents. Third-party
assets: Inter (SIL OFL 1.1) and Lucide icons (ISC). See [`Documentation/AssetLicenses`](Documentation/AssetLicenses).
