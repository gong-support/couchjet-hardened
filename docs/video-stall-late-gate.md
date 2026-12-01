# Video stall: one late frame closes the gate, and it can repeat for 30 s

Status: the late-drop cause is removed in code (branch fc-stall-gate), not yet proven live. A pool drop can still close the gate, and if the pool is dry when the IDR arrives the IDR is dropped too, so a repeat by that route is still possible. Found 2026-11-26 during the bitrate runs. Owners: rp-core (pipeline, IDR pacing), rp-media.

## What the user would see

The picture freezes or stutters for one second or more while the network and the decoder are both fine. In the worst episode only 6–25 of 60 frames per second were shown for 32 seconds.

## Signature

Every episode looks the same in the per-second `rp play` line:

- `dropped late` is 1–3 for the second,
- `gated` is 18–54 for the same second,
- `idr-req` is 2–4 per second,
- `lost` is 0, `errors` is 0, and `decode` stays near 1 ms.

So no packets are lost and the decoder is not slow. The engine itself throws the frames away.

## Episodes seen

All on the test PS5 Pro, 1080p60 H.265, release `rp play`, `RP_MEDIA_MAX_DRAWABLES=3`, rtt 3.7 ms.

| Run | Build | Length | Totals | Notes |
|---|---|---|---|---|
| 25 Mbps, static scene, one Cross press at 5 s | 300b6bb | 32 s (seconds 6–37 of 50) | 68 late, 1119 gated, 103 IDR requests | Started in the second of the press and ended on its own. Stream was about 4 Mbps. |
| 50 Mbps, camera turning | 300b6bb | about 2 s | 1 late, 66 gated, 6 IDR requests | Started as the bitrate ramped from 4 to 15 Mbps. |
| 35 Mbps, static scene, no input | fd625d9 | about 2 s | 4 late, 15 pool, 51 gated, 6 IDR requests | The only episode with slow decode (12.4 ms for that second) and 6 `no-drawable`. |

Sample lines from the 32 s episode:

```
net  59 fps  decoded  53  presented  53  dropped late 0 pool 0 gated 0  ... decode 0.87 ms  lost 0  3.56 Mbps  idr-req 0
net  60 fps  decoded  21  presented  21  dropped late 2 pool 0 gated 44 ... decode 0.95 ms  lost 0  4.01 Mbps  idr-req 3
net  59 fps  decoded   8  presented   8  dropped late 1 pool 0 gated 51 ... decode 1.19 ms  lost 0  4.08 Mbps  idr-req 4
...
net  58 fps  decoded   8  presented   8  dropped late 0 pool 0 gated 45 ... decode 1.01 ms  lost 0  4.02 Mbps  idr-req 3
net  59 fps  decoded  57  presented  57  dropped late 0 pool 0 gated 0  ... decode 0.87 ms  lost 0  4.02 Mbps  idr-req 0
```

## What did not reproduce it

Same build (300b6bb), 40 s each at 25 Mbps: one Cross press at 5 s, no input, and a camera turn all ran clean (0 late, 0 gated, 1–2 IDR requests in total). A button press alone is not the trigger. Because of that, the planned A/B with `enable_dualsense: false` was not run.

## Where the frames are dropped

`crates/rp-core/src/pipeline.rs`, `decode_loop`: a frame is dropped as late when `LATE_DEPTH` (3) or more frames are queued behind it. That drop closes the `IdrGate`, and every frame after it is dropped as gated until the next IDR arrives.

## Hypothesis (unverified)

The loop feeds itself. A late drop closes the gate and asks for an IDR. The IDR is large, so the frames that follow it reach the decode queue in a burst. The queue depth hits 3 again, which is another late drop, another closed gate and another IDR request. That would explain 3–4 IDR requests per second with one late drop each, and why it stops only when the timing happens to line up.

Things to check:

- Whether each late drop in the log directly follows an IDR (log the frame index and `is_idr` on a late drop).
- Whether a depth of 3 is too strict for the burst that follows an IDR. Decode takes about 1 ms, so a queue of 3 clears in 3 ms; dropping costs up to a second.
- Whether a late drop needs to close the gate at all when the dropped frame is not a reference for later ones, or whether decoding through the backlog is cheaper than waiting for an IDR.
- What limits IDR requests to 3–4 per second, and whether asking again while one is already on its way makes it worse.

## Cost of the current behaviour

One late frame costs 18–54 frames. At 60 fps that is 0.3–0.9 s of frozen picture per trigger.

## Fix (2026-11-26, unproven live)

The decoder no longer drops frames for being late. It decodes through whatever is queued; the 8-buffer pool still bounds the queue (so latency and memory), and only a pool drop closes the gate now.

The gate is also positional now. Each queued frame carries the count of drops so far; an IDR opens the gate only for frames with its own count. Before, a pool drop behind a still-queued IDR was cleared when that IDR decoded, so later frames that reference the dropped one reached the decoder and no IDR was requested (`pipeline::tests::a_drop_behind_a_queued_idr_keeps_later_frames_gated` failed with frame 5 submitted). Frames queued before a drop now still decode.

What is proven, by reading the code and by a test with no console:

- The late check ran before the gate check (`pipeline.rs` `decode_loop`), so an IDR taken with 3 or more frames queued behind it was itself dropped as late. The gate only reopens on an admitted IDR, so it stayed shut, and the next IDR request went out 250 ms later (`IdrPacer`). Any IDR that arrives with a burst behind it repeats this.
- `pipeline::tests::bursts_are_decoded_through_and_never_keep_the_gate_shut` feeds one burst of 4 P frames and then three IDRs, each with 3 frames right behind it. Before the fix only frame 0 reached the decoder; after it, all 17 do and nothing is gated.

What the logs show and what is still a guess:

- In the launch.log episode one second has `decoded 0`, `dropped late 4`, `gated 47`, `idr-req 5`. Late drops happened while nothing decoded, so the backlog did not come from slow decoding, and none of those 5 IDR requests produced an admitted IDR.
- In c50.log one late drop, and no other, kept the gate shut for 66 frames (about 1.1 s) across 5 IDR requests. So even a single drop costs about a second before an IDR gets through, which is why dropping is worse than decoding a short backlog.
- Whether those late drops hit the requested IDRs, and why frames arrive 4 at a time (network bunching after a large IDR, or the decode thread stalling), is not proven. The assembler's own IDR retry (`rp-proto` `frame.rs`) only runs after a loss, and `lost` is 0, so it plays no part here.
- A drop that closes the gate is now logged on stderr as `rp-core: frame N dropped before decode (no free buffer, Q queued), is_idr Some(..); gated until the next IDR`. Further drops while it is closed are only counted (`pool`), so the receive thread logs at most once per admitted IDR.

To prove it live: rerun, at 25 Mbps, the static scene with one Cross press (the launch run) for 50 s. Expect `dropped late 0` every second, `gated` 0 unless a logged pool drop comes first, `idr-req` 0 after the first second, and `arrival->presented` staying near 2-4 ms.

Tradeoff: the worst-case backlog is the whole pool, 8 frames (was 3): about 133 ms at 60 fps and 267 ms at 30 fps, reached only when the decoder is slower than the frame rate for a sustained stretch. A full pool then drops a frame and recovery starts at the next IDR. The presenter still shows the newest decoded frame.

