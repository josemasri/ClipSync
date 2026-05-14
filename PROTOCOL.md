# ClipSync Wire Protocol v1

## Transport

- **Discovery:** mDNS / DNS-SD. Service type: `_clipsync._tcp.`. TXT records: `v=1`, `fp=<sha256-fingerprint-hex>`.
- **Connection:** TLS 1.3 over TCP. The Mac generates a self-signed P-256 cert on first launch (kept in Keychain). The Android client pins the cert via the SHA-256 fingerprint obtained at pairing.
- **Framing:** WebSocket (RFC 6455). Path: `/ws`. Path includes no query.

## Pairing payload (QR code)

The Mac generates a QR encoding a `clipsync://` URL:

```
clipsync://pair?host=<ip-or-hostname>&port=<port>&fp=<sha256-hex>&psk=<base64url-32-bytes>&name=<urlencoded-mac-name>
```

- `host` — host advertised over Bonjour (may be a `.local` name; Android resolves it via mDNS).
- `port` — TCP port the WebSocket listener bound to.
- `fp` — SHA-256 fingerprint of the Mac's TLS certificate, lowercase hex, no separators.
- `psk` — 32 random bytes, base64url-encoded (no padding). Shared secret for HMAC.
- `name` — human-readable Mac name (`Host.current().localizedName ?? "Mac"`).

The Android app saves `{host, port, fp, psk, name}` in `EncryptedSharedPreferences`. The Mac persists `{psk, peer-name}` in the Keychain keyed by `bundleId + ".peer"`.

## Handshake

After WebSocket upgrade, the server (Mac) sends as the **first binary frame**:

```json
{ "v": 1, "nonce": "<base64url-16-bytes>", "name": "Jose's MacBook" }
```

The client (Android) computes `mac = HMAC_SHA256(psk, nonce_bytes)` and replies with one binary frame:

```json
{ "v": 1, "mac": "<base64url-32-bytes>", "name": "Pixel 7" }
```

Server verifies `mac` in constant time. On failure: WebSocket close code `4401`, reason `"auth"`. On success: server sends:

```json
{ "v": 1, "ok": true }
```

After that the connection is open for clipboard frames in either direction.

## Clipboard frames

Each clipboard frame is a single WebSocket **binary** message:

```
<json-header-utf8>\n<payload-bytes>
```

The header is a single line of UTF-8 JSON terminated by `\n` (`0x0A`). Everything after the first `\n` is the binary payload.

### Header schema

```json
{
  "id": "<uuid v4>",
  "type": "text" | "image",
  "mime": "text/plain;charset=utf-8" | "image/png",
  "size": <int bytes of payload>,
  "ts": <int ms since epoch, sender clock>,
  "origin": "mac" | "android",
  "hash": "<sha256-hex of payload>"
}
```

- `size` MUST equal payload length. Receiver disconnects on mismatch.
- `hash` lets the receiver detect rebound copies (loop prevention).
- Maximum payload size: **10 MiB**. Larger payloads close the connection with code `4413`.

## Loop prevention

Both sides keep a small in-memory ring (last 8 hashes) of payloads they have **written to their own clipboard from a remote frame**. When the local watcher detects a clipboard change, it computes `sha256` of the new content; if the hash is in the ring, it skips broadcasting.

## Keepalive

Either side may send WebSocket Ping frames every 20 s. A missing Pong for 30 s triggers reconnect with exponential backoff (1s, 2s, 4s, … capped at 30s).

## Close codes

| Code | Meaning                                       |
|------|-----------------------------------------------|
| 1000 | Normal close (user toggled off).              |
| 4401 | Auth failed.                                  |
| 4413 | Payload too large.                            |
| 4400 | Malformed frame.                              |
