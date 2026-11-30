# ADR-0002: Bonjour + TCP + TLS-PSK transport, JPEG preview frames

**Status:** accepted (chosen by the project owner) · **Spec:** §11, §12.3, §3.3

## Decision

Instead of QUIC with a Keychain/X.509 identity (swift-certificates/SwiftASN1), SPKI pinning, and H.264 over datagrams:

- **Discovery:** Bonjour `_director._tcp` with `includePeerToPeer = true`. The QR code carries an opaque, rotating
  instance name. No names, tokens or stable IDs are broadcast.
- **Security:** TLS 1.2 PSK (`TLS_PSK_WITH_AES_128_GCM_SHA256`, the pattern from Apple's Network-framework peer-to-peer
  sample). The PSK is HMAC-derived from a secret that changes with the purpose:
  - QR join: the invitation's 32 random bytes (single use; 120 s monotonic host lifetime; rotates on role change/expiry/cancel);
  - remembered partners: a 32-byte pair secret exchanged inside the first session, stored in Keychain (ThisDeviceOnly);
  - resume: a session-scoped 32-byte key delivered in `welcome`.
  Only holders of the secret can complete TLS, so it authenticates both sides. The `hello` additionally presents the
  token, which the host consumes atomically and compares in constant time.
- **Framing:** one TCP connection, 4-byte length + 1-byte kind (control JSON ≤ 64 KiB, preview ≤ 512 KiB, 64 KiB
  resource chunks), handshake-only limits before auth, 5 s auth timeout, two pending unauthenticated connections max.
- **Preview:** 540×720 JPEG (q 0.5) at ≤15 fps, latest-wins (a frame is dropped if the previous one hasn't been handed
  to the network), tagged with media epoch and frame ID. Resources are SHA-256 verified before a durable receipt.
- **Health:** 1 s ping. After 3 s without any bytes the UI shows "Connection slow"; the connection is only
  dropped after 15 s of silence (TCP drop time 20 s), because peer-to-peer Wi-Fi routinely stalls for a few seconds,
  especially while a photo is moving. Reconnect dials the partner's last address and the host's resume port directly
  (sent as `resumeHint`), falling back to Bonjour; backoff 0.3–3 s; "can't reach" surface after 30 s.
- **Transfers:** the review image is sent at capture; the full original only after the Subject keeps the shot. After a
  reconnect the receiver reports bytes received per unfinished asset (`transferProgress`) and the sender continues
  from there instead of starting over.

## Why

The certificate bootstrap and VideoToolbox/datagram pipeline were the hardest and least verifiable parts of the spec.
Both were going to be debugged on two physical phones shortly before a class demo. TLS-PSK keeps encryption and mutual
authentication with no certificate code and no third-party packages.

## Consequences

- Deviates from §11.3 ("the token is not a TLS-PSK") and §12.3 (H.264). JPEG uses more bandwidth (~0.4–0.8 MB/s) and
  TCP adds head-of-line blocking when a photo transfer is in flight. Resource chunks wait for send completion, so
  preview frames interleave.
- TLS 1.2 PSK has no forward secrecy across a leaked pair secret. Pair secrets never leave Keychain or logs.
- Remembered-partner availability uses per-partner listeners whose names are rotating HMACs of the pair secret (10-minute
  buckets, at most 4 partners) instead of authenticated probes. Pair still requires Accept on the other phone.
- ACC-08 (routerless) and ACC-66 (hardware encoder) need re-evaluation on devices. ACC-66 does not apply.
