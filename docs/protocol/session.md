# PlayStation Remote Play: session startup and stream crypto

Scope: everything after registration. Assumes the client already holds the **regist key** (16 bytes, `ConnectInfo.regist_key`) and the **RP key** (16 bytes, called `morning` in the source). Covers session HTTP request, ctrl connection, stream-connection handshake (BIG, BANG, launch spec, ECDH secp256k1) and the `gkcrypt` stream cipher / MAC. Registration: see `regist.md` (same folder). Takion packet framing, video/audio/FEC, PSN, holepunch and GUI are out of scope.

Items not confirmed on hardware are marked **INFERRED**.

**Verification done while writing this spec.** All seven crypto test cases (ECDH, key stream, en/decrypt, GMAC low/high, GMAC key derivation, GMAC split, GMAC at a key-refresh multiple) were reproduced with an independent Python implementation (HMAC-SHA256, SHA-256, AES-ECB, AES-GCM with 16-byte IV and tag truncated to 4 bytes, secp256k1 ECDH) built only from the formulas in sections 5 and 6. Every vector matched byte for byte. The vectors also show (INFERRED use, observed relation) that the remote ECDH signature equals `HMAC-SHA256(handshake_key, remote_pub_key)`. No test vectors exist for launch-spec encryption, the ctrl HTTP request or the BIG/BANG protobuf bytes.

---------------------------------------------------------------------------

## 0. Constants and targets

| Constant | Value |
|---|---|
| Session HTTP + ctrl TCP port | 9295 |
| Stream connection (Takion) UDP port | 9296 |
| Handshake key size | 16 bytes |
| Nonce / rpcrypt key size | 16 bytes |
| ECDH secret size | 32 bytes |
| gkcrypt block size | 16 |
| GMAC size on wire | 4 bytes |
| GMAC key refresh, key_pos period | 45000 |
| GMAC key refresh, IV offset per index | 44910 |
| Key-stream buffer chunk / default chunks | 0x1000 bytes / 0x40 (256 KiB) |
| Session request/connect timeouts | connect 5000 ms, expect 5000 ms, ctrl start 10000 ms |
| Stream connection expect timeout, heartbeat | 5000 ms, 1000 ms |

Targets: `PS4_UNKNOWN=0`, `PS4_8=800`, `PS4_9=900`, `PS4_10=1000`, `PS5_UNKNOWN=1000000`, `PS5_1=1000100`. `is_ps5(t) = t >= 1000000`. RP-Version strings: PS4_8 "8.0", PS4_9 "9.0", PS4_10 "10.0", PS5_1 "1.0". Initial target: `ps5 ? PS5_1: PS4_10`. The code never maps RP-Version to a console firmware number; "per-firmware" below means per RP-Version/target.

RP application reason codes: REGIST_FAILED `0x80108b09`, INVALID_PSN_ID `0x80108b02`, IN_USE `0x80108b10`, CRASH `0x80108b15`, RP_VERSION `0x80108b11`, UNKNOWN `0x80108bff`.

---------------------------------------------------------------------------

## 1. End-to-end sequence (non-PSN, local network)

```
client                                           console
  | (1) TCP connect:9295 (<=5 s)                  |
  | GET /sie/ps5/rp/sess/init  (RP-Registkey..)    |
  |----------------------------------------------->|
  |<-- 200 + RP-Nonce (b64 16 B)  [RP-Version]  ---|
  | close TCP                                      |
  | rpcrypt: (bright, ambassador) = f(target, nonce, rp_key)
  | sleep 10 ms                                    |
  | (2) TCP connect:9295 (NEW connection, ctrl)   |
  | GET /sie/ps5/rp/sess/ctrl  (RP-Auth.. enc.)    |
  |----------------------------------------------->|
  |<-- 200 + RP-Server-Type (enc) [RP-Prohibit] ---|
  |<== ctrl msgs: [len u32][type u16][0 u16][enc payload] =====>   (stays open)
  |<-- 0x33 SESSION_ID (alnum, 24..78 chars)       |
  |--> post-session-id features (0x36 x2, 0x910..) |
  |<-- 0x04 LOGIN_PIN_REQ -> --> 0x8004 PIN        |     (only if console asks)
  |<-- 0xfe HEARTBEAT_REQ -> --> 0x1fe (empty)     |
  | (3) Network test (MTU/RTT probe, own Takion)  [out of scope; may be skipped]
  | random 16 B handshake_key; new secp256k1 keypair
  | (4) Takion connect UDP:9296 (INIT/COOKIE, out of scope)
  |--> BIG {ver, session_id, enc launch_spec, 0000, ecdh_pub, hmac_sig}
  |<-- BANG {accepted flags, ecdh_pub, ecdh_sig}
  | secret = ECDH.x; gkcrypt local(index 2), remote(index 3)
  |<-- STREAMINFO {resolutions[], audio_header}  (may arrive BEFORE bang is processed)
  |--> STREAMINFOACK, CONTROLLERCONNECTION, STREAMINFO(mic header)
  | CONNECTED; HEARTBEAT every 1 s; video/audio packets flow (gkcrypt MAC + decrypt)
  |--> DISCONNECT "Client Disconnecting" on exit
```

---------------------------------------------------------------------------

## 2. Session HTTP request (`session_thread_request_session`)

### 2.1 Connection

- Host resolved with `getaddrinfo`, IPv4 unless the host string contains `:` (then IPv6). TCP connect to port 9295, 5000 ms connect timeout, non-blocking socket. The addrinfo that connected is remembered and reused for ctrl and the stream connection.
- `Host:` header uses the numeric IP string (`getnameinfo` with `NI_NUMERICHOST`) and port 9295.

### 2.2 Request (byte exact template)

```
GET <path> HTTP/1.1\r\n
Host: <ip>:9295\r\n
User-Agent: remoteplay Windows\r\n
Connection: close\r\n
Content-Length: 0\r\n
RP-Registkey: <regist_key_hex>\r\n
Rp-Version: <rp_version>\r\n
\r\n
```

Note the casing: `RP-Registkey` and `Rp-Version` here (ctrl uses `RP-Version`, section 3).

- `<path>`: PS4_8/PS4_9 -> `/sce/rp/session`; any PS5 target -> `/sie/ps5/rp/sess/init`; otherwise (PS4_10 and PS4_UNKNOWN) -> `/sie/ps4/rp/sess/init`.
- `<regist_key_hex>`: take the 16-byte regist key, cut at the first `0x00` byte, hex-encode the remaining bytes. Hex helper is `format_hex` with `nibble_char`. Quirk: `nibble_char` returns `'a' + v` for v>=0xa, i.e. 'k'..'p' instead of 'a'..'f'. It is latent because the registration code stores the regist key as the hex-decoded `PS4-RegistKey`/`PS5-RegistKey` header, which in practice is ASCII hex characters so all nibbles are < 0xa (INFERRED from observed behaviour, not proven from the code). Rust: use standard lowercase hex; identical for that input.
- `<rp_version>`: section 0.
- Whole request must fit 512 bytes.
- No body, no PSN headers. Over RUDP (PSN) the request is carried differently (out of scope).

### 2.3 Response

- Read until `\r\n\r\n` into a 512-byte buffer; more than 512 header bytes = failure (5000 ms timeout).
- Headers read: `RP-Nonce` (exact-case compare), `RP-Version` (case-insensitive), `RP-Application-Reason` (hex, `strtoul(...,16)`).
- Success = HTTP status 200 **and** `RP-Nonce` present.
- **Nonce handling:** `RP-Nonce` value is standard base64 (with padding) and must decode to **exactly 16 bytes**, else "Nonce invalid" and the session fails. The 16 bytes are stored as `session.nonce` and fed to rpcrypt (section 3). The TCP socket is then closed.
- Failure handling:
  - `RP_VERSION (0x80108b11)` or `UNKNOWN (0x80108bff)` plus an `RP-Version` header different from ours: parse it as a version string (PS5 accepts only "1.0", PS4 accepts "8.0","9.0","10.0"). Server says "5.0" -> treat as PS4_9 ("probably nonsense"). Unknown -> quit reason RP_VERSION_MISMATCH. Result `VERSION_MISMATCH`.
  - `IN_USE`, `CRASH`: map to quit reasons; anything else -> generic failure.
- Retry policy in the session thread: request with the initial target; on VERSION_MISMATCH with a known server target, set `session.target = server_target` and request again; if that again returns VERSION_MISMATCH with a known target, set the target once more and request a third time with `target_out = NULL` (a further mismatch is then fatal). So at most 3 requests; the target used for ctrl and the stream connection is whatever finally succeeded.

---------------------------------------------------------------------------

## 3. rpcrypt: from nonce to keys, and how it is used by session/ctrl

rpcrypt is the AES-CFB layer used for ctrl messages, the ctrl HTTP headers and the launch spec. Registration doc `regist.md` sections 2 and 5.2 already document and give test vectors for `init_auth`; the parts session needs are repeated here.

### 3.1 `init_auth(target, nonce, morning)`

All arithmetic is on `u8` (wrapping). `i` = 0..15.

- PS4_8, PS4_9 (`bright_ambassador_ps4_pre10`):
  - `ambassador[i] = ((nonce[i] - i - 0x27) ^ echo_a[i])`
  - `bright[i] = ((morning[i] - i + 0x34) ^ echo_b[i] ^ nonce[i])`
  - `echo_a`, `echo_b`: fixed 16-byte tables.
- PS4_10 (`bright_ambassador`), `keyA = keys_a_ps4[(nonce[0]>>3)*0x70..]`, `keyB = keys_b_ps4[(nonce[7]>>3)*0x70..]`:
  - `ambassador[i] = ((nonce[i] + 0x36 + i) ^ keyA[i])`
  - `bright[i] = (((keyB[i] ^ morning[i]) + 0x21 + i) ^ nonce[i])`
- PS5_1 (same function, PS5 tables):
  - `ambassador[i] = ((nonce[i] - 0x2d - i) ^ keyA[i])`
  - `bright[i] = ((morning[i] + 0x18 + i) ^ nonce[i] ^ keyB[i])`
- Tables (not copied): `keys_a_ps4`, `keys_a_ps5`, `keys_b_ps4`, `keys_b_ps5`. Each is `0x70 * 0x20` bytes: 32 entries of stride 0x70, only the first 16 bytes of an entry are read (index is `byte >> 3`, so 0..31). Generate them with a script rather than retyping.

### 3.2 IV and cipher (OpenSSL path)

- `hmac_key` (16 bytes): PS5_1 `hmac_key_ps5`; PS4_8/PS4_9 `hmac_key_ps4_pre10`; everything else `hmac_key_ps4`.
- `iv(counter) = HMAC-SHA256(key=hmac_key, msg = ambassador(16) || counter as u64 big-endian)[0..16]`.
- Cipher: **AES-128-CFB128**, key `bright`, IV above, no padding. `encrypt`/`decrypt` are the standard CFB directions; output length equals input length.
- A fresh IV per message, selected by a `u64 counter` supplied by the caller (ctrl: section 4.3; launch spec: counter 0).

---------------------------------------------------------------------------

## 4. Ctrl connection

### 4.1 Connect and request (`ctrl_connect`)

New TCP connection to the same address, port 9295, 5000 ms connect. Counters start at 0 on each `ctrl_connect`.

Header values are rpcrypt-encrypted then base64 (standard, padded). Counter use is strictly in this order:

| # | Header | Plaintext | counter | Condition |
|---|---|---|---|---|
| 1 | `RP-Auth` | the 16 regist-key bytes **raw** (NUL padded, not hex) | 0 | always |
| 2 | `RP-Did` | 32 bytes: `00 18 00 00 00 07 00 40 00 80` + 16 random + `00 00 00 00 00 00` | 1 | always |
| 3 | `RP-OSType` | ASCII `Win10.0.0` **plus the trailing NUL** (10 bytes) | 2 | always |
| 4 | `RP-StartBitrate` | 4 zero bytes | 3 | target >= PS4_10 (PS4_10 and PS5) |
| 5 | `RP-StreamingType` | u32 little-endian: 1 = H.264, 2 = H.265, 3 = H.265 HDR | 4 | PS5 only |

So the next free local counter after connect is 3 (PS4 8/9), 4 (PS4_10) or 5 (PS5). (PSN-only: PS5 over RUDP increments once more.)

Request text:

```
GET <path> HTTP/1.1\r\n
Host: <ip>:9295\r\n
User-Agent: remoteplay Windows\r\n
Connection: keep-alive\r\n
Content-Length: 0\r\n
RP-Auth: <b64>\r\n
RP-Version: <rp_version>\r\n
RP-Did: <b64>\r\n
RP-ControllerType: 3\r\n
RP-ClientType: 11\r\n
RP-OSType: <b64>\r\n
RP-ConPath: 1\r\n
[PS5 only: RP-PadProcNo: 3\r\n]
[target>=PS4_10: RP-StartBitrate: <b64>\r\n]
[PS5 only: RP-StreamingType: <b64>\r\n]
\r\n
```

Path: PS4_8/9 `/sce/rp/session/ctrl`; PS5 `/sie/ps5/rp/sess/ctrl`; else `/sie/ps4/rp/sess/ctrl`. `RP-PadProcNo: 3` is sent on PS5 only; the comment says without it adaptive-trigger effects are not applied by the controller.

Response:
- Need HTTP 200. Read to `\r\n\r\n` in a 512-byte buffer, 5000 ms. On a first timeout the TCP connection is closed, reopened, and the same request bytes are resent once.
- `RP-Server-Type`: base64, must be 16 bytes; decrypted with the **remote counter** (starts 0, incremented only if the field was valid). Byte 0: 0 = PS4, 1 = PS4 Pro, 2 = PS5. Client side effects: server type 0 + auto-downgrade + height 1080 -> 720p; types 0/1 with a non-H.264 codec -> H.264.
- `RP-Prohibit: 1` -> "cannot display" notification.
- Bytes after the header end are the beginning of the ctrl message stream.

### 4.2 Ctrl message framing

```
offset 0  u32 BE  payload_size   (plaintext length == ciphertext length)
offset 4  u16 BE  message type
offset 6  u16     0 on send, ignored on receive
offset 8 ...     payload, rpcrypt-AES-CFB encrypted (omitted when payload_size == 0)
```

- **Send**: if there is a payload, encrypt it with `rpcrypt.encrypt(counter = local_counter++)`. Empty-payload messages consume no counter.
- **Receive**: if `payload_size > 0`, decrypt with `remote_counter++`. Empty messages consume none. A decrypt failure drops the message but the counter has still advanced.
- Receive buffer is 512 bytes; a message with `8 + payload_size > 512` is a fatal "Ctrl buffer overflow".
- Messages are processed in a loop over a stream buffer, so partial/coalesced TCP reads are handled by length prefix.

### 4.3 Message types

| Id (hex) | Name | Dir | Payload / behaviour |
|---|---|---|---|
| 0x0001 | DISPLAYA | rx | byte0 `1` = cannot display; `0` = can display again (unless B flag set) |
| 0x0004 | LOGIN_PIN_REQ | rx | empty; console wants a PIN. If a session id was already received this is fatal |
| 0x0005 | LOGIN | rx | 1 byte: 0 success, 1 PIN incorrect (re-ask) |
| 0x000d | KEYBOARD_ENABLE | tx | 16 bytes `00 00 00 01 00 00 05 AE` + 8 zero (only if keyboard enabled) |
| 0x0011 | (DualSense connect, unnamed) | tx | 16 bytes `a0 ab 51 bd d1 7e 00 00 ff ff ff ff ff 00 00 00` (15 listed + 1 implicit zero) |
| 0x0013 | ENABLE_DUALSENSE_FEATURES | tx | `00 40 00` |
| 0x0014 | GO_HOME | tx | 16 bytes: `00 ff` then 14 zeros |
| 0x0016 | DISPLAYB | rx | `01 ff` clears the B flag; other first bytes while A is set raise "cannot display" |
| 0x0020 | KEYBOARD_ENABLE_TOGGLE | tx | 1 byte `01` |
| 0x0021 | KEYBOARD_OPEN | rx | 0x1C unknown bytes, u32 BE text_length (struct size 0x20), text |
| 0x0022 | KEYBOARD_CLOSE_REMOTE | rx | any |
| 0x0023 | KEYBOARD_TEXT_CHANGE_REQ | tx | struct (below) + text |
| 0x0024 | KEYBOARD_TEXT_CHANGE_RES | rx | struct (below) + text |
| 0x0025 | KEYBOARD_CLOSE_REQ | tx | 4 bytes: `00 00 00 00` accept, `00 00 00 01` reject |
| 0x0030 | MIC_CONNECT | tx | `00 00` |
| 0x0033 | SESSION_ID | rx | see 4.4 |
| 0x0034 | SWITCH_TO_STREAM_CONNECTION | rx | PSN/RUDP only (ack) |
| 0x0036 | MIC_TOGGLE | tx | 4 bytes `00 01 <b> 59` where `b = 0` if the `muted` argument is true, else `1` (the unmute/enable form is what is sent after the session id) |
| 0x0050 | GOTO_BED | tx | no payload (put console in rest mode) |
| 0x00fe | HEARTBEAT_REQ | rx | empty; reply with 0x1fe |
| 0x01fe | HEARTBEAT_REP | tx | empty |
| 0x8004 | LOGIN_PIN_REP | tx | PIN bytes as supplied by the user (encrypted like any payload) |
| 0x0910 | DISPLAY_DEVICES | tx | `00 00 00 00` |

Keyboard text structs (all multi-byte fields big-endian on the wire):
- Request: `u32 counter` (1,2,3..), `u32 text_length`, 8 unknown bytes (0), 16 unknown bytes (0), `u32 text_length`, then the UTF-8 text. Struct size is 0x24; with the text the message is 0x24 + length.
- Response: `u32 counter`, `u32 unk`, `u32 text_length`, `u32 unk2`, 16 unk bytes, `u32 unk4`, `u32 text_length2`, then text (struct size 0x28).
(The structs are read with `ntohl` on selected fields only and assume natural packing; INFERRED sizes from field widths.)

### 4.4 Session id

- First `0x33` message: payload `[len_or_marker][ASCII session id]`. Byte 0 is expected to be `0x4a` (log warning only if not) and is skipped. Remaining length must be `>= 24` and `< 79` (max id size 80) and every byte must be `[A-Za-z0-9]`. Otherwise the fallback id is used. A second `0x33` is ignored.
- The session id is later sent verbatim as `BigPayload.session_key` (section 5.2).
- Fallback (also used when none arrived): decimal monotonic seconds, then base64 of 48 random bytes appended (buffer 80 bytes). Treated as valid.
- On receipt the ctrl thread immediately runs `ctrl_enable_features`: [DualSense 0x13, 0x11 if enabled], [keyboard 0x0d, 0x20 if enabled], **MIC_TOGGLE (unmuted) sent twice**, DISPLAY_DEVICES 0x910.

### 4.5 Keepalive and PIN

- Heartbeat: the **console** sends `0xfe` (empty); the client must answer with `0x1fe` (empty). There is no client-initiated ctrl keepalive over TCP. Over PSN a reply is also sent every 4950 ms because the console ends the session after 30 s without a reply (PSN, out of scope). INFERRED for TCP: still answer every request promptly.
- Session thread timing: after starting ctrl it waits up to 10000 ms for a session id or a PIN request. PIN loop: on `0x04` it raises a login-PIN event and waits indefinitely for the user's PIN, sends it as `0x8004`, then waits again up to 10 s for a session id or another `0x04`/`0x05(1)`.
- If no session id arrived, fallback id is set and `ctrl_enable_features` run manually.

---------------------------------------------------------------------------

## 5. Stream connection handshake

### 5.1 Pre-steps (session thread)

1. (Out of scope, recommended to understand) The network test measures `mtu_in`, `mtu_out`, `rtt_us`. If it fails the session continues with `mtu_in = mtu_out = 1454`, `rtt_us = 1000`, and `dontfrag = false`. INFERRED: a client may skip the network test and use these fallbacks.
2. `handshake_key` = 16 random bytes from the CSPRNG.
3. `ecdh` = fresh secp256k1 key pair (`EC_GROUP secp256k1`, `EC_KEY_generate_key`).
4. Stream connection: Takion UDP connect to port 9296, `protocol_version = ps5 ? 12 : 9`, `enable_crypt = true`, 5000 ms timeout for the Takion CONNECTED event. Takion INIT/COOKIE handshake and framing: out of scope.

### 5.2 BIG (client -> console) (`stream_connection_send_big`)

`TakionMessage { type = BIG(0), big_payload = BigPayload{...} }` (proto: section 9):

| Field | No. | Value |
|---|---|---|
| `client_version` | 1 | `takion.version` = 12 (PS5) or 9 (PS4) |
| `session_key` | 2 | the ctrl session id string, no trailing NUL |
| `launch_spec` | 3 | base64 text of the encrypted launch spec (5.3) |
| `encrypted_key` | 4 | exactly 4 zero bytes |
| `ecdh_pub_key` | 5 | local public key, uncompressed SEC1, 65 bytes (`04 || X || Y`) |
| `ecdh_sig` | 6 | `HMAC-SHA256(key = handshake_key, msg = ecdh_pub_key)`, 32 bytes |

Sent as a Takion DATA message with arguments `(chunk_flags, channel=1)`; buffer 2048 bytes. Fragmentation: `mtu = min(mtu_in, mtu_out) - 50`; while `mtu < total + 26` (first) or `mtu < total + 25` (continuations), send a fragment of `mtu-26` (first, `send_message_data(flags 0)`) or `mtu-25` bytes (`send_message_data_cont(flags 0)`); the final piece goes with `chunk_flags = 1`. With `mtu = 1454-50 = 1404` the BIG message normally fits in one piece. The `26/25` constants are Takion framing overhead (out of scope).

### 5.3 Launch spec

1. Build the JSON text (template below), `size = strlen + 1` (the NUL is **included**). Buffer limit 1024 bytes.
2. Encrypt a buffer of `size` **zero bytes** with `rpcrypt.encrypt(counter = 0)` (AES-128-CFB128, section 3). Since the plaintext is zero, this just produces a keystream `K` where `K[0..16] = AES_bright(iv0)`, `K[16..32] = AES_bright(K[0..16])`,... (CFB feedback of the produced ciphertext) (the expansion was confirmed against a CFB128 implementation).
3. XOR the JSON bytes (including the NUL) into `K`. **This is not a normal CFB encryption of the JSON**: the keystream is derived from zeros and then XORed.
4. Base64 (standard alphabet, padded) -> `launch_spec` string.

Template (`%u` values): `width`, `height`, `maxFps` from the video profile; `bwKbpsSent` = profile bitrate (kbps); `mtu` = `mtu_in`; `rtt` = `rtt_us / 1000`; `handshakeKey` = base64 of the 16 handshake-key bytes. Extras are empty for PS4 and for PS5:
- slot 6 (inside `requestGameSpecification`, right after `audioEncoderProfile`): `,"adaptiveStreamMode": "resize"` (note the space after the colon)
- slot 7: `"videoCodec":"hevc",` for H.265 and H.265-HDR, else `"videoCodec":"avc",`
- slot 8: `"dynamicRange":"HDR",` for H.265-HDR, else `"dynamicRange":"SDR",`
A note in the reference says this is "probably also for ps4, but only 12", i.e. the PS5-only gate is a guess.

Rendered examples (generated by substituting the template; the JSON is on one line, no whitespace other than shown):

PS4 (any RP-Version), 1920x1080, 60 fps, 15000 kbps, mtu 1454, rtt 1 ms, handshake key `83cf931a6aa769a6c4485d19c15ccc52` (arbitrary example, also used in section 10):

```json
{"sessionId":"sessionId4321","streamResolutions":[{"resolution":{"width":1920,"height":1080},"maxFps":60,"score":10}],"network":{"bwKbpsSent":15000,"bwLoss":0.001000,"mtu":1454,"rtt":1,"ports":[53,2053]},"slotId":1,"appSpecification":{"minFps":30,"minBandwidth":0,"extTitleId":"ps3","version":1,"timeLimit":1,"startTimeout":100,"afkTimeout":100,"afkTimeoutDisconnect":100},"konan":{"ps3AccessToken":"accessToken","ps3RefreshToken":"refreshToken"},"requestGameSpecification":{"model":"bravia_tv","platform":"android","audioChannels":"5.1","language":"sp","acceptButton":"X","connectedControllers":["xinput","ds3","ds4"],"yuvCoefficient":"bt601","videoEncoderProfile":"hw4.1","audioEncoderProfile":"audio1"},"userProfile":{"onlineId":"psnId","npId":"npId","region":"US","languagesUsed":["en","jp"]},"handshakeKey":"g8+TGmqnaabESF0ZwVzMUg=="}
```

PS5, H.264/SDR, same numbers:

```json
{"sessionId":"sessionId4321","streamResolutions":[{"resolution":{"width":1920,"height":1080},"maxFps":60,"score":10}],"network":{"bwKbpsSent":15000,"bwLoss":0.001000,"mtu":1454,"rtt":1,"ports":[53,2053]},"slotId":1,"appSpecification":{"minFps":30,"minBandwidth":0,"extTitleId":"ps3","version":1,"timeLimit":1,"startTimeout":100,"afkTimeout":100,"afkTimeoutDisconnect":100},"konan":{"ps3AccessToken":"accessToken","ps3RefreshToken":"refreshToken"},"requestGameSpecification":{"model":"bravia_tv","platform":"android","audioChannels":"5.1","language":"sp","acceptButton":"X","connectedControllers":["xinput","ds3","ds4"],"yuvCoefficient":"bt601","videoEncoderProfile":"hw4.1","audioEncoderProfile":"audio1","adaptiveStreamMode": "resize"},"userProfile":{"onlineId":"psnId","npId":"npId","region":"US","languagesUsed":["en","jp"]},"videoCodec":"avc","dynamicRange":"SDR","handshakeKey":"g8+TGmqnaabESF0ZwVzMUg=="}
```

PS5 with H.265 HDR differs only by `"videoCodec":"hevc"` and `"dynamicRange":"HDR"`.


The fixed strings inside (`sessionId4321`, `ps3`, `bravia_tv`, `android`, `5.1`, `sp`, `hw4.1`, `audio1`, `psnId`, `npId`, `US`, ports `[53,2053]`) are hard-coded constants and are not derived from the real session.

### 5.4 ECDH

- Curve secp256k1. Local keypair generated per session; `set_local_key` exists only for tests.
- Public key encoding: uncompressed point, 65 bytes (vector in section 10). Private key: 32 bytes big-endian.
- `ecdh_sig = HMAC-SHA256(handshake_key, local_pub_65)`.
- **Shared secret** = raw x-coordinate of the shared point, 32 bytes big-endian, no KDF: The result is the 32-byte big-endian x-coordinate with no hashing. Vector: `secret` in section 10.
- **The reference does not verify the remote signature.** The derive step receives `handshake_key` and the remote signature but never uses them. The test vector shows the remote signature is `HMAC-SHA256(handshake_key, remote_pub_key)` (confirmed by recomputation). A Rust port may verify it; behaviour against a real console unverified (INFERRED: it should pass).
- The remote public key must be a valid secp256k1 point (OpenSSL `oct2point` fails otherwise).

### 5.5 BANG (console -> client) (`stream_connection_takion_data_expect_bang`)

`TakionMessage{ type = BANG(1), bang_payload }`. Decoder limits: `ecdh_pub_key` max 128 bytes, `ecdh_sig` max 32 bytes. Handling while in state EXPECT_BANG:
- Another message type: DISCONNECT -> remote disconnect; STREAMINFO -> stash the raw message once and replay it after BANG (the console may send it early); anything else ignored with a warning.
- Failure (handshake aborted, state_failed) if: `version_accepted == false`, `encrypted_key_accepted == false`, no `ecdh_pub_key`, no `ecdh_sig`, secret derivation fails.
- Other BANG fields (`server_version`, `token`, `session_key`, `extended_info`, `server_version_string`) are decoded but not used.
- On success: `ecdh_secret` stored, then **two gkcrypt contexts** are created with the same `handshake_key` and `ecdh_secret` (`stream_connection_init_crypt`):
  - `gkcrypt_local` (client -> console, used for MACs and encryption of packets we send): **index 2**
  - `gkcrypt_remote` (console -> client, used to verify MACs and decrypt AV): **index 3**
  - each with `key_buf_chunks = 0x40`.
- Packets received before crypt exists are not MAC-checked; AV packets received before BANG are queued ("postponed") and processed after.

### 5.6 After BANG

1. Wait up to 5000 ms for `STREAMINFO` (`TakionMessage.type = STREAMINFO(13)`) unless already stashed. It carries `resolution[] {width, height, video_header}` (max 8 profiles) and `audio_header` which must be exactly 14 bytes (header size 0xe). Video/audio interpretation is out of scope.
2. Client sends, in this order:
   - `STREAMINFOACK` (type 14): protobuf = `08 0e` (only the required `type`); Takion DATA with `(chunk_flags 1, channel 9)`.
   - `CONTROLLERCONNECTION` (type 21): `controller_connection_payload { connected = true, controller_type = DUALSENSE(6) if DualSense enabled else DUALSHOCK4(2) }`, no `controller_id`; `(1, 1)`.
   - `STREAMINFO` (type 13) for microphone: `stream_info_payload { audio_header = 14 bytes }` and no optional fields; `(1, 1)`. Header bytes (set from channels, bits, rate, frame_size = 16, 1, 48000, 480; argument order is `(channels, bits, rate, frame_size)` so channels = 16, bits = 1 as the call is written): `01 10 00 00 bb 80 00 00 01 e0 00 00 00 01` (`buf[0]=bits, buf[1]=channels, BE u32 rate at 2, BE u32 frame_size at 6, BE u32 unknown=1 at 0xa`). Note `required bytes audio_header` is mandatory in the proto and `resolution` is empty.
3. Event CONNECTED; then `HEARTBEAT` (type 3, protobuf `08 03`) every 1000 ms via DATA `(1, 1)` until stop.
4. Other client messages: `IDRREQUEST` (type 25) `(1, 2)`; `CORRUPTFRAME` (type 5) with `corrupt_payload{start,end}` `(1, 2)`; `DISCONNECT` (type 8) with `disconnect_payload.reason = "Client Disconnecting"` `(1, 1)`.
5. Messages handled while idle: DISCONNECT (stores reason; `"Server shutting down"` is a clean shutdown), CONNECTIONQUALITY, CORRUPTFRAME, STREAMINFOACK.

---------------------------------------------------------------------------

## 6. gkcrypt (exact)

One implementation. Same code for PS4 and PS5 (no target checks).

### 6.1 Key and IV from handshake key and ECDH secret

```
data[21] = [0x01, index, 0x00] || handshake_key[16] || [0x01, 0x00]
h[32]    = HMAC-SHA256(key = ecdh_secret[32], message = data)
key_base = h[0..16]          // AES-128 key for the key stream
iv       = h[16..32]
```

`index`: 2 for client->console (local), 3 for console->client (remote). The tests use `42` and `3` (any byte works). Vector: section 10.

### 6.2 `counter_add` is a **little-endian** 128-bit add

`out = base + v` where byte 0 of the 16-byte array is the least significant byte, carry propagates towards byte 15, wraps at 2^128. This differs from standard AES-CTR (big-endian). Rust: `u128::from_le_bytes(base).wrapping_add(v as u128).to_le_bytes`.

### 6.3 Key stream and en/decryption

- Block `j` of the key stream at byte position `p` (`p % 16 == 0`): `KS(p + 16*j) = AES-128-ECB-encrypt(key_base, counter_add(iv, p/16 + j))`.
- `decrypt(key_pos, buf)` = `encrypt(key_pos, buf)` = XOR with the key stream, correct for unaligned `key_pos`: `pre = key_pos % 16`, generate `ceil((pre + len)/16)*16` bytes of key stream from `key_pos - pre`, XOR `ks[pre.. pre+len]` into the buffer.
- Vectors: key stream at positions `0x30` and `2^32 + 0x420`; en/decrypt at positions `0x11` and `2^32 + 0x420`, length 0x25 (section 10).
- `key_pos` is 64-bit; positions beyond 2^32 work (tested).

### 6.4 GMAC key derivation and rotation

```
gmac_key(i, base, iv):
    d[32] = base[16] || counter_add(iv, i * 44910)      // 44910, not 45000
    md    = SHA-256(d)                                  // 32 bytes
    return md[0..16] XOR md[16..32]                     // 16 bytes
```

- At init: `key_gmac_base = gmac_key(0, key_base, iv)` (base = the AES `key_base`; `i*44910 = 0`, so `d = key_base || iv`); `key_gmac_current = key_gmac_base`, `key_gmac_index_current = 0`.
- For index `i > 0` the `base` argument is `key_gmac_base` (the GMAC base key, **not** the AES key). Vector: section 10 calls `gen_gmac_key(1, key_initial, iv)` with `key_initial` standing in for the GMAC base.
- Index selection for a packet at `key_pos`:
  `key_index = (key_pos > 0 ? key_pos - 1 : 0) / 45000`. The `-1` matters: at an exact multiple of 45000 the previous key is still used. Example: `key_pos = 0x6b1de0 = 7020000 = 156*45000` -> index 155, not 156 (the vector only matches with index 155; with 156 the tag would be `60d8a8e2` instead of `20cca5f1`, verified).
- State machine:
  - `key_index > current_index`: derive `gmac_key(key_index, key_gmac_base, iv)`, **store** it as the current key and set `current_index = key_index` (forward only).
  - `key_index < current_index` (late/reordered packet): derive a **temporary** key, do not touch the cache; for `key_index == 0` use `key_gmac_base` directly.
  - equal: use the cached key.
- Thread safety: the C code mutates `key_gmac_current` without a lock inside `gmac`; local context is protected by `takion->gkcrypt_local_mutex`, the remote context is only used from the Takion thread. Keep each direction's state single-owner in Rust.

### 6.5 GMAC computation

```
iv_gmac = counter_add(iv, key_pos / 16)          // integer division, key_pos need not be aligned
key     = (per 6.4)
tag16   = AES-128-GCM(key, iv = iv_gmac (16 bytes, i.e. non-96-bit IV),
                      aad = the whole packet bytes, plaintext = empty).tag
gmac    = tag16[0..4]                            // first 4 bytes
```

- IV length is 16 bytes (`EVP_CTRL_GCM_SET_IVLEN = 16`). GCM with a 128-bit IV derives `J0` through GHASH; use a GCM implementation that accepts 16-byte nonces.
- Tag is the 16-byte GCM tag truncated to its first 4 bytes (verified: truncating the full tag reproduces every vector).
- The packet is fed as AAD (`EVP_EncryptUpdate(ctx, NULL,..., buf, buf_size)`). There is no ciphertext.
- Vectors: section 10 (low and high).
- In the "high" test cases (`key_pos = 2^32 + 0x420`) the test struct has `key_gmac_base` all zero (`memset`) and `key_index = (2^32+0x420-1)/45000 = 95443 > 0`, so the tag is computed with `gmac_key(95443, zeros, iv)`, not with the supplied `key_gmac_current`. Reproduce that to match (verified).

### 6.6 What is encrypted, what is only authenticated, and `key_pos` plumbing

- **Encrypted payloads** with gkcrypt: received video/audio packet data (`decrypt(remote, packet->key_pos + 16, data, data_size)`) and sent feedback-state and mic packets (`encrypt(local, key_pos + 16, payload)`). All three use **`key_pos + 16`** as the key-stream position (the first block at `key_pos` is skipped; INFERRED: it belongs to the GMAC/IV scheme). `grep` shows no other `gkcrypt_encrypt/decrypt` callers, so Takion control messages (the protobuf messages in section 5) are **MAC only, not encrypted** (INFERRED from absence of calls).
- **MAC fields** (`base_type = buf[0] & 0xf`):

| Packet type (base type) | MAC offset | key_pos offset (u32 BE) |
|---|---|---|
| CONTROL (0) | 5 | 9 |
| VIDEO (2), AUDIO (3) | 0xa | 0xe |
| CONGESTION (5) | 7 | 0xb |

- **Verify a received packet** : (1) read `key_pos_low` (u32 BE) at the key_pos offset; (2) extend to 64 bits with the key state (6.7), **without committing**; (3) save the 4 received MAC bytes, zero them in the buffer; (4) for CONTROL and CONGESTION packets also zero the 4 key_pos bytes (not for VIDEO/AUDIO); (5) compute `gmac(remote, key_pos64, whole_packet)` (6.5) and restore the key_pos bytes; (6) compare the 4 bytes; mismatch -> drop the packet; (7) on success commit `key_state = key_pos64`. Types not in the table fail with INVALID_DATA once crypt exists.
- **Sending** : the MAC field is zeroed, for CONTROL/CONGESTION the key_pos field is zeroed while computing, then the real key_pos is restored and the tag written at the MAC offset. Feedback and mic packets write the key_pos first and compute the MAC over the packet with the key_pos present (their MAC offsets 8 and 10).
- **Local `key_pos` allocation** : `key_pos_local` starts at 0; each sent packet takes `key_pos = key_pos_local` then `key_pos_local += size'` where `size' = size + (size % 16)` (**sic**: adds the remainder, it does not round up; e.g. 17 becomes 18, 32 stays 32). `size` per call: protobuf DATA messages `buf_size` (payload only), feedback/mic `payload_size + 16`, congestion `0xf`. Positions can therefore be unaligned; the code copes (6.3, 6.5). A Rust client should replicate this exactly (INFERRED: the console accepts it, as it works against real consoles; a conventional round-up would also avoid overlap but is untested here).

### 6.7 32-bit to 64-bit key position

Packets carry only the low 32 bits. State `prev: u64` (init 0). `request_pos(low, commit)`:

```
prev_low = prev as u32; high = (prev >> 32) as u32
if seq32_gt(low, prev_low) && low < prev_low        { high += 1 }   // wrapped forward
else if seq32_lt(low, prev_low) && low > prev_low && high != 0 { high -= 1 }  // late packet from before the wrap
res = (high << 32) | low
if commit { prev = res }
```

`seq32_lt(a,b)` and `seq32_gt(a,b)` are RFC 1982 compares with `d = (i64)b - (i64)a` and `half = 1<<31`:
`lt = a != b && ((a < b && d < half) || (a > b && -d > half))`, `gt = a != b && ((a < b && d > half) || (a > b && -d < half))`.
Commit only after the MAC verified also commits when parsing messages and AV packets after the MAC passed.

### 6.8 Key-stream cache thread

Pure optimisation: the key stream is a pure function of `(key_base, iv, position)`, so a port can compute it on demand (INFERRED; the vectors in 6.3 hold for direct generation, which is what the tests use with `key_buf_chunks = 0`).

Reference design (used when `key_buf_chunks > 0`; production uses 0x40):
- State: `key_buf` of `chunks * 0x1000` bytes (circular, aligned to 0x1000), `key_buf_size`, `key_buf_populated` (valid bytes), `key_buf_key_pos_min` (key position of the oldest valid byte), `key_buf_start_offset` (index in the ring of that byte), `last_key_pos` (highest `key_pos + len` ever requested), stop flag, mutex, condvar (init).
- Predicate `should_generate = last_key_pos > key_pos_min + populated/2`. The worker waits until `stop || populated < size || should_generate`.
- Worker loop, one 0x1000-byte chunk (256 AES blocks) per wake-up:
  1. If `last_key_pos > key_pos_min + populated` (reader is beyond the buffer): **skip ahead** `key_pos_min = (last_key_pos / 0x1000) * 0x1000`, `start_offset = 0`, `populated = 0`.
  2. Else if the ring is full (`populated == size`): drop the oldest chunk: `start_offset = (start_offset + 0x1000) % size`, `key_pos_min += 0x1000`, `populated -= 0x1000`.
  3. Generate the chunk for `key_pos = key_pos_min + populated` into ring offset `(start_offset + populated) % size` **with the mutex released**, re-lock, `populated += 0x1000`.
- Reader `get_key_stream(key_pos, buf, n)`: lock; `last_key_pos = max(last_key_pos, key_pos + n)`; remember `signal = should_generate`; if `key_pos < key_pos_min || key_pos + n >= key_pos_min + populated` (note `>=`) it is a miss: log warning, unlock and compute synchronously with `gen_key_stream`; otherwise copy from `(key_pos - key_pos_min + start_offset) % size`, handling ring wrap with two copies; unlock; if `signal` wake the worker.
- Shutdown: set stop under the mutex, signal, join, destroy.
- Both gkcrypt contexts of a session have their own thread. Only the remote one is used for decryption of AV data in practice; the local one decrypts nothing (it only encrypts feedback/mic, where encrypt is the same operation as decrypt and uses the cache as well). INFERRED: for a Rust port, on-demand AES-NI/ARMv8-crypto generation at video bitrates is cheap; if a cache is wanted, a simple ring prefetching ahead of `last_key_pos` is enough.

---------------------------------------------------------------------------

## 7. PS4 vs PS5 and per-RP-Version differences

| Aspect | PS4 8.0 / 9.0 | PS4 10.0 | PS5 1.0 |
|---|---|---|---|
| Target value | 800 / 900 | 1000 | 1000100 |
| `Rp-Version` | "8.0" / "9.0" | "10.0" | "1.0" |
| Session path | `/sce/rp/session` | `/sie/ps4/rp/sess/init` | `/sie/ps5/rp/sess/init` |
| Ctrl path | `/sce/rp/session/ctrl` | `/sie/ps4/rp/sess/ctrl` | `/sie/ps5/rp/sess/ctrl` |
| `bright`/`ambassador` | echo_a/echo_b formula | key tables A/B PS4, formula 3.1 | PS5 tables, other offsets |
| IV HMAC key | `hmac_key_ps4_pre10` | `hmac_key_ps4` | `hmac_key_ps5` |
| `RP-StartBitrate` header | no | yes | yes |
| `RP-StreamingType`, `RP-PadProcNo: 3` | no | no | yes |
| Launch-spec extras (`adaptiveStreamMode`, `videoCodec`, `dynamicRange`) | no | no | yes |
| Takion protocol version (BIG `client_version`) | 9 | 9 | 12 |
| Codecs | H.264 only | H.264 only | H.264/H.265/HDR |
| 1080p | downgraded to 720p on plain PS4 (server type 0) when auto-downgrade is on | same | PS5 ok |
| gkcrypt/ECDH/BIG/BANG logic | identical | identical | identical |
| Video packet header parse (out of scope) | v9 | v9 | v12 |

Version negotiation: section 2.3 (mismatch retry up to 3 requests, "5.0" -> PS4_9 hack). Default target when the user says PS4 is 10.0, so 8.0/9.0 are reached only through the server's RP-Version reply. The Takion version for a PS4 is 9 regardless of RP-Version because it depends only on `is_ps5`. INFERRED: PS4 firmware to RP-Version mapping is not in the code.

---------------------------------------------------------------------------

## 8. Rust port checklist and pitfalls

1. Session request: use `Rp-Version` / `RP-Registkey` casing as in 2.2; require exact 16-byte decoded nonce.
2. Do not reuse the session TCP connection for ctrl; ctrl does a second `GET` on a new connection.
3. `RP-Auth` plaintext is the raw 16 regist-key bytes, but `RP-Registkey` on the session request is the key hex-encoded up to the first NUL.
4. Ctrl counters: separate local and remote counters, reset per connect; empty payloads do not advance them; counter order of headers per 4.1.
5. Reply to `0xfe` with `0x1fe` (empty); answer promptly.
6. Launch spec is `JSON||NUL XOR CFB-keystream-of-zeros(counter 0)`, base64 padded. Include the NUL byte.
7. `counter_add` is little-endian; key stream uses AES-ECB over counter blocks at index `pos/16`; payload decrypt uses `key_pos + 16`.
8. GMAC: GCM with 16-byte IV, empty plaintext, AAD = whole packet with MAC (and, for CONTROL/CONGESTION, key_pos) zeroed, tag truncated to 4 bytes; key index `(key_pos-1)/45000` (with the `key_pos>0` guard), derived from the GMAC base key with offset 44910 per index; keep forward-only cache plus temporary keys for old indices.
9. Extend 32-bit key_pos with the stateful rule 6.7; commit only after MAC success.
10. Local `key_pos` advance has the `size + size % 16` quirk (6.6).
11. Both directions derive from the same `handshake_key` + `ecdh_secret`, differing in the `index` byte (local 2, remote 3).
12. BANG checks `version_accepted` and `encrypted_key_accepted`; the console may send STREAMINFO before BANG is processed.
13. Send order after streaminfo: STREAMINFOACK (channel 9), CONTROLLERCONNECTION, STREAMINFO (mic header), then HEARTBEAT every second.
14. The network test may be skipped using fallbacks (`mtu 1454`, `rtt 1 ms`) (INFERRED to work with real consoles).

---------------------------------------------------------------------------

## 9. Protobuf

- Schema: proto2, `package tkproto`, built with nanopb. The schema is about 461 lines; generate Rust code from it directly (e.g. with a proto2-capable generator). It is `required`-heavy: nanopb always encodes required fields even when zero (so `type = BIG(0)` is emitted as `08 00`), INFERRED from nanopb behaviour and from the 3-byte buffer sizing.
- Top-level `TakionMessage`: `required PayloadType type = 1;` plus one optional payload per type (field numbers 2-32). `PayloadType` enum: BIG 0, BANG 1, INFO 2, HEARTBEAT 3, PACKETLOSS 4, CORRUPTFRAME 5, CURSOR 6, TIMER 7, DISCONNECT 8, LOG 9, HEADERREQUEST 10, DEBUG 11, SENKUSHA 12, STREAMINFO 13, STREAMINFOACK 14, XMBCOMMAND 15, CONNECTIONQUALITY 16, CLIENTMETRIC 17, PLAYTIMELEFT 18, SERVERMESSAGE 19, FPSCHANGE 20, CONTROLLERCONNECTION 21, CLIENTINFO 22, VIDEOCAPTURE 23, AUDIOCAPTURE 24, IDRREQUEST 25, GKTRACE 26, PERIODICTIMESTAMP 27, SERVERSETTINGS 28, DIRECTMESSAGE 29, MICCONNECTION 30, TAKIONPROTOCOLREQUEST 31, TAKIONPROTOCOLREQUESTACK 32.
- Messages used in this document's flow:

| Message | Dir | Fields used |
|---|---|---|
| `BigPayload` | tx | `client_version`(1,u32), `session_key`(2,string), `launch_spec`(3,string), `encrypted_key`(4,bytes: `00 00 00 00`), `ecdh_pub_key`(5,bytes 65), `ecdh_sig`(6,bytes 32) |
| `BangPayload` | rx | `encrypted_key_accepted`(3), `version_accepted`(4), `ecdh_pub_key`(8), `ecdh_sig`(9); also present: `server_version`(1), `token`(2), `session_key`(5), `extended_info`(6, `EventCode`), `server_version_string`(7) |
| `StreamInfoPayload` with `ResolutionPayload` | rx and tx | rx: `resolution`(1, repeated {width,height,video_header}), `audio_header`(2,bytes 14); tx (mic): `audio_header` only |
| `ControllerConnectionPayload` | tx | `connected`(2)=true, `controller_type`(3) = DUALSHOCK4(2) or DUALSENSE(6) |
| `DisconnectPayload` | both | `reason`(1,string), tx value `Client Disconnecting` |
| `CorruptFramePayload` | both | `start`(1), `end`(2) as seq numbers |
| `ConnectionQualityPayload` | rx | decoded, logged only |
| HEARTBEAT, IDRREQUEST, STREAMINFOACK | tx | `type` only |

- The network test uses BIG/BANG/TAKIONPROTOCOLREQUEST(ACK)/SENKUSHA payloads: out of scope here.
- The code never uses `ClientInfoPayload`, `GkTracePayload` etc. in the files covered by this spec.

---------------------------------------------------------------------------

## 10. Test vectors (hex, byte order as in the arrays)

All were reproduced independently (see header). Line numbers are the first and last line of each array declaration. `key_pos` values are as in the tests.

### test_ecdh

Test `/ecdh`. Sizes: private key 32, public keys 65 (`04||X||Y`), signatures 32, secret 32. Checks: `ecdh_get_local_pub_key` returns `local_public_key` and `local_public_key_sig = HMAC-SHA256(handshake_key, local_public_key)`; `derive_secret(remote_public_key)` returns `secret`. Independent check: also `remote_public_key_sig == HMAC-SHA256(handshake_key, remote_public_key)` (not asserted by the test).

`handshake_key` (16 bytes):

```
fc5d4ba03a353abb6a7fac791b17bb34
```

`local_private_key` (32 bytes):

```
16e75dcbda9855fb6befdd8aa5f16e7f46fde1d2279703601872d84b1538d900
```

`local_public_key` (65 bytes):

```
04f40af135a4889436cee52b5c73a33ec5ad0be0952f57f4f0ed0c80b0beda7c
a643789393a5947e9faa3f6795c9aa09a96325dfe850bfc3f1db62a50abfb0ff
f7
```

`local_public_key_sig` (32 bytes):

```
99b5cbb537180bfc55da437f4476a817c937fe561b8abe0c4112ab71f5a68d29
```

`remote_public_key` (65 bytes):

```
04dfef08bba856f2b44b8a0e4f44203f8e493feed43ce93afe5c64677720157c
5910156794ae5f024aad0ccefa14150aabee080b141276ea3ec0d565f46877a3
ca
```

`remote_public_key_sig` (32 bytes):

```
13c589e23b728524a99f968003a181305968f1bbb64dc4a76ccef6794ceb2d98
```

`secret` (32 bytes):

```
b81c6146e749738c9630ca13ff71e59b3bf94198d467a5a2bc7804928143ec1d
```

### test_key_stream

Test `/key_stream`. `gkcrypt_init(index = 42, key_buf_chunks = 0)`. `key_base == gkcrypt_key`, `iv == gkcrypt_iv`. `gen_key_stream(key_pos = 0x30, 0x20 bytes) == key_stream`. `gen_key_stream(key_pos = 2^32 + 0x420, 0x20 bytes) == key_stream_high`.

`handshake_key` (16 bytes):

```
83cf931a6aa769a6c4485d19c15ccc52
```

`ecdh_secret` (32 bytes):

```
73c8d549c4d9db502ec044ea33648c6ac9f36c41b6a0504fe093defb619b0973
```

`gkcrypt_key` (16 bytes):

```
08816fa2e5558961d5a286d90eec5b8c
```

`gkcrypt_iv` (16 bytes):

```
2ae1bb3d84dc9aa9c352a4cf3ffb8b72
```

`key_stream` (32 bytes):

```
0f6d89855ba786745ba1fe5c81196cd554c41ccaf6e934a4892698b06212b31a
```

`key_stream_high` (32 bytes):

```
14319ff8be0817a4fc28490b1e5f7b7efae914dec6dfe75dd69c753f9462d52c
```

### test_endecrypt

Test `/en_decrypt`. `gkcrypt_init(index = 42, chunks = 0)`; length 0x25. `encrypt(key_pos = 0x11, clear_data) == enc_data` and `decrypt` of `clear_data` yields the same bytes (the XOR is symmetric, the test feeds `clear_data` both times). Same at `key_pos = 2^32 + 0x420` with `enc_data_high`.

`handshake_key` (16 bytes):

```
14f1e6946c5dcea8b7aa4850f64d21ac
```

`ecdh_secret` (32 bytes):

```
0ceb7709834d7afc50b8468cc63c1e7c4e4a88934280c128e61ee9d41b8c6936
```

`gkcrypt_key` (16 bytes):

```
277aa51dacd15f0e5412face0dc4636a
```

`gkcrypt_iv` (16 bytes):

```
ef2040c2153c0266321f42bbf450344d
```

`clear_data` (37 bytes):

```
4e619f945d4b8ebd2a154d036acd49569cc75ce3e700179a38d9695345f90cb5
8c05650f70
```

`enc_data` (37 bytes):

```
23f48dd8aaf9589bb1944fad2b8daa8d2588faf8b6d417f45f78ecf54e3720b0
768107679a
```

`enc_data_high` (37 bytes):

```
2b9ee983274408b117f537a0d9c2c6059578b278fd178c52f4179dee3f62e630
01614cf4a1
```

### test_gmac

Test `/gmac`. The struct is zeroed (`memset`), then `key_gmac_current = gkcrypt_key`, `iv = gkcrypt_iv`, `key_gmac_index_current = 0`. `gmac(key_pos = 0x69a0, buf)` = `gmac_expected` (index `(0x69a0-1)/45000 = 0`). `gmac(key_pos = 2^32 + 0x420, buf)` = `gmac_expected_high`; here `key_gmac_base` is zero (memset) and the key index is 95443, so the key used is `gmac_key(95443, zeros, iv)`.

`gkcrypt_key` (16 bytes):

```
b64b1e653fbba7ab80b31e5a324decc0
```

`gkcrypt_iv` (16 bytes):

```
7cc8d0199edfd8c3b50f32ee36336a5a
```

`buf` (259 bytes):

```
0300180019000250210500000000000069a000f9f89824da560b74ec6815d31f
8543aad3cdb8502e90a4b085f3be9a4797c1ab5fa5fd625c261a54367230c32b
e02c5a8607f5dc1255b48e175be47f965586f0fb45e2f8e87d5f3a8bb0646c54
f68c4ea412a3267f225b1998bad4ad9f5f63af1f978c1749a33071d2b0492c75
a289da50fd9b0841982d8c0b9279ae602383ef5cdace71082d0b17625648c5e2
0f221ddcccc282a68eec1e040c08aaa2806c4fd36fc19b769a58aa2556eff2fd
77f0324e83e23025a55af1dfc875a2b62bfdacbc6309a1cc2bf546ef49838f0b
c147ac5a002eec1cd00a66b5ee9eadc9642dcb980f43a6e14ce79f2dab9401d7
528419
```

`gmac_expected` (4 bytes):

```
6f811097
```

`gmac_expected_high` (4 bytes):

```
4a309810
```

### test_gen_gmac_key

Test `/gen_gmac_key`. `gen_gmac_key(index = 1, base = key_initial, iv) == key_result`.

`key_initial` (16 bytes):

```
beeba0f03d05707d3ac73cd732b94801
```

`iv` (16 bytes):

```
e87187e763e0df463dc2024a2cd29c45
```

`key_result` (16 bytes):

```
e3db92d9ddd36899aefd9b15e1a6878b
```

### test_gmac_split

Test `/gmac_split`. Setup as `/gmac`. `gmac(key_pos = 0xadf0, buf) = gmac_expected`; `gmac(key_pos = 2^32 + 0x420, buf) = gmac_expected_high` (zero `key_gmac_base`, index 95443).

`gkcrypt_key` (16 bytes):

```
35958187ebcb63549000d7d5bdf4c5f4
```

`gkcrypt_iv` (16 bytes):

```
b8defca448f04c3fd5940e1c046463b1
```

`buf` (548 bytes):

```
02001e00090020080103000000000000adf0024e002c6f3b6c2e4a279c503484
ea37c776ab92304361c71dcbc43594cc44e2fa8986475ec201394c9f67b36e35
4497f428e25112daf52c431c49462c53e3e97661872b7ae32fbb9f4d668a31bc
649d060d4add4221733c9721845365537af4577761ae0c7a4290fc6bbb386e52
b6e5260fd22af15650dd65149ee3b570675547cd8ec1baf672b1b4111b25d43d
19b5f5dd2fefd6d1afb4dc93e53cc3a464b3add3fc238486f7f910df156e0c6e
439a633bb53805f94a684afb95949d31fd843143850d8ebb66ca4d3b0a75e5eb
ded5f88285b2ccdb709ea9e2b0ac760128ea1039b7477882c9a42416c3e51602
469207db3ab0d0ddc015dc05c761e57d82d04c1744b4fa28d894c1f4d0b3506a
2581987b4967a219b241e5d2df9a4fc960ffb291e85f7767ffc0a17657eb6134
578075db03c553f5b3a861df0fb6e6c439a0cde9a632b8ba469c431649659d71
87f337e5e0c6df5e4cc5209b16ed132d63792bd0514400448c7c2cc68220caca
1f7fea71b7845b8c945b92b6efbe5f083d05b2fbcb5a01d416718d9ef58dae80
4090feef5da474f3e34a9a678ba6b55918614f425f2b7439a8305d8df1ad254f
41ca27da07754946d781aa2761569c294090220acd3a7bb48596078013123f25
27a0f626bdd1b095bd26ba49a6810731d3e125daab71b9651d13ab825295b362
a64848b8d8552698a1c957661cacb1c75ffa44c6d819018d411fc70f891def34
9a68778c
```

`gmac_expected` (4 bytes):

```
d66a07b7
```

`gmac_expected_high` (4 bytes):

```
f017953c
```

### test_gmac_multiple_of_key_refresh

Test `/gmac_multiple_of_key_refresh`. `gkcrypt_init(index = 3, chunks = 0, handshake_key, ecdh_secret)`. `gmac(key_pos = 0x6b1de0 = 7020000 = 156*45000, data) == gmac_expected`; key index used is 155. This one exercises key derivation (6.1), GMAC base key (6.4) and rotation end to end.

`handshake_key` (16 bytes):

```
7058375091ead1377158ecb30bea2387
```

`ecdh_secret` (32 bytes):

```
3c3af0ecd6331bb16d244f4819de063dc70eac9570ac249286a724d07a375552
```

`data` (259 bytes):

```
0311a411a5000250210500000000006b1de00083f1c47971e4677cccb792078b
ba8a08d662f5075d4a2014b3e70e5c77fd6d60a3c548a9c061f984f63762acbc
1f5de44090547137ab337eaaa5f4c40903f4b6a12f022753c6a5b19c8fb469d6
5c7f795f1447cca88b37f7776d01f45b59ca96730a20f37ad1d27ffeb666f4db
10aff307ee498aa1a573d823830e0c0c3a49dcd80cc8e4b6f23c6d256a7da01c
3a8e0f3f2547118967c4f9acc7e29374c6fbdd4857ae53e2f4178062f309d8d4
7a466b08769c2981914e57af70b63278989e85f2e36915afd432540fd4a2fcf5
36dc0645f406a3382102fdf05175eab1f68e3935fd7574adbc3efbee7d0f2d76
befdee
```

`gmac_expected` (4 bytes):

```
20cca5f1
```


---------------------------------------------------------------------------

## 11. Uncertainties

- Regist-key hex bug (`nibble_char`) is only latent if regist keys are ASCII hex (INFERRED, section 2.2).
- No test vectors in the repo for launch spec, ctrl HTTP request, BIG/BANG bytes, or rpcrypt CFB-keystream-of-zeros; derived from the protocol description only.
- The reference never verifies the BANG ECDH signature; whether real consoles always send `HMAC(handshake_key, pub)` is only known from the unit test.
- `key_pos` advance quirk (`size + size % 16`) is replicated from C; whether the console tolerates other schemes is untested.
- The network test was not analysed; skipping it is INFERRED from the failure fallback.
- Keyboard message struct sizes (4.3) inferred from field widths, not from packing pragmas.
- mbedTLS code paths were not compared line by line; the OpenSSL branch was treated as authoritative (shared tests).

## Field notes (live PS5 Pro, fw 14.23)
- `403`, reason `0x80108b13`: returned while the console's Pair Device PIN screen is open. Not in the known reason table. Close the screen and retry.
- About 2 s after ctrl login the console sends an invalid SESSION_ID message, so we fall back to the generated session id.
