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
