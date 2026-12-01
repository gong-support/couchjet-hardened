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
