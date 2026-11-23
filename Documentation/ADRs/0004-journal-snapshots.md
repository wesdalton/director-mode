# ADR-0004: Session journal stored as committed snapshots

**Status:** accepted · **Spec:** §10.2–10.5

Each committed event updates one `SessionRecordModel` row (SwiftData, `@ModelActor`, versioned schema V1) with the
encoded `SessionState` and its `lastSequence`, instead of a row per event. The authority keeps its event log in memory
for replay during a session. After a reconnect with a gap, the Subject receives a snapshot. Media bytes live in
`MediaVault` files (excluded from backup, file protection, atomic temp-then-rename, SHA-256 verified). Keychain holds
identity, pair secrets and resume keys.

Not implemented: cross-relaunch session resume ("Resume session with {name}?"). On relaunch, any active session is
marked *ended on this phone* and stays in History. Reconciling that local end with the partner later (ACC-60) is also
not implemented.
