# Windows client: plan

Status: plan, 2026-11-29. Parked: nobody here has a Windows PC on the PS5's network. Nothing below has run on Windows hardware.

## Goal

A Windows app as good as the Mac one, plus frame generation on the PC's GPU (a 30 fps game shown at 60). It is judged by the lag test (`docs/feature-specs.md`), like every other platform.

## What already exists

- Video: `crates/rp-media/src/windows/` (Media Foundation decoder MFT → D3D11 texture → our own flip-model swap chain with a waitable object, maximum frame latency 1). It is designed in `docs/windows-video-backend.md` and wired in by c3940b8. It has never run on Windows.
- Audio: `rp-audio` plays through cpal, which uses WASAPI on Windows.
- Frame pacing and repeat detection, shared by all platforms: `rp-media/src/pace.rs`, `dedup.rs`. Only the frame interpolator is Apple-specific (`apple/framegen.rs`, VideoToolbox).
- Missing: an app, controller input, `rp play` on Windows (macOS-only today, `rp-cli/src/play_cmd.rs`), and a Windows frame interpolator.

## Decisions (checked against the docs, 2026-11-29)

- **No Android-on-Windows route.** Microsoft removed the Windows Subsystem for Android from the Store on 2025-03-05 and no longer supports it.
- **The game gets its own window**, as on the Mac, using rp-media's HWND flip-model swap chain. Don't put the video in a WinUI `SwapChainPanel`. That needs a composition swap chain, which must be `FLIP_SEQUENTIAL` with `DXGI_SCALING_STRETCH` ([CreateSwapChainForComposition](https://learn.microsoft.com/en-us/windows/win32/api/dxgi1_2/nf-dxgi1_2-idxgifactory2-createswapchainforcomposition)), and the docs don't say whether tearing presents work there.
- **Frame generation:**
  - **NVIDIA, first:** NVIDIA Optical Flow SDK FRUC (`NvFRUC.dll`). It interpolates between two plain NV12/ARGB frames and needs no game motion vectors. It takes D3D11 textures or CUDA, needs Turing (RTX 20) or newer, and driver 511.65 or later ([FRUC guide](https://docs.nvidia.com/video-technologies/optical-flow-sdk/nvfruc-programming-guide/index.html)). It plugs in where VideoToolbox does in `framegen.rs`, with the same pacing rules: only when the game renders 30, never across a cut, HUD restored.
  - **Not usable:** FSR 3/4 frame generation, which relies on the game's motion vectors and the upscaler's internal surfaces ([GPUOpen](https://gpuopen.com/manuals/fidelityfx_sdk/techniques/super-resolution-interpolation/)), and DLSS FG (not checked; assumed the same).
  - **Zero-code baseline:** driver or app frame gen on our window: NVIDIA Smooth Motion (RTX 40 and newer), AMD AFMF 2 (RX 6000 needs exclusive fullscreen, RX 7000 also borderless), Lossless Scaling (windowed and borderless). Measure these with the lag test as the bar to beat.
  - **Later:** our own D3D11 compute interpolator for AMD and Intel.
- **Controllers:** GameInput (Microsoft's current API, NuGet `Microsoft.GameInput`). DualSense adaptive triggers and lightbar only come through Microsoft's `DualSenseHelper.h`, which sends raw output reports in the USB format. Bluetooth needs our own HID reports (we already build them for the Mac).
- **Library window, undecided:**
  - **Pure Rust:** one language, but much of the UI is hand-built.
  - **WinUI 3 in C#:** a native Windows look. The binding generator `uniffi-bindgen-cs` v0.12 targets UniFFI 0.32, but `rp-ffi` pins 0.33 ([releases](https://github.com/NordSecurity/uniffi-bindgen-cs/releases)), so it waits for a release or a pin.
  - **Slint:** a Rust UI toolkit; the glossy backdrop shader needs a workaround.
  
  Decide when phase 3 starts.

## Phases

0. **Without Windows hardware (can start now).**
   - Cross-check from the Mac with `cargo xwin check --target x86_64-pc-windows-msvc -p rp-media -p rp-audio`.
   - Add a GitHub Actions `windows-latest` job running `cargo test -p rp-media` (unit tests only; no GPU there).
   - Exit: the Windows code can't silently break.
1. **Decoder on a cloud GPU VM** (AWS or Azure Windows instance with an NVIDIA GPU, recorded stream clips, no PS5).
   - Run PR 1's held-frames test from `windows-video-backend.md`: the output for access unit n arrives before n+1 is submitted, on H.264 and HEVC.
   - Log decode ms per frame and the software-decode count.
   - Exit: the MFT is 1-in/1-out, or we switch to the FFmpeg d3d11va escape hatch.
2. **`rp play` on Windows (needs a PC on the PS5's network).**
   - Present through `MfSink::with_hwnd`, input through GameInput, audio through cpal.
   - Exit: the lag test shows decoded-to-glass time within budget, 0 drops over 30 s, a held controller works, and rumble works.
3. **Frame generation.**
   - NvFRUC behind the existing `pace.rs` rules, with an `RP_MEDIA_FRAMEGEN` switch as on the Mac.
   - Check the redistribution terms in the SDK licence before shipping the DLL.
   - Exit: a 30 fps game shown at 60, with the added delay measured and below the Smooth Motion and AFMF baselines.
4. **The app.** Library window with the Mac's screens and backdrop (HLSL port of `Gloss.swift`), the stream window, PSN sign-in and pairing.
5. **Polish.** HDR (PR 4 in the backend doc), FSR 1 upscale (PR 6), and an own-compute interpolator for non-NVIDIA GPUs.

## Open questions

- NvFRUC licence: can we ship `NvFRUC.dll` with the app?
- Does `DXGI_PRESENT_ALLOW_TEARING` behave on our HWND swap chain under Windows 11's compositor with a borderless window? Measure in phase 2.
- How common is the missing HEVC extension on stock Windows? The backend doc's probe reports it.
