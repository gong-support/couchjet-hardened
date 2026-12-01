# Ideas

## Done
| Idea | Our crate |
|---|---|
| SRCH/WAKEUP discovery on UDP 9302 (PS5) / 987 (PS4), local ports 9303–9319 | `rp-proto::discovery` ✅ |
| Unicast discovery sweep across subnets, for networks where broadcast doesn't reach the console (VLANs, mesh Wi-Fi, VPN) | `rp-proto::discovery::discover_sweep` ✅ |
| Accept PSN servers that send only their leaf certificate. We use the OS verifier, which fetches missing intermediates | `rp-psn` (ureq `platform-verifier`) ✅ |

## Protocol behaviour the console expects
| Idea | Our crate |
|---|---|
| Registration (PIN → regist key + RP key) | `rp-proto::regist` |
| Session handshake over HTTP, ECDH key exchange, GCM stream crypto | `rp-proto::session` |
| Takion transport (reliable + unreliable channels over UDP) | `rp-proto::takion` |
| Per-frame Reed-Solomon FEC recovery | `rp-media::frame` |
| Report corrupt frame ranges; optional IDR request when FEC fails | `rp-media::frame` |
| Congestion report every 200 ms (received/lost), clamped to a max loss | `rp-core::congestion` |
| Feedback/controller state stream, gyro/motion, touchpad | `rp-input` |
| DualSense haptics + adaptive triggers passthrough | `rp-input` |
| PSN remote play via UDP holepunching (off-LAN) | later, `rp-proto::remote` |
| Wake console on resume, inhibit sleep while streaming | app shell |

## Next
| Idea | Notes |
|---|---|
| STUN client and NAT check for remote play away from home | Port spec in progress. Prerequisite for the holepunch flow in `docs/architecture.md` |
| Companion pairing: the device shows a 4-digit code, and PSN sign-in finishes on a phone or computer | Fits Apple TV, where typing a PSN login is painful. Could pair over Bonjour from an iPhone |
| Input latency tuning | Check the send cadence in `rp-core` before changing it |
| Haptics, gyro source selection, remappable buttons | DualSense features on other controllers |
| Turn the console off when the stream ends | Small setting |

## Skip
| Idea | Why |
|---|---|
| In-app WireGuard | macOS and iOS have system VPNs |
| deko3d renderer and FSR 1.0 | Switch-only GPU API. FSR is already specced in `feature-specs.md` |
| Trophies, updater, settings UI | Product extras, not protocol |

## Design choices for lowest latency
| Area | Approach |
|---|---|
| Threads | Event-driven: a send happens when input changes, not on a timer. Lock-free queues between real-time threads |
| Video | Native per-platform zero-copy: VideoToolbox→Metal, D3D11VA→D3D11, VAAPI→Vulkan dmabuf |
| Congestion | The same report to the console, plus adaptive bitrate on our side from loss, jitter and decode time |
| UI | One card, one Play button, auto-tuning; settings in a single sheet |
| Stats | Always-available overlay: end-to-end latency estimate, decode ms, jitter, loss |

## Latency wins in the Takion spec
1. **Drop the video reorder wait.** A reorder queue for video AV packets holds every later packet for up to 16 ms when one is missing. Frame assembly places units by `unit_index`, so ordering isn't needed. We hand each packet straight to the frame assembler and flush as soon as FEC has enough units. Complete frames already flush immediately, so the gain is on lossy links: up to 16 ms per gap. Decryption is positional (it decrypts at `key_pos + 16`), so out-of-order handling is safe.
2. **A deadline for stalled frames.** Without one, an incomplete frame is only given up when the next frame starts. We add a deadline, and on miss we send the corrupt-frame report and an IDR request at once. **Field result:** the PS5 spreads a frame's packets across most of the frame interval (a 17-packet frame took about 14.5 ms), so a deadline shorter than one frame drops every frame. The default is now 2 frame intervals (`rp stream --deadline-ms`). The real win is on loss: we give up about 33 ms after the first unit, instead of waiting indefinitely for the next frame.
3. **Audio prefill.** A fixed prefill of 3 frames adds delay. We use an adaptive prefill driven by measured jitter.
4. **No per-packet malloc or memset, and no decode on the socket thread** (listed in spec §6).
