# Acceptance ledger (§18.2)

> Snapshot from the first build (2026-11-23). Later fixes are recorded in [`review-2026-11-29.md`](review-2026-11-29.md)
> and the git history; the test suite has since grown to 60 tests.

Build: Xcode 27.0 (27A266a), Swift 6.4, iOS 27.0 simulator (iPhone 17) on Apple-silicon macOS 27, 2026-11-23.
Evidence levels: **Unit** = `swift test` (41 tests, all pass) · **Sim** = observed in simulator screenshots ·
**2-Sim** = `Scripts/two-sim-smoke.sh` (two simulators, live TLS-PSK transport, synthetic camera, QR URL injected
instead of scanned) · **Impl** = implemented, not yet exercised · **Gap** = not met.
No case has physical-device evidence yet.

| ID | Status | Evidence / note |
|---|---|---|
| ACC-01 | Unit + Sim | name validation tests; onboarding sheet on fresh live install |
| ACC-02 | 2-Sim | Subject host, Photographer joiner; only Photographer has a shutter |
| ACC-03 | Impl | same code path with roles swapped |
| ACC-04 | Unit + Impl | expired/self/malformed parse tests; host rotates token on role change, expiry and cancel |
| ACC-05 | Impl | wrong token cannot complete TLS-PSK; consumed flag rejects a second joiner (ADR-0002) |
| ACC-06 | Impl | remembered-partner listeners/browser + Accept/Decline sheet; not run |
| ACC-07 | 2-Sim (partial) | both simulators on one Mac, no server; real Wi-Fi not tested |
| ACC-08 | Not run | needs two devices without a shared router |
| ACC-09 | Impl | Subject never requests camera except to scan |
| ACC-10 | Impl | camera-denied state with Open Settings/Retry; no fake preview |
| ACC-11 | 2-Sim | Subject reviewed the actual (synthetic-camera) still; both reference one shot ID |
| ACC-12 | Unit | `doubleShutter` |
| ACC-13 | Unit | early capture allowed during guiding; outcome `capturedEarly` |
| ACC-14 | Unit + 2-Sim | decisions committed once; counts agree on both phones (3 kept of 4) |
| ACC-15 | Unit | Undo returns to unreviewed |
| ACC-16 | Unit | Undo rejected after window/no-changes |
| ACC-17 | Unit | clamping, resize keeps opposite corner and 3:4; gestures not automated |
| ACC-18 | Sim | hatched unknown space, no generated pixels; exports are camera originals |
| ACC-19 | Unit | removal tests incl. atomic out-of-bounds rejection |
| ACC-20 | 2-Sim | no-changes path returns the Photographer to ready |
| ACC-21 | Unit | Auto-frame deterministic/no-person/selection; Vision accuracy on real photos not tested |
| ACC-22 | Unit | §13.4 fixture to 1e-5 px |
| ACC-23 | Unit | aim quadrants and roll signs; physical signs on devices not tested |
| ACC-24 | Unit | 1-of-1 rotate-only |
| ACC-25 | Unit | dwell per step, hysteresis, regression to earliest dimension |
| ACC-26 | Unit | stale/lost/unobservable revoke green |
| ACC-27 | 2-Sim | green banner + shutter ring on Tom and "Tom: matched" on Jess |
| ACC-28 | Impl | zoom disabled during guidance with reason |
| ACC-29 | Partial | preview frames dropped by epoch/frame ID; no codec recovery needed with JPEG (ADR-0002) |
| ACC-30 | Unit (idempotency) | reconnect replay implemented; disconnect not exercised |
| ACC-31 | Impl | background pauses camera/stream and revokes green; not run |
| ACC-32 | Impl | temp files cleaned on launch; atomic rename; not fault-injected |
| ACC-33 | Impl | active gallery is a sheet over the unchanged session |
| ACC-34 | Unit | unreviewed excluded with sheet warning |
| ACC-35 | Impl | "End on this phone" records local pending end; reconciliation not implemented (ADR-0004) |
| ACC-36 | Unit + Sim | demo journal 3 kept of 7 |
| ACC-37 | Sim (partial) | detail + filmstrip render; swipes not automated |
| ACC-38 | Impl + 2-Sim | gallery saves all kept; detail saves current photo |
| ACC-39 | 2-Sim | "Saved to both phones" only after receipts from both simulators |
| ACC-40 | Unit (copy) | declined/pending/failed summaries; flows not run |
| ACC-41 | Unit | saved receipts never downgraded; retries only unresolved |
| ACC-42 | Impl | `writing` becomes `uncertain` when reopened from History |
| ACC-43 | Impl | share sheet with temporary copies; not run |
| ACC-44 | Sim (demo) | History from repository; live relaunch not run |
| ACC-45 | Sim (partial) | Settings persist via UserDefaults; behavior effects not exercised |
| ACC-46 | Sim (partial) | largest accessibility size screens checked; VoiceOver not run |
| ACC-47 | Impl | Reduce Motion/Transparency hooks; not run |
| ACC-48 | Not run | |
| ACC-49 | Build | Release build compiles without `DIRECTOR_DEMO` code |
| ACC-50 | Unit | oversized/unknown/handshake-only frames rejected |
| ACC-51 | Not run | 20-minute soak |
| ACC-52 | Partial | unkept pixels purged when the session ends, not at Undo expiry |
| ACC-53 | Unit | stale instruction revision rejected |
| ACC-54 | Impl | exports the stored original file unchanged |
| ACC-55 | Impl | late welcome after Cancel sends `leave` |
| ACC-56 | Impl | Subject's active gallery closes when a review arrives |
| ACC-57 | Unit | remote saved / local failed copy |
| ACC-58 | Unit | in-flight capture excluded at End |
| ACC-59 | Impl | zoom disabled while waiting for the Subject |
| ACC-60 | Gap | old pending-End reconciliation not implemented |
| ACC-61 | Unit | G1/G2/G3 at 5:50/5:52/5:53 PM Oct 31 |
| ACC-62 | Unit | aim-only ignores incidental roll |
| ACC-63 | Unit | scale/rotate removal preserves target anchor |
| ACC-64 | Gap | no background-consistency estimator (ADR-0003) |
| ACC-65 | Impl | not run |
| ACC-66 | N/A | JPEG preview (ADR-0002) |

## Device test plan (next)

1. Two phones, same Wi-Fi: QR pair both directions, the full loop, save to both phones.
2. Wi-Fi on but no shared network: peer-to-peer pairing (ACC-08).
3. Real cues outdoors: verify arrow and rotation signs in every quadrant, and that green only appears when matched.
4. Lock/background during guidance, walk out of range and back (reconnect), deny permissions one at a time.
