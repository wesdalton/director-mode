# ADR-0001: Module folders inside the app target instead of a local package

**Status:** accepted · **Spec:** §9.1

The spec suggests a local `DirectorKit` Swift package. The existing Xcode project uses a file-system-synchronized group,
and wiring a local package into `project.pbxproj` by hand was risky. We use one target with module-like folders instead
(`Domain/`, `Services/`, `Session/`, `Features/`, `DesignSystem/`, `Demo/`).

Boundaries are kept by convention:
- `Domain/` imports only Foundation. `Package.swift` compiles exactly that folder as `DirectorDomain` with Swift 6
  language mode, so any platform import there breaks `swift test`.
- Features talk to `SessionController`/`AppModel`, never to AVFoundation/Network directly.
- Project defaults: Swift 6, strict concurrency complete, **nonisolated** default actor isolation (the template's
  MainActor default was removed so camera/network work is not accidentally main-isolated); UI stores are `@MainActor`.

Revisit if the project gains a second app target or extension.
