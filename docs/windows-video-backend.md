# Windows video backend for rp-media: proposal

Status: proposal, 2026-11-26. Read-only research; no repo files changed.
Scope: the Windows `VideoSink` (decode + present) in `crates/rp-media`, mirroring `crates/rp-media/src/apple/`.

**Biggest risk:** Media Foundation's 1-in/1-out low-latency behaviour is unproven. The docs promise "one input sample shall produce one output sample" with `CODECAPI_AVLowLatencyMode`, but nobody has measured it on this decoder with our streams. If the MFT holds frames, the whole latency story of this design fails. PR 1's held-frames test (output for AU n is available before AU n+1 is submitted, on H.264 and HEVC) settles it before any presenter work starts. If it fails, the escape hatch is FFmpeg d3d11va on our own D3D11 device (section 2c); raw `ID3D11VideoDecoder` is the last resort (section 2b).

Tags: **[docs]** = read today in the cited official page or in the crate's source/docs. **[src]** = read in the crate's source in the local cargo registry. **[verify]** = not confirmed in an official source; check before building on it.

---

## 0. TL;DR

**Decode** with the in-box Media Foundation decoder MFT (H.264 `CLSID_CMSH264DecoderMFT`, HEVC via `MFTEnumEx`). Drive it synchronously from the decode thread (`ProcessInput`/`ProcessOutput`), with a D3D11 device handed over through `IMFDXGIDeviceManager` and `CODECAPI_AVLowLatencyMode` set. Decoded frames come back as `IMFSample`s whose buffer is an `IMFDXGIBuffer`. That buffer gives an `ID3D11Texture2D` (NV12 or P010) plus an array-slice index. No CPU copy is needed. A sample whose buffer is *not* an `IMFDXGIBuffer` means the MFT silently fell back to software decode; we count it (`software_decode_samples`) rather than hide it. The D3D11 device is created on the adapter that owns the window's output.

**Present** on our own D3D11 flip-model swap chain on the HWND:
- `FLIP_DISCARD`, 2 buffers, `FRAME_LATENCY_WAITABLE_OBJECT` with `SetMaximumFrameLatency(1)`.
- Default: `ALLOW_TEARING` with `Present(0, DXGI_PRESENT_ALLOW_TEARING)` where supported. Tearing is a swap-chain capability, not VRR; whether the display does VRR is a separate property. A "smooth" option uses `Present(1, 0)` instead.
- Always wait on the frame-latency waitable object before `Present`, because the device lock is shared with decode and a blocked `Present` would stall it.
- One HLSL pass converts YUV to RGB from two SRVs (R8/R8G8 or R16/R16G16) straight on the decoder's texture, cropped to the display aperture (for example 1080 visible rows of 1088 coded). SRVs are cached per (texture, slice).

**HDR:** P010 → `R10G10B10A2_UNORM` + `SetColorSpace1(RGB_FULL_G2084_NONE_P2020)`. That is a PQ passthrough: matrix only, no EOTF math.

**Not now:**
- wgpu. It has no D3D11 backend, and its import path is HAL-level unsafe glue.
- D3D12. More work, and gives no latency gain we can name from the docs.
- Raw `ID3D11VideoDecoder`. Last resort only: we would have to write our own HEVC slice/DPB parser.
- FFmpeg d3d11va. Not the primary path, but it is the escape hatch if the MFT holds frames or is missing: FFmpeg's d3d11va decoder on *our own* D3D11 device, built LGPL and dynamically linked.

---

## 1. What the backend must fit (from the repo)

- `crates/rp-media/src/lib.rs:158-196` `VideoSink`:
  - `configure(codec, header) -> VideoFormat`
  - `submit(au, frame_index, is_idr, arrival)`
  - `request_idr()`, `stats()`, `set_presenting(on)`
- `SinkStats` (`lib.rs:203-269`) counts copies (`frame_copies`, "0 by construction"), drops by cause (`dropped_superseded`, `dropped_no_drawable`, …) and the arrival→decoded→presented→glass timings.
- Apple shape (`crates/rp-media/src/apple/mod.rs:1-49`):
  1. Submit copies the AU once into a pooled input buffer.
  2. Hardware decode runs asynchronously.
  3. The output callback presents at once if a drawable is free; otherwise it parks the frame, newest wins.
  4. The presented-handler draws the parked frame.
  5. `window.rs` is a bare window for the CLI and examples; the real app hands over only the surface.
- `docs/architecture.md`:
  - ADR-4 says "On Windows it is D3D11VA → a shared texture"; §4 matrix says "D3D11VA / D3D11 flip-model".
  - ADR-4 keeps FFmpeg/openh264 as a *software* debug fallback only.
  - Hot-path rules: no alloc/locks/logging; MMCSS on Windows.
- `docs/feature-specs.md`:
  - HDR row for Windows: `GetDesc1`, `IsCurrent`, R10G10B10A2 + G2084, no `SetHDRMetaData`.
  - Lag test on Windows: "DXGI `GetFrameStatistics` [verify]".
  - FSR 1 runs in "our own D3D11 present pass".

This proposal keeps those decisions. It refines "D3D11VA" to mean "MF decoder MFT, which uses D3D11 video decode underneath". Section 2b explains why we do not drive `ID3D11VideoDecoder` ourselves.

---

## 2. Decode options

### 2a. Media Foundation decoder MFT + D3D11 (recommended)

Facts **[docs]**:

- **Input format.** H.265 MFT input is `MFVideoFormat_HEVC`: "H.265 bitstream with start codes … It assumes one frame per sample". "Input data must conform to Annex B … The data must include the start codes" ([HEVC MFT](https://learn.microsoft.com/en-us/windows/win32/medfound/h-265---hevc-video-decoder)). H.264 is the same with `MFVideoFormat_H264` ([H.264 MFT](https://learn.microsoft.com/en-us/windows/win32/medfound/h-264-video-decoder)).
  - Our AUs are Annex-B already. Unlike VideoToolbox there is **no AVCC conversion**, so submit is one memcpy into a recycled `IMFMediaBuffer`.
- **HEVC MFT.**
  - Outputs `MFVideoFormat_NV12` and `MFVideoFormat_P010`.
  - Profiles: Main, Main Still Picture, Main10.
  - Max 4096×2304.
  - "supports DX11 and DX12 DXVA, but not DXVA version 2 or DXVA version 1".
  - "For input media type, the decoder expects the source to set the correct Profile … if the content is going to be 10bit, input media type should specify the profile as Main10."
  - Attributes include `CODECAPI_AVLowLatencyMode` and `MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT`.
  - Created via `MFTEnum`/`MFTEnumEx`.
  - DLLs: `hevcdecoder.dll`, `hevcdecoder_store.dll` ([HEVC MFT](https://learn.microsoft.com/en-us/windows/win32/medfound/h-265---hevc-video-decoder)).
- **H.264 MFT.**
  - Baseline/Main/High "up to level 5.1".
  - "The maximum guaranteed resolution for DXVA acceleration is 1920 × 1088 pixels; at higher resolutions, decoding is done with DXVA, if it is supported by the underlying hardware, otherwise … software."
  - Has `CODECAPI_AVLowLatencyMode` (Windows 8+), whose type in this decoder is `VT_UI4`, not `VT_BOOL`.
  - Created via `CoCreateInstance(CLSID_CMSH264DecoderMFT)` ([H.264 MFT](https://learn.microsoft.com/en-us/windows/win32/medfound/h-264-video-decoder), [AVLowLatencyMode](https://learn.microsoft.com/en-us/windows/win32/medfound/codecapi-avlowlatencymode)).
- **Low-latency mode.** "one input sample shall produce one output sample", with no added sample delay from reordering ([CODECAPI_AVLowLatencyMode](https://learn.microsoft.com/en-us/windows/win32/medfound/codecapi-avlowlatencymode)). `MF_LOW_LATENCY` has the same GUID and is set on an MFT through `IMFTransform::GetAttributes` ([MF_LOW_LATENCY](https://learn.microsoft.com/en-us/windows/win32/medfound/mf-low-latency)). This matches VideoToolbox's `RealTime` + 1-in-1-out behaviour on paper. It is documented, not measured, and it is the biggest risk in this design. PR 1 asserts it (output for AU n is available before AU n+1 is submitted) and logs per-frame decode ms for H.264 and HEVC.
- **D3D11 hookup** ([Supporting D3D11 decoding in MF](https://learn.microsoft.com/en-us/windows/win32/medfound/supporting-direct3d-11-video-decoding-in-media-foundation)):
  - The pipeline (us) sends `MFT_MESSAGE_SET_D3D_MANAGER` with an `IMFDXGIDeviceManager`.
  - The MFT advertises `MF_SA_D3D11_AWARE`.
  - The MFT allocates "a 2D texture array" with `D3D11_BIND_DECODER` "and any bind flags set through the `MF_SA_D3D11_BINDFLAGS` attribute in the output stream attributes".
  - It wraps each slice with `MFCreateDXGISurfaceBuffer` and sets `MFT_OUTPUT_STREAM_PROVIDES_SAMPLES`.
  - The doc recommends `ID3D10Multithread::SetMultithreadProtected(TRUE)` on the device.
  - If no hardware config is found, the MFT returns `MF_E_UNSUPPORTED_D3D_TYPE` and falls back to software.
  - **Silent software decode.** A fallback can also be silent: output samples whose buffer is not an `IMFDXGIBuffer` are CPU memory. Check every output sample, count them in a `software_decode_samples` stat, and surface it in the lag test. Whether the MFT can also decode in software while still returning `IMFDXGIBuffer` samples is a check for PR 1.
- **Bind-flag hint.** `MF_SA_D3D11_BINDFLAGS` is a *hint*: "The MFT should attempt to honor the setting … If that is not possible, the MFT can ignore the attribute" ([MF_SA_D3D11_BINDFLAGS](https://learn.microsoft.com/en-us/windows/win32/medfound/mf-sa-d3d11-bindflags)).
- **Getting the texture.** `IMFDXGIBuffer::GetResource` (query the surface for an interface, i.e. `ID3D11Texture2D`) and `GetSubresourceIndex` give the texture and slice with no copy ([IMFDXGIBuffer](https://learn.microsoft.com/en-us/windows/win32/api/mfobjects/nn-mfobjects-imfdxgibuffer)).
- **Shader views on the planes.**
  - NV12 SRVs: luma `R8_UNORM`, chroma `R8G8_UNORM`.
  - P010: `R16_UNORM` / `R16G16_UNORM`, 10 bits in the high bits ("runtime does not enforce whether the lowest 6 bits are 0").
  - Sources: [DXGI_FORMAT](https://learn.microsoft.com/en-us/windows/win32/api/dxgiformat/ne-dxgiformat-dxgi_format).

**Zero-copy recipe.**
1. Before `SetOutputType`, set `MF_SA_D3D11_BINDFLAGS = D3D11_BIND_DECODER | D3D11_BIND_SHADER_RESOURCE` on `GetOutputStreamAttributes(0)`.
2. On every output sample, check the texture's `D3D11_TEXTURE2D_DESC.BindFlags`.
3. If `SHADER_RESOURCE` is present, create two SRVs on that array slice (`Texture2DArray` SRV, `FirstArraySlice = index`) and draw. **0 copies.** The MFT recycles a fixed pool of slices, so cache the SRV pair per (texture, slice) and reuse it instead of creating views per frame.
   - Crop to the display aperture, not the coded size: for example 1080 visible rows out of 1088 coded. Take the rectangle from the output type's aperture attributes or the SPS crop window (check in PR 2 which one the MFT reports) and apply it as texture-coordinate bounds in the shader, so the bottom 8 coded rows are never shown.
4. If the MFT ignored the hint, do one `CopySubresourceRegion` into our own NV12/P010 texture that has SRV binding. That is a **GPU copy, still no CPU copy.** Count it in a new `gpu_copies` stat so the lag test shows it.

**Recovery and sizing.**
- `MF_E_TRANSFORM_STREAM_CHANGE` from `ProcessOutput` means a renegotiation (documented in the H.264 page). Handle it like VideoToolbox's in-band format change: re-set the output type and count `sessions_created`.
- Hold the sample (its `IMFSample` ref) while it is parked or presenting. The MFT recycles surfaces through `IMFTrackedSample`. Keep `MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT` modest, for example DPB + 3, so a parked frame never starves the decoder.
- **Device ownership.** The D3D11 device lives on the adapter that owns the window's output (the max-overlap output from section 5, then its adapter). The decoder is headless in PR 1, so PR 1 takes the adapter as a parameter and PR 2 passes the window's. `DXGI_ERROR_DEVICE_REMOVED` (from `Present`, or from decode) and moving the window to a monitor on another adapter share one path: drop parked samples, recreate the device, call `ResetDevice` on the device manager, rebuild the swap chain and SRV cache, reconfigure the MFT, and `request_idr()`. Count it in `sessions_created`.

**HEVC availability [docs + verify].**
- Microsoft Learn's HEVC MFT page lists `hevcdecoder_store.dll` among the DLLs but **does not** state when the Store "HEVC Video Extensions" package is required. I found no Learn page that does.
- Secondary sources say it is missing on some builds: Mozilla bug [1963910](https://bugzilla.mozilla.org/show_bug.cgi?id=1963910) and Adobe's [HEVC decoding on Windows](https://helpx.adobe.com/premiere-elements/using/hevc-decoding-on-windows.html), which lists it as a paid Store item. A comment in the Mozilla bug contradicts this, and Microsoft publishes no list.
- **Design consequence:** detect at runtime and never assume. The probe, the codec capabilities and the startup-failure handling all land in PR 1.
  1. `MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER, {Video, HEVC}, {Video, NV12/P010})`. Do **not** pass `MFT_ENUM_FLAG_HARDWARE`: hardware MFTs are always async, which breaks the synchronous design. The in-box MFT is a sync MFT that uses D3D11 underneath. Confirm the flag semantics against the `MFTEnumEx` docs in PR 1.
  2. If none is found, report decoder caps (H.264 only) so rp-core asks the console for H.264.
  3. The UI then says, in plain language, "Install HEVC Video Extensions from the Microsoft Store for HDR and 4K".
- **No Media Foundation at all.** Windows N editions ship without Media Foundation. `MFStartup` failure (or the media DLLs failing to load) must not crash the app: the sink reports "no decoders" in caps, and the UI shows a plain-language message. Checks for PR 1: that statically linking the MF import libraries does not stop the process starting on an N edition (if it does, load them lazily), and the correct Microsoft package name for the message.

**4K with H.264 [verify].** The in-box H.264 MFT is documented "up to level 5.1". 2160p60 is usually a level 5.2 stream (from memory, not verified). Treat 4K as HEVC-only on Windows until a real PS5 4K H.264 stream is tested.

### 2b. `ID3D11VideoDecoder` directly (DXVA): last resort

- You get the same hardware, with no MFT layer between submit and `DecoderEndFrame`. The MF doc shows exactly what the MFT does internally: `DecoderBeginFrame` → `GetDecoderBuffer`/`SubmitDecoderBuffers` (picture params, slice control, bitstream) → `DecoderEndFrame` ([Supporting D3D11 decoding in MF](https://learn.microsoft.com/en-us/windows/win32/medfound/supporting-direct3d-11-video-decoding-in-media-foundation)). "Direct3D 11 uses the same data structures as DXVA 2.0" (same page).
- **The cost.** We would fill DXVA `PicParams`/slice structures ourselves. For HEVC that means full PPS and slice-header parsing, short-term and long-term reference picture sets, and DPB and POC management. `rp-media/src/sps.rs` parses only what the sink needs today.
- That is several thousand lines, plus driver quirks per vendor, to save an unknown and possibly zero amount of time.
- **When to revisit:** only if PR 1's held-frames test fails (or the lag test shows the MFT holding a frame, decoded time ≫ hardware decode time, with low-latency mode on) **and** FFmpeg d3d11va (section 2c) also holds frames or cannot be shipped. FFmpeg d3d11va is the escape hatch; this is the last resort.
- The D3D12 equivalent (`ID3D12VideoDecoder`) has the same parsing burden, and "the application manages the reference frames" ([D3D12 video overview](https://learn.microsoft.com/en-us/windows/win32/medfound/direct3d-12-video-overview)).

### 2c. FFmpeg with d3d11va via `ffmpeg-next` / `rsmpeg`: the escape hatch

Crate facts (versions from `cargo search`, 2026-11-26):
- `ffmpeg-next = "9.1.0"` (its crate root page calls it an "FFmpeg 4 compatible fork"). Features include `static`, `build` (implies `static`), `build-license-gpl`, `build-license-version3`, `build-license-nonfree` ([features](https://docs.rs/crate/ffmpeg-next/9.1.0/features)). The crate root does not mention hwaccel or d3d11va, so hardware contexts need raw `ffmpeg-sys-next` (`9.1.1`) calls **[docs: absence]**.
- `rsmpeg = "0.18.0+ffmpeg.8.0"` targets FFmpeg 8.0. Its root docs do not mention hwcontext or linking mode ([rsmpeg](https://docs.rs/rsmpeg/0.18.0+ffmpeg.8.0/rsmpeg/)) **[docs: absence]**.
- FFmpeg's d3d11va decoder "requires a single array texture" and creates one decoder output view per slice. That is the same texture-array-plus-index shape as MF ([AVD3D11VAFramesContext](https://ffmpeg.org/doxygen/trunk/structAVD3D11VAFramesContext.html), [hwcontext_d3d11va.h](https://ffmpeg.org/doxygen/trunk/hwcontext__d3d11va_8h.html)). The AVFrame `data[0]`/`data[1]` layout is not on those pages **[verify]**.

Licensing (we are AGPL-3.0-only):
- FFmpeg is "LGPL version 2.1 or later". If GPL parts are used, "the GPL applies to all of FFmpeg". The compliance checklist says "Use dynamic linking (on windows, this means linking to dlls)" ([ffmpeg.org/legal](https://ffmpeg.org/legal.html)).
- LGPL-2.1 §3 lets a recipient convert a copy to the ordinary GPL v2 "or a newer version … if you wish". §6 allows static combination only with relinking materials (6a) or a shared-library mechanism (6b) ([LGPL-2.1](https://opensource.org/license/lgpl-2-1)).
- AGPLv3 §13 gives "permission to link or combine any covered work with a work licensed under version 3 of the GNU General Public License" ([AGPL-3.0](https://opensource.org/license/agpl-v3)).
- The likely chain: LGPL-2.1+ → GPLv3 → combinable with AGPLv3. Static linking is then legally possible, because our whole source is already public under AGPL, which satisfies the relinking spirit of 6a. GPL-enabled builds (`--enable-gpl`, GPLv2+) also go via GPLv3.
- **I could not load gnu.org's compatibility matrix (connection closed three times), so treat this chain as [verify] with counsel.**
- `build-license-nonfree` (for example fdk-aac) would make the binary undistributable. Never enable it.
- Simplest compliant shape: **dynamic DLLs from an LGPL-only build, no `--enable-gpl`**. It is also the smallest attack surface.
- Patents: FFmpeg's legal page notes H.264 may involve patents. The in-box MS decoders avoid shipping our own codec implementation. HEVC patent exposure is not covered on that page **[verify]**.

Role: the escape hatch. If PR 1's held-frames test shows the MFT buffering, or the HEVC MFT is missing on too many machines, we decode with FFmpeg's d3d11va on *our own* D3D11 device (the same device and adapter the presenter uses), behind the same `VideoSink`, and the presenter is unchanged because it still receives (texture, slice). It also covers a software decoder per ADR-4. It is not the primary path, because it adds a large native dependency to the Windows build and its hwaccel path is unsafe FFI with no safe wrapper. Checks before relying on it: that FFmpeg accepts a caller-supplied `ID3D11Device` (the hwcontext header suggests so, but confirm), and that its low-delay flags give 1-in/1-out.

---

## 3. Present options

### 3a. Our own D3D11 flip-model swap chain (recommended)

Facts **[docs]**:

- **Flip model and DirectFlip.** Flip model (`FLIP_SEQUENTIAL`/`FLIP_DISCARD`) is required for good performance. "DirectFlip", "panel fitters" and "MPO" can bypass DWM composition. In "Independent Flip" mode "you can get down to 1 frame of latency" with the waitable object. `ALLOW_TEARING` "can enable even lower latency than the waitable object, even in a window on systems with multi-plane overlay support". Flip model also needs ≥2 buffers and re-binding the back buffer after each Present ([use flip model](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/for-best-performance--use-dxgi-flip-model)).
- **Waitable swap chain.** Create with `DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT`; the flag can't be changed in `ResizeBuffers`. Set latency with `IDXGISwapChain2::SetMaximumFrameLatency`; the default for waitable chains is 1, which "results in the least possible latency". Wait on `GetFrameLatencyWaitableObject()` before rendering every frame ([DXGI 1.3 latency](https://learn.microsoft.com/en-us/windows/uwp/gaming/reduce-latency-with-dxgi-1-3-swap-chains)).
- **Tearing is not VRR.** Tearing is a swap-chain capability that lets `Present` skip waiting for the next vblank. VRR is a property of the display. The VRR page says VRR needs tearing enabled, so tearing is the precondition, not the same thing. We default to tearing and do not promise VRR.
  - Check `IDXGIFactory5::CheckFeatureSupport(DXGI_FEATURE_PRESENT_ALLOW_TEARING)`.
  - Create with `DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING`, and pass the same flag to `ResizeBuffers`.
  - `DXGI_PRESENT_ALLOW_TEARING` "can only be used with sync interval 0". Pass it when the app is "in a windowed mode - including border-less fullscreen".
  - Works on D3D11 and D3D12 flip swap effects ([VRR displays](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/variable-refresh-rate-displays)).
- **Glass time.** `GetFrameStatistics` works only for flip-model or full-screen chains. "Statistics are not reliable in many multiple monitor scenarios". It "may be necessary to call DwmFlush before frame statistics are updated on systems that support Hardware Flip Queue" ([GetFrameStatistics](https://learn.microsoft.com/en-us/windows/win32/api/dxgi/nf-dxgi-idxgiswapchain-getframestatistics)). So the lag test's Windows glass time needs the same "n/a below 90% coverage" rule as Apple, and PresentMon-style ETW is a possible cross-check **[verify]**.

Design, mirroring Apple's park-newest scheme:

```
submit(au)                     decode thread (MMCSS "Playback"/"Games" [verify task name])
  memcpy AU → recycled IMFMediaBuffer → IMFSample → ProcessInput
  loop ProcessOutput until MF_E_TRANSFORM_NEED_MORE_INPUT
    sample → IMFDXGIBuffer? (not one → software_decode_samples++)
           → (ID3D11Texture2D, slice)                            "decoded"
    park sample in a 1-slot mailbox (replace → dropped_superseded), signal present thread

present thread
  wait for mailbox signal, then ALWAYS WaitForSingleObjectEx(waitable, ...)
  → take newest parked sample → cached SRVs → draw → Present        "presented"
      default:  Present(0, DXGI_PRESENT_ALLOW_TEARING)
      smooth:   Present(1, 0)
```

- Two buffers, `SetMaximumFrameLatency(1)`, `FLIP_DISCARD`, swap-chain format `B8G8R8A8_UNORM` for SDR, `R10G10B10A2_UNORM` for HDR.
- **Present modes.** Default is `Present(0, DXGI_PRESENT_ALLOW_TEARING)` when `CheckFeatureSupport` says tearing is supported. A user-visible "smooth" option uses `Present(1, 0)`. Where tearing is unsupported, `Present(1, 0)` is the only mode. This is the architecture doc's "present on decode-complete" default, with display-link pacing as the smooth option; we make no VRR claim.
- **Always wait on the waitable object before `Present`.** The D3D11 device lock is shared with decode (the MFT uses the same device through the device manager, with multithread protection on), so a `Present` that blocks on a full queue would stall decode. Waiting first keeps `Present` non-blocking.
- The D3D11 immediate context is single-threaded, so all draws and `Present` happen on the present thread; the decode thread only parks and signals. This keeps D3D draw work off the decode thread and matches the hot-path "no locks" rule. It costs at most one thread wake, and the lag test should measure that cost.
- **Adapter and device loss.** The device is created on the adapter that owns the window's output (max-overlap output, section 5). `DXGI_ERROR_DEVICE_REMOVED` from `Present`, and the window moving to a monitor on another adapter, both take the rebuild path in section 2a (device, device manager, swap chain, SRV cache, MFT, IDR).
- **Crop and SRVs.** The shader samples only the display aperture (for example 1080 of 1088 coded rows), and SRVs are cached per (texture, slice); see the zero-copy recipe in section 2a.
- `set_presenting(false)`: keep decoding, skip draws, count `skipped_hidden`. Same as Apple.
- Surface handle: HWND, through the rp-ffi raw side channel (ADR-1). `window.rs`: a bare Win32 window for `play_clip`, mirroring `apple/window.rs`.

### 3b. wgpu

- `wgpu = "30.0.2"` (same for `wgpu-hal`/`wgpu-types`).
- **No D3D11 backend.** The `Device` page names hal APIs Vulkan, Metal, Dx12 and Gles only ([wgpu Device](https://docs.rs/wgpu/30.0.2/wgpu/struct.Device.html)). The MF decoder's D3D11 textures therefore cannot be used directly. You would need one of:
  - (i) a D3D11 → D3D12 shared NT handle, then `ID3D12Device::OpenSharedHandle`, then `wgpu_hal::dx12::Device::texture_from_raw(ID3D12Resource, …)` [src: wgpu-hal 30.0.1 `src/dx12/device.rs:465`], then `wgpu::Device::create_texture_from_hal` (`wgpu_core` feature, `unsafe`) ([wgpu Device](https://docs.rs/wgpu/30.0.2/wgpu/struct.Device.html)), plus cross-API fence synchronisation; or
  - (ii) the Vulkan backend's `texture_from_d3d11_shared_handle` (needs `VK_KHR_external_memory_win32`) [src: `src/vulkan/device.rs:453`].
  Both are zero-copy in theory, but they are HAL-level unsafe glue with cross-device synchronisation that we would own.
- NV12/P010 textures: `TEXTURE_FORMAT_NV12` / `TEXTURE_FORMAT_P010`, "DX12 and Vulkan", native only. `EXTERNAL_TEXTURE` is "DX12 and Metal", "implementation is currently in-progress" ([wgpu Features](https://docs.rs/wgpu/30.0.2/wgpu/struct.Features.html)).
- Latency knobs:
  - `desired_maximum_frame_latency` defaults to 2; on DX12 it "Calls `IDXGISwapChain2::SetMaximumFrameLatency`" ([SurfaceConfiguration](https://docs.rs/wgpu/30.0.2/wgpu/type.SurfaceConfiguration.html)).
  - `PresentMode::Mailbox` is DX12-supported, `Immediate` works on "most platforms except older DX12", and `Fifo` is "approximately 3 frames long" ([PresentMode](https://docs.rs/wgpu/30.0.2/wgpu/enum.PresentMode.html)).
  - In source, the DX12 surface always creates `FLIP_DISCARD` with `FRAME_LATENCY_WAITABLE_OBJECT` and sets `ALLOW_TEARING` when supported [src: `src/dx12/mod.rs:1477-1538`]. So wgpu's DX12 present is essentially the 3a recipe.
- HDR: `SurfaceColorSpace::Bt2100Pq` is supported on "DX12 (on `Rgb10a2Unorm`)" and sets "only the PQ color space", not ST 2086 metadata [src: `wgpu-types-30.0.1/src/surface.rs:335-348`].
- **Linux reuse is smaller than it looks.** Linux decode is VAAPI/Vulkan Video → DMA-BUF (ADR-4), which needs a *different* import path again. What carries over is the WGSL YUV→RGB/PQ shader and the surface config, not the decode/import glue.
- **Verdict:** not for v1. Reconsider when the Linux backend starts: if Linux goes wgpu-on-Vulkan, a Windows port onto wgpu/DX12 with MF on a D3D12-backed device manager could share the presenter. Whether `IMFDXGIDeviceManager` accepts a D3D12 device is not in what I read **[verify]**.

### 3c. Raw D3D12

Same DXGI swap chain and latency knobs (flip model, waitable, tearing all "work on all versions of Direct3D 11 and 12" per the [VRR page](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/variable-refresh-rate-displays)). It adds explicit fences, barriers and descriptor heaps for one fullscreen triangle per frame. I found no documented latency advantage for this workload. **Not recommended.** D3D11 is the API the MF decoder speaks natively.

### 3d. Noted, not recommended: `IDXGIDecodeSwapChain`

A YUV swap chain "used by desktop media apps to decode video data and show it on a DirectComposition surface", Windows 8.1+, "intended for use primarily with YUV surface formats" ([IDXGIDecodeSwapChain](https://learn.microsoft.com/en-us/windows/win32/api/dxgi1_3/nn-dxgi1_3-idxgidecodeswapchain)). In principle it hands decoder surfaces to overlay hardware with no shader pass. Against it:
- It needs DirectComposition.
- Its HDR path and tearing/VRR behaviour are not documented on that page.
- It leaves no place for FSR or our own tone map.

A possible later experiment for power use on laptops, not for latency.

---

## 4. Crates and versions (`cargo search`, 2026-11-26)

| Crate | Version | Use |
|---|---|---|
| `windows` | **0.62.2** | All Win32/COM bindings (official Microsoft crate) |
| `windows-core` | 0.100.0 (latest on crates.io; use whatever `windows 0.62.2` pulls in; don't pin separately) | COM `Interface`, `implement` |
| `wgpu` / `wgpu-hal` / `wgpu-types` | 30.0.2 | not in v1 (see 3b) |
| `ffmpeg-next` / `ffmpeg-sys-next` | 9.1.0 / 9.1.1 | optional fallback, later phase |
| `rsmpeg` | 0.18.0+ffmpeg.8.0 | alternative to ffmpeg-next (FFmpeg 8.0) |

`windows 0.62.2` features (each name verified present in the crate's `Cargo.toml` [src]):

```toml
[target.'cfg(target_os = "windows")'.dependencies]
windows = { version = "0.62.2", features = [
  "Win32_Foundation",
  "Win32_System_Com",                 # CoInitializeEx, CoCreateInstance
  "Win32_System_Variant",             # VARIANT for ICodecAPI::SetValue
  "Win32_System_Threading",           # WaitForSingleObjectEx, events; MMCSS (AvSetMmThreadCharacteristicsW) module [verify]
  "Win32_System_Performance",         # QueryPerformanceCounter (DXGI_FRAME_STATISTICS.SyncQPCTime)
  "Win32_Media_MediaFoundation",      # IMFTransform, IMFDXGIDeviceManager, IMFDXGIBuffer, ICodecAPI, CODECAPI_*
  "Win32_Graphics_Direct3D",          # D3D_FEATURE_LEVEL, D3D_DRIVER_TYPE
  "Win32_Graphics_Direct3D11",        # ID3D11Device, video interfaces; ID3D10Multithread module [verify]
  "Win32_Graphics_Direct3D_Fxc",      # D3DCompile, only if shaders compile at runtime; prefer build-time .cso
  "Win32_Graphics_Dxgi",              # IDXGIFactory5/6, IDXGISwapChain4, IDXGIOutput6
  "Win32_Graphics_Dxgi_Common",       # DXGI_FORMAT, DXGI_COLOR_SPACE_TYPE
  "Win32_UI_WindowsAndMessaging",     # window.rs (example window only)
  "Win32_Graphics_Gdi",               # window.rs: MonitorFromWindow etc.
] }
```

The two `[verify]` notes are about *which* feature module holds `AvSetMmThreadCharacteristicsW` and `ID3D10Multithread`. Resolve them with a `cargo check` on a Windows target in phase 1; adding a missing feature is a one-line fix.

Shaders: compile HLSL at build time with `fxc`/`dxc` from the Windows SDK and `include_bytes!` the `.cso`. This avoids a runtime `d3dcompiler_47.dll` dependency. A build-time tool on CI is the alternative **[verify CI image]**.

---

## 5. HDR (P010 → HDR10 swap chain)

Facts **[docs]** ([Advanced Color / HDR](https://learn.microsoft.com/en-us/windows/win32/direct3darticles/high-dynamic-range)):

- **Detection.** `IDXGIOutput6::GetDesc1().ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020` means HDR is active. Use "the output whose bounds have the greatest overlap" with the window, not `GetContainingOutput`. Win32 apps should poll `IDXGIFactory1::IsCurrent` every frame and handle `WM_SIZE`.
- **"Option 2".** `DXGI_FORMAT_R10G10B10A2_UNORM` + `IDXGISwapChain3::SetColorSpace1(DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020)`. It is allowed only if the app "Targets an HDR display", "Uses Direct3D 12 or Direct3D 11", and its "Swap chain doesn't require blending with alpha/transparency". It "might provide better performance if your app is consuming HDR10-encoded content, such as a video player" and "on certain GPUs this eliminates some processing needed to convert the content to the HDR10 wire format".
- **"Option 1"** (`R16G16B16A16_FLOAT`, scRGB, linear, 1.0 = 80 nits) works for every case but uses 64 bpp.
- **Flip model is required** for Advanced Color.
- **SDR content inside HDR** must be scaled to the SDR reference white level (`DISPLAYCONFIG_SDR_WHITE_LEVEL` via `QueryDisplayConfig` on desktop).

Plan:
- **v1 = Option 2, PQ passthrough.** In the shader:
  1. Sample Y (R16) and CbCr (R16G16). Values are 10 bits in the high bits, so UNORM sampling gives `code/1023 × (1023·64/65535)`. Rescale by `65535/(1023·64)`.
  2. Apply the limited-range BT.2020 non-constant-luminance YCbCr→R'G'B' matrix.
  3. Write R'G'B' straight out. The values are *already* PQ-encoded BT.2020, which is exactly what `G2084_P2020` expects. No EOTF, no gamut matrix, no metadata.
  - This matches feature-specs ("Windows … pass PQ through, and highlights may clip on dim panels").
- The output chosen here (max overlap with the window) is also the output whose adapter owns the D3D11 device (section 2a). If the window moves to an output on another adapter, the device, swap chain and decoder are rebuilt, and HDR detection runs again on the new output.
- P010 frames use the same per-(texture, slice) SRV cache and the same display-aperture crop as NV12 (section 2a).
- Only use it when `GetDesc1` says HDR is active **and** `CheckColorSpaceSupport` reports present support for that format and colour space. Otherwise ask the console for SDR (rp-core already gates `H265Hdr` on `DisplayCaps.hdr10`).
- Our own overlay UI must stay out of this swap chain: Option 2 forbids alpha blending. The UI shell draws in its own layer or window.
- **v2 = tone map** to the `DXGI_OUTPUT_DESC1` max luminance in the same pass: PQ→linear→BT.2390 EETF→PQ. Microsoft recommends tone mapping; feature-specs already rules out `SetHDRMetaData`.
- **When scRGB (Option 1) would be needed:** compositing SDR UI over HDR video in one surface. That needs the PQ EOTF + 2020→709 matrix + white-level scaling. Not v1.

---

## 6. Recommendation and tradeoffs

| Path | Decode latency (documented behaviour) | CPU copies of pixels | GPU copies | Present queue depth | Work estimate | Linux reuse |
|---|---|---|---|---|---|---|
| **MF MFT + D3D11 swap chain (recommended)** | Hardware DXVA; low-latency mode = 1 in / 1 out, no reorder delay | 0 | 0 if `MF_SA_D3D11_BINDFLAGS` honoured, else 1 `CopySubresourceRegion` | 1 frame (waitable, `SetMaximumFrameLatency(1)`, 2 buffers); default `Present(0, ALLOW_TEARING)` goes below that, "smooth" is `Present(1, 0)` | ~2.5–3.5k lines, about the size of `apple/` (2.1k) plus window and HDR; PR 1-4 core, playable after PR 1+2 | Shader math (port HLSL→WGSL/GLSL); sink structure and stats |
| MF MFT + wgpu (DX12) | same as above | 0 | 0–1 + cross-API sync | same knobs (wgpu sets waitable + tearing on DX12) | above + D3D11→D3D12 shared-handle import, fences, `unsafe` HAL; +1–2 PRs | WGSL shader and surface config; import glue differs per OS |
| Raw `ID3D11VideoDecoder` + D3D11 (last resort) | Lowest possible: no MFT layer; we own the DPB | 0 | 0 | 1 | +HEVC/H.264 slice/RPS/DPB parser and per-vendor quirks; many PRs | Parser reusable with Vulkan Video (it needs the same parsed parameters) |
| D3D12 video + D3D12 present | same hardware; we own refs and fences | 0 | 0 | 1 | largest | parser + D3D12 only |
| FFmpeg d3d11va on our D3D11 device + D3D11 present (escape hatch) | hardware via FFmpeg hwaccel; `AVCodecContext` low-delay flags [verify] | 0 | 0–1 | 1 | medium; native dependency, LGPL DLLs, unsafe sys FFI | same FFmpeg hwaccel API with VAAPI on Linux |

Latency figures are deliberately qualitative. None of the docs give milliseconds. PR 1's held-frames test and per-frame decode ms settle the decode side first; the lag test (feature-specs #1) is the end-to-end arbiter, and phase 3 wires it.

**Recommendation.**
- Build the Windows `VideoSink` as **Media Foundation decoder MFT (synchronous, low-latency mode, D3D11 device manager) → decoder texture-array slice as two SRVs → one HLSL pass → our own D3D11 flip-model swap chain**, configured with:
  - 2 buffers
  - `FLIP_DISCARD`
  - `FRAME_LATENCY_WAITABLE_OBJECT` + `SetMaximumFrameLatency(1)`
  - default `Present(0, ALLOW_TEARING)` when supported, with a "smooth" option (`Present(1, 0)`) that is also the only mode without tearing support; tearing is not VRR
  - an always-on wait on the waitable object before `Present`
  - a 1-slot newest-wins mailbox like Apple's, drawn from the present thread.
- **Why this path:**
  - It has zero CPU copies, and zero GPU copies when the MFT honours the bind flag.
  - Queue depth is one frame.
  - Playable after PR 1 + PR 2 (H.264 1080p SDR), using only the official `windows` crate.
  - It keeps every documented latency lever (Independent Flip, tearing) in our hands.
- **Tradeoffs:**
  - It does not reuse a presenter with Linux. The YUV→RGB/PQ math is small and ports by hand.
  - Machines without the HEVC MFT fall back to H.264 (no HDR, no 4K), and the PR 1 probe reports it. Phase 5 adds FFmpeg (LGPL, dynamic DLLs) only if that turns out to be common.
  - If PR 1's held-frames test (or later the lag test) shows the MFT holding frames, the escape hatch is FFmpeg d3d11va on our own D3D11 device behind the same `VideoSink`. Raw `ID3D11VideoDecoder` is the last resort; its parser would be reused by Vulkan Video on Linux.

---

## 7. Phased plan (one PR each)

Each phase lands in `crates/rp-media/src/windows/` behind `#[cfg(target_os = "windows")]`, with `pub mod windows;` in `lib.rs` and the backend row added to the table at `lib.rs:11-13`. Needs a Windows CI runner with a GPU, or at least WARP for the present tests **[verify: does WARP expose D3D11 video decode? Likely not, so decode tests need `skip_without_hardware` like `tests/decode.rs:23`]**.

**Definition of "playable": PR 1 + PR 2 on H.264 1080p SDR.** HDR, HEVC-dependent features, glass-time numbers and FSR come after.

1. **PR 1: Headless MF decoder sink, probe and capabilities.** `windows/mod.rs` + `windows/decode.rs`.
   - `MFStartup` with failure handling: on failure (for example Windows N editions without Media Foundation) report no decoders in caps instead of crashing; check the MF import-library loading behaviour there (section 2a).
   - D3D11 device (`VIDEO_SUPPORT` flag, multithread-protected) on a caller-supplied adapter (PR 2 passes the window's), and `MFCreateDXGIDeviceManager`.
   - MFT selection: H.264 by CLSID, HEVC by `MFTEnumEx` with `SYNCMFT | SORTANDFILTER` and no `HARDWARE` flag. Input type with profile (Main10 for 10-bit). `AVLowLatencyMode`. Bind-flag hint.
   - HEVC probe and codec capabilities (H.264 always if MF starts; HEVC if the probe finds a decoder) feeding rp-core codec choice, with the plain-language "install HEVC Video Extensions" text.
   - `ProcessInput`/`ProcessOutput` loop, `STREAM_CHANGE` handling, `request_idr` semantics, all `SinkStats` counters.
   - Count silent software decode: output samples that are not an `IMFDXGIBuffer` increment `software_decode_samples`.
   - Recycled input buffers, `frame_copies = 0`, new `gpu_copies`.
   - **Held-frames test (the biggest-risk check):** for H.264 and HEVC, assert the output for AU n is available before AU n+1 is submitted, and log per-frame decode ms. A failure here triggers the escape hatch (FFmpeg d3d11va on our D3D11 device) before PR 2 builds on the MFT.
   - Port `tests/decode.rs` cases (H.264 → NV12, HEVC 8-bit → NV12, HEVC 10-bit → P010, waits-for-IDR, bad headers, format change, reconfigure across codecs, Send to worker thread) under `cfg(windows)`.
   - Exit: same clips decode with matching counts on a Windows box; held-frames test passes for H.264 and HEVC; probe and caps report correctly with and without the HEVC decoder.
2. **PR 2: D3D11 presenter + bare window.** `windows/present.rs`, `windows/window.rs`, `play_clip` on Windows.
   - Device on the adapter that owns the window's output; handle `DXGI_ERROR_DEVICE_REMOVED` and the window moving to a monitor on another adapter (rebuild path, section 2a).
   - Flip swap chain on HWND, waitable + latency 1, tearing detect/flag, NV12 SRVs cached per (texture, slice) + HLSL BT.709 shader (build-time `.cso`) cropped to the display aperture (for example 1080 of 1088 coded rows), letterbox.
   - Present thread with mailbox (`dropped_superseded`) that always waits on the waitable object before `Present`; default `Present(0, ALLOW_TEARING)`, "smooth" option `Present(1, 0)`; `set_presenting`; resize via `ResizeBuffers` with identical flags.
   - MMCSS on decode and present threads.
   - Exit: `play_clip` shows H.264 1080p SDR with no stray bottom rows; stats show 0 CPU copies, `software_decode_samples = 0` and queue depth 1; a forced device removal recovers. This plus PR 1 is "playable".
3. **PR 3: Glass time + lag-test hooks.**
   - `GetFrameStatistics` → `SyncQPCTime` per `PresentCount`, mapped to frames. `DwmFlush` caveat. `frames_on_glass` / `frames_glass_unreported`, same "n/a" rule.
   - Per-frame timing ring shared with rp-core (feature-specs #1).
   - Exit: PresentMon shows Independent Flip in both windowed and borderless modes, with no overlay window; and a lag-test number on Windows with ≥90% glass coverage in those modes.
4. **PR 4: HDR.**
   - Output detection (`GetDesc1`, max-overlap output, `IsCurrent` each frame), `DisplayCaps.hdr10`.
   - `R10G10B10A2_UNORM` + `SetColorSpace1(G2084_P2020)` on HEVC-HDR streams; P010 SRVs (R16/R16G16) + BT.2020 limited-range shader, PQ passthrough.
   - Recreate the swap chain on SDR↔HDR change, plus the "Restart in HDR/SDR" event.
   - Exit: HDR stream on an HDR monitor, verified with an HDR test pattern stream.
5. **PR 5: FFmpeg d3d11va fallback (the escape hatch).**
   - Optional `ffmpeg` cargo feature: `ffmpeg-sys-next` d3d11va on *our* D3D11 device, LGPL-only DLLs, no `build-license-*`. **Build it if PR 1's held-frames test fails, or gate it on how often PR 1's HEVC probe fails in the field**, and get a licence review first.
6. **PR 6: FSR 1 upscale pass** (feature-specs #4).
   - EASU+RCAS in the present pass, D3D11 timestamp queries for GPU time, auto-enable rule from feature-specs.
7. **Later, not scheduled:** wgpu/D3D12 presenter spike when the Linux backend starts; `IDXGIDecodeSwapChain` power experiment; raw `ID3D11VideoDecoder` only as the last resort, if PR 1's held-frames test fails and FFmpeg d3d11va (PR 5) cannot fix it.

---

## 8. Sources read (2026-11-26)

Microsoft Learn:
- [H.265/HEVC decoder MFT](https://learn.microsoft.com/en-us/windows/win32/medfound/h-265---hevc-video-decoder)
- [H.264 decoder MFT](https://learn.microsoft.com/en-us/windows/win32/medfound/h-264-video-decoder)
- [Supporting D3D11 video decoding in MF](https://learn.microsoft.com/en-us/windows/win32/medfound/supporting-direct3d-11-video-decoding-in-media-foundation)
- [MF_LOW_LATENCY](https://learn.microsoft.com/en-us/windows/win32/medfound/mf-low-latency)
- [CODECAPI_AVLowLatencyMode](https://learn.microsoft.com/en-us/windows/win32/medfound/codecapi-avlowlatencymode)
- [MF_SA_D3D11_BINDFLAGS](https://learn.microsoft.com/en-us/windows/win32/medfound/mf-sa-d3d11-bindflags)
- [IMFDXGIBuffer](https://learn.microsoft.com/en-us/windows/win32/api/mfobjects/nn-mfobjects-imfdxgibuffer)
- [DXGI_FORMAT](https://learn.microsoft.com/en-us/windows/win32/api/dxgiformat/ne-dxgiformat-dxgi_format)
- [Use DXGI flip model](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/for-best-performance--use-dxgi-flip-model)
- [Reduce latency with DXGI 1.3 swap chains](https://learn.microsoft.com/en-us/windows/uwp/gaming/reduce-latency-with-dxgi-1-3-swap-chains)
- [Variable refresh rate displays](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/variable-refresh-rate-displays)
- [GetFrameStatistics](https://learn.microsoft.com/en-us/windows/win32/api/dxgi/nf-dxgi-idxgiswapchain-getframestatistics)
- [Advanced Color / HDR](https://learn.microsoft.com/en-us/windows/win32/direct3darticles/high-dynamic-range)
- [D3D12 video overview](https://learn.microsoft.com/en-us/windows/win32/medfound/direct3d-12-video-overview)
- [IDXGIDecodeSwapChain](https://learn.microsoft.com/en-us/windows/win32/api/dxgi1_3/nn-dxgi1_3-idxgidecodeswapchain)
- [D3D11 video APIs landing page](https://learn.microsoft.com/en-us/windows/win32/medfound/direct3d-11-video-apis): almost empty, nothing usable.

docs.rs:
- [wgpu 30.0.2 Device](https://docs.rs/wgpu/30.0.2/wgpu/struct.Device.html), [Features](https://docs.rs/wgpu/30.0.2/wgpu/struct.Features.html), [PresentMode](https://docs.rs/wgpu/30.0.2/wgpu/enum.PresentMode.html), [SurfaceConfiguration](https://docs.rs/wgpu/30.0.2/wgpu/type.SurfaceConfiguration.html)
- [ffmpeg-next 9.1.0](https://docs.rs/ffmpeg-next/9.1.0/ffmpeg_next/) and [features](https://docs.rs/crate/ffmpeg-next/9.1.0/features)
- [rsmpeg 0.18](https://docs.rs/rsmpeg/0.18.0+ffmpeg.8.0/rsmpeg/)
- `windows 0.62.2` feature list read from the crate's `Cargo.toml` in the local cargo registry. The docs.rs features page was also fetched, but its summary was not trusted on its own.

Source (local cargo registry):
- `wgpu-hal 30.0.1`: `src/dx12/device.rs:465` (`texture_from_raw`), `src/dx12/mod.rs:1477-1538` (waitable + tearing + `FLIP_DISCARD`), `src/vulkan/device.rs:453` (`texture_from_d3d11_shared_handle`)
- `wgpu-types 30.0.1`: `src/surface.rs:335-348`
- 30.0.2 is the latest version; the patch-level difference was not checked.

FFmpeg: [legal](https://ffmpeg.org/legal.html), [AVD3D11VAFramesContext](https://ffmpeg.org/doxygen/trunk/structAVD3D11VAFramesContext.html), [hwcontext_d3d11va.h](https://ffmpeg.org/doxygen/trunk/hwcontext__d3d11va_8h.html).

Licences: [LGPL-2.1](https://opensource.org/license/lgpl-2-1), [AGPL-3.0](https://opensource.org/license/agpl-v3).

**Could not read:** gnu.org `gpl-faq` and `license-list` (connection closed on three attempts). No Microsoft Learn page on the HEVC Video Extensions requirement was found; only secondary sources (Mozilla bug 1963910, Adobe help).

---

## 9. Review changes

Ten fixes from the FIX-FIRST review, each folded into the section named:

1. **HEVC probe flags:** `SYNCMFT | SORTANDFILTER`, no `HARDWARE` (hardware MFTs are async). Section 2a "HEVC availability"; PR 1.
2. **Held-frames test in PR 1:** output for AU n available before AU n+1 is submitted; per-frame decode ms for H.264 and HEVC. Top-of-doc risk note, section 2a low-latency paragraph, section 6 note, PR 1.
3. **Escape hatch is FFmpeg d3d11va on our own D3D11 device; raw `ID3D11VideoDecoder` is the last resort.** TL;DR "Not now", sections 2b and 2c, section 6 table and tradeoffs, PR 5, "Later" item.
4. **HEVC probe, codec capabilities and `MFStartup` failure (N editions) moved into PR 1.** Section 2a, PR 1 (removed from PR 5).
5. **Silent software decode:** non-`IMFDXGIBuffer` samples counted in `software_decode_samples`. TL;DR, section 2a, 3a diagram, PR 1, PR 2 exit.
6. **Adapter ownership and device loss:** device on the window's output adapter; `DXGI_ERROR_DEVICE_REMOVED` and cross-adapter window moves share one rebuild path. Section 2a "Device ownership", section 3a, section 5 (HDR), PR 1 and PR 2.
7. **Display-aperture crop and SRV cache per (texture, slice).** TL;DR, section 2a zero-copy recipe, section 3a, section 5, PR 2.
8. **Tearing is not VRR:** default `Present(0, ALLOW_TEARING)`, "smooth" `Present(1, 0)`, always wait on the waitable object before `Present` (device lock shared with decode); draws moved fully to the present thread. TL;DR, section 3a (facts, diagram, bullets), section 6, PR 2.
9. **PR 3 exit criterion:** PresentMon shows Independent Flip in windowed and borderless modes, no overlay window. PR 3.
10. **"Playable" = PR 1 + PR 2 on H.264 1080p SDR.** Section 7 header, PR 2 exit, section 6.
