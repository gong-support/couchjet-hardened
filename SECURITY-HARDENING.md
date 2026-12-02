# Security hardening — phase 1

Base: upstream commit `29675eb71efaa5ba1574109aa9b84ee38a1731cb`.

This branch is a work in progress, not a security-certified or installable release.

## Changes
- Removed the startup analytics call from the Apple app; blanked the PostHog configuration, defaulted the legacy preference off and replaced the Apple analytics control with an explanatory notice. Dormant analytics code remains for now.
- Disabled the upstream macOS update feed and automatic checks; the existing signed-update implementation remains dormant with an empty key.
- Replaced the Apple login redirect prefix check with an exact scheme, host, port and encoded path check, disallowing userinfo.
- Require the locked Cargo dependency graph during Apple builds and binding generation.
- Enable the hardened runtime in the macOS app and widget project specification (requires build/runtime testing).
- Prevent the inherited upstream release job from publishing in this fork.

## Remaining work
- Local-only account-ID pairing, complete sign-out and secure pairing-key storage.
- OAuth state/PKCE where Sony's endpoint supports them, and external authentication if feasible.
- App sandbox compatibility, fork-specific bundle identity, generated Xcode project/build validation.
- Disable persisted gameplay thumbnails by default.
- Dependency vulnerability review, isolated macOS build and functional testing, release attestations and Developer ID signing/notarization.
- Review other platform targets if the fork is distributed for those platforms.

No released binaries have been executed or verified. No latency/HDR changes were made.

## Phase 2 — Apple local-only and credential isolation

- The production Apple client no longer invokes Sony OAuth, retains PSN tokens, lists Internet consoles, or uses PSN fallback. The user supplies an eight-byte Base64 or unsigned decimal PSN account identifier and console PIN. Public IPv4/IPv6 targets are rejected by the local GUI path. This is a client routing policy, not an OS firewall; RFC1918 can also be reachable via VPN.
- Apple console pairing returns keys directly from Rust to the fork-specific Keychain (no intermediate plaintext file). Exact MAC matching is required. Forget Pairing and Remove deletes the item; Forget All deletes the entire fork-specific pairing service. No upstream Keychain items or pairing files are migrated or removed.
- The inherited CLI and non-Apple code are not the hardened GUI and still contain PSN OAuth and plaintext-file pairing paths. The CLI token service is isolated from upstream. OAuth state/PKCE are not added to the dormant/inherited code because Sony support has not been validated. The Apple GUI does not use that path.
- Gameplay preview capture and disk access are disabled; existing upstream thumbnails are untouched. Apple bundle and widget IDs and URL scheme are fork-specific.
- Sandbox entitlements have been added to the macOS project specification, pending real build and controller/network/voice testing. Regenerate the Xcode project and UniFFI bindings at build time; the committed generated files may still reflect upstream.
- Unit tests cover account ID normalization, MAC validation, LAN address policy and rejection of public IPs; they have not yet been run. No claim is made about achieved latency or notarization.

## Phase 3 — eliminate external services and verify builds

- Removed Apple telemetry and update client implementations entirely, including Sparkle and its Swift package. The update menu now explains that the fork has no automatic updater; no analytics/update configuration remains in either Apple plist.
- Updated both the XcodeGen specification and the checked-in Xcode project with fork identity and sandbox/hardened runtime settings. The build regenerates the FFI bindings from source. The unused legacy CLI OAuth redirect parser now rejects different destinations, duplicate codes and error responses. PKCE/state and legacy CLI/non-Apple credential paths are still outside the hardened Apple GUI scope.
- CI now runs on security branch pushes and PRs, checks the locked Rust dependency graph with RustSec, runs Rust and Apple tests, verifies actual release app identity, entitlements and hardened runtime, and produces a GitHub build provenance attestation for a quarantined candidate. Tool archives and Actions versions are pinned; no automatic release is published.
- No claim of independent reproducibility or Developer ID notarization. Real PS5 pairing, keychain access under the sandbox, HDR, controller/haptic/mic behaviour, and latency must be verified before installation guidance or release. A CI candidate is not a vetted distribution.

- Build and candidate artifact production are gated on the RustSec job. Removed the unused Apple Swift Internet-streaming entry point; inherited Rust/CLI remote code remains in the workspace, not a supported hardened target.

## Verification procedure and release gate

1. Enable GitHub Actions for the fork. Do not create release tags while the default branch contains the inherited upstream release workflow.
2. Run Hardened CI on the security branch; the RustSec audit must pass before the macOS test/build job runs. No signing secrets or PSN credentials are needed. A successful push run must produce a candidate SHA-256 and provenance attestation. Inspect the actual run logs and reports, not just the configured workflow.
3. Treat the resulting artifact as an unnotarized test candidate only. Verify its attestation against this repository and exact commit before testing. Confirm local pairing with a real PS5, credential persistence/deletion, discovery, 1080p60 HDR, controller input/haptics, audio/microphone and sandbox behavior. Measure additional display latency against the TV and check for unexpected outbound traffic.
4. Do not publish or merge a vetted release until the required checks pass and limitations are recorded. Developer ID signing and notarization require separate authorized Apple credentials; no credentials should be committed to the repository.

## Dependency audit findings (2026-12-02)

The first strict [RustSec report](https://github.com/gong-support/couchjet-hardened/actions/runs/46780546129) scanned 312 packages and reported zero known vulnerabilities, one unmaintained package and one yanked version. Updated direct `sha2` from 0.11.2 to non-yanked 0.11.3; the crates.io index confirms the checksum and unchanged dependency requirements. The locked update still needs CI verification.

`basic-toml 0.1.10` is unmaintained (RUSTSEC-2026-0374) and is pulled in by UniFFI 0.33.0's binding generator through Askama 0.16.1. The registry has no newer releases of those dependencies that eliminate this path at the time of review. A narrowly scoped, temporary maintenance-only exception permits diagnostic builds, not a declaration of a clean security audit. The original strict JSON audit is retained; all other warnings and all known vulnerabilities block builds. CI also fails if basic-toml appears in the macOS rp-ffi library dependency graph without the binding-generator CLI feature. The exception expires 2027-01-15 UTC and must be reviewed before any vetted release. Build-tool compromise remains a supply-chain risk even when a crate is not part of the runtime library.

## Release-candidate signing fix (2026-12-02)

The macOS test and Release build passed on CI run 46784549710, but the candidate verification correctly rejected the ad-hoc signed app because Xcode had injected `com.apple.security.get-task-allow=true` into its signature. This is a debugging entitlement and is inappropriate for a distributable candidate. Only the Release xcodebuild invocation now sets `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`; Debug tests retain their existing configuration. The mandatory entitlements and hardened-runtime checks remain unchanged and must pass against the final built binary before packaging.
