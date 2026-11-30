# Director

Director helps two people take photos together on two nearby iPhones. The **Photographer** holds the camera. The
**Subject** sees that camera live on their own phone, keeps or deletes each shot, and drags a frame over the last photo to
show the next shot they want. The Photographer's camera then guides them, one cue at a time (Step closer → Aim → Rotate),
until the shot matches, and the Photographer takes it. No server and no internet: the phones talk to each other directly.

Built for CIS 4120 (Assignment 5, final project) as a native SwiftUI app.

## Requirements

- Xcode 27 (built with Xcode 27.0, Swift 6.4) and an iPhone on iOS 26.5 or later.
- Two physical iPhones for the real loop. The simulator has no camera; see *Testing without phones* below.
- Signing: the project uses the team's Apple developer team and bundle ID `com.wesleydalton.DirectorMode`. To build on
  your own devices, pick your team and a unique bundle identifier under *Signing & Capabilities*.

## Run it

| Goal | How |
|---|---|
| Real app on two phones | Scheme **Director Mode**. Install on both phones. On one, tap *Start a session* and pick a role; on the other, *Join a session* and scan the code. |
| Presentation demo (one device or simulator) | Scheme **Director Mode Demo** (passes `-DirectorDemo`). Settings → *Demo states D01–D24* has every entry point. |
| Demo autoplay (for recording) | Add `-DemoStart subject -DemoAutoplay` (or `photographer`) to the demo scheme's arguments. |
| Pose readout over the camera | Add `-PoseDebug` to the scheme's arguments (Debug builds). |

Demo mode exists only in **Debug** builds (`DIRECTOR_DEMO` compilation condition) and only turns on with the launch
argument. It uses a separate in-memory history and media folder, a labeled synthetic camera ("SYNTHETIC DEMO SCENE") and a
scripted partner, all driven through the same session code as live mode. Release builds contain no demo code.

Both phones need Wi-Fi turned on (they don't need to join a network). They connect directly using Bonjour and Apple's
peer-to-peer Wi-Fi. For the most reliable link, put both phones on the same Wi-Fi network. iOS asks for Local Network
permission the first time you start or join a session.

## How it works

```
┌─────────────── each iPhone (same app; role chosen per session) ───────────────┐
│ SwiftUI screens (Features/)                                                   │
│   Home · Start/Join (QR) · Camera / Live view · Review · Frame editor ·       │
│   Gallery · History · Settings                                                │
│        │                                                                      │
│ AppModel (navigation, pairing)   SessionController (one per session)          │
│        │                               │                                      │
│ Domain/ (pure Swift, unit-tested)      │ Services/                            │
│   SessionAuthority – event log         │   Camera: AVFoundation capture, QR,  │
│   FrameGeometry, FramePlan             │           Vision pose, CoreMotion    │
│   GuidanceReducer, SubjectTracking     │   Transport: Bonjour + TCP + TLS-PSK │
│   WireProtocol, Invitation, Export     │   Media: files + hashing, preview    │
│                                        │   Persistence: SwiftData, Keychain   │
└───────────────────────────────────────────────────────────────────────────────┘
          ▲  one encrypted connection over Wi-Fi / peer-to-peer Wi-Fi  ▲
          └─────── control messages · live JPEG preview · photos ──────┘
```

- **One source of truth.** The Photographer's phone owns the session state: every event (shot captured, kept, deleted,
  instruction accepted, ended) gets a sequence number and is replicated to the Subject, which sends commands back. Both
  phones therefore always agree on counts and decisions, including after a reconnect.
- **Pairing.** One phone shows a QR code containing a one-time random secret; the other scans it and connects with TLS 1.2
  using that secret as a pre-shared key, so only the phone that scanned can connect.
- **Finding the person.** Vision body-pose detection finds the shoulders. Their midpoint says *where* the person is, their
  width says *how big* they look. The phone's tilt comes from CoreMotion.
- **The frame.** The Subject's box is stored as a centre, scale and rotation relative to the photo. On the live camera the
  app applies the same shift, scale and rotation the person has undergone since that photo, so the box moves and grows
  with the person. When the box fills the camera view (size within 3 %, position within 2 %, tilt within 1°, held for half
  a second) the cue turns green. Losing the person removes green immediately.
- **Photos.** A smaller review image is sent first; the full original follows once the Subject keeps the shot. Kept photos
  can be saved to Photos on both phones; "Saved to both phones" only appears after each phone confirms its own save.

### Frameworks (all Apple, no third-party code)

| Framework | Used for |
|---|---|
| SwiftUI, Observation | All UI; observable app and session state |
| AVFoundation | Camera session, still capture, video frames, QR scanning |
| Vision | Human body-pose detection for tracking and Auto-frame |
| CoreMotion | Phone tilt for the Rotate cue |
| Network | Bonjour discovery, TCP + TLS-PSK, peer-to-peer Wi-Fi |
| Security, CryptoKit | Keychain secrets, random keys, HMAC, SHA-256 file checks |
| SwiftData | Local session history and save records |
| Photos | Add-only saving to the photo library |
| CoreImage, ImageIO | QR generation, JPEG encoding, downsampled decoding |
| UIKit (small bridges) | Camera preview layer, share sheet, idle timer |
| Swift Testing | Unit tests for the domain code |

Assets: Inter font (SIL Open Font License 1.1) and Lucide icons (ISC). See [`Documentation/AssetLicenses`](Documentation/AssetLicenses).

## Layout

```
Director Mode/                ← app target (file-system synchronized; new files join automatically)
  App/                        composition root (AppModel), RootView, tabs
  Domain/                     pure Swift: geometry, guidance, session authority, wire protocol, export
  DesignSystem/               colors, type, spacing, icons, shared components
  Services/                   Camera, Transport, Persistence, Media
  Session/                    SessionController (+Photographer, +Subject, +Export)
  Features/                   Home, Pairing, Session, Gallery, History, Settings
  Demo/                       demo-only harness (#if DIRECTOR_DEMO)
  Resources/                  fonts, privacy manifest, string catalog
Config/Info.plist             Bonjour service + launch screen (other keys are build settings)
Package.swift, Tests/         Swift Testing package for the Domain sources
Scripts/                      build/test/simulator helpers
Documentation/                design decisions (ADRs), validation notes, asset licenses
```

## Tests and scripts

```bash
swift test                          # 60 domain tests (framing math, guidance, session state, protocol, trust checks)
Scripts/build-sim.sh [Release]      # simulator build, prints diagnostics only
Scripts/screens.sh                  # demo screenshots on the simulator
Scripts/two-sim-smoke.sh            # full loop between two simulators over the real network code
Scripts/remote.sh "<cmd>"           # DIRECTOR_MAC=user@host: sync to a build Mac and run <cmd> there
```

`two-sim-smoke.sh` uses Debug-only harness flags (`-AutoStart`, `-JoinURL`, `-SyntheticCamera`, `-LiveAutopilot`,
`-AutoExport`). A synthetic camera stands in for the simulator's missing camera and the QR link is passed in directly.
`BACKGROUND_AT=<step>` also sends the Subject app to the background mid-session.

## Status and known limits

- Debug, Release and device builds compile with no warnings; the 60 domain tests pass; the full loop (including
  backgrounding and reconnect) passes between two simulators. Real-phone testing is ongoing.
- The cue tolerances come from the spec and still need tuning on real phones. Distance is estimated from shoulder width,
  so turning sideways can confuse it. A force-closed session can't be resumed; it is kept in History.
- Design decisions and deliberate deviations from the team's spec: [`Documentation/ADRs`](Documentation/ADRs).
  Review rounds and acceptance status: [`Documentation/Validation`](Documentation/Validation).

## AI attribution

The implementation code was written with an AI coding assistant (Factory Droid, Claude), working from the team's
specification, Figma designs and research. Design decisions come from the team. Third-party assets are listed in
[`Documentation/AssetLicenses`](Documentation/AssetLicenses).
