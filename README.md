# Couchjet Hardened

A security-focused fork of [Couchjet](https://github.com/thevrus/couchjet), targeting local PlayStation Remote Play on Apple Silicon Macs. The original project and contributors are credited in [the upstream README](UPSTREAM-README.md) and [licence](LICENSE).

**Development branch; not a vetted release.** This fork has not yet been independently built or tested with a real PlayStation. Do not use the upstream downloadable application as a build of this fork.

## Apple app security policy

- Local IPv4 console discovery and streaming only; no PSN sign-in, access tokens, or automatic Internet fallback.
- Pairing uses your numeric or canonical 8-byte Base64 PSN account ID (not your username/password) and the temporary eight-digit PIN from your PS5.
- Pairing credentials are stored in a fork-specific Keychain service, with exact console MAC matching and explicit credential deletion.
- No analytics client, automatic updater, or saved gameplay thumbnails.
- macOS Hardened Runtime and App Sandbox requested; physical controller, audio, microphone, discovery and streaming compatibility still require testing.
- No intended changes to HDR, native Metal rendering, decoding or frame pacing. Performance gains are not claimed without measurements.

This policy applies to the Apple graphical app. The inherited command-line and non-Apple code has not been fully hardened; do not distribute or use those targets as the hardened client.

## Building and testing

The CI workflow uses GitHub's Xcode 27 Apple Silicon runner, Xcode 27.2, Rust 1.100.0 and hash-verified XcodeGen 2.49.0. Cargo resolves against the committed lockfile. The workflow performs dependency checks, Rust tests and lint, Apple unit tests, a Release build, signing/entitlement checks and build provenance attestation. No release is published automatically.

For a local build, use the same toolchain and verify the XcodeGen release archive against the checksum in `.github/workflows/ci.yml`. Regenerate the project before building; the build script regenerates UniFFI bindings from Rust.

```sh
rustup toolchain install 1.100.0 --profile minimal --component clippy
export RUSTUP_TOOLCHAIN=1.100.0
(cd apps/apple && xcodegen generate)
xcodebuild -project apps/apple/Couchjet.xcodeproj -scheme Couchjet \
  -destination 'platform=macOS' -configuration Release -disableAutomaticPackageResolution build
```

A GitHub-attested build is not Apple-notarised, independently reproduced or guaranteed safe. Developer ID signing, Apple notarisation, runtime verification on a real Mac/PS5 and remaining audit work are prerequisites for a vetted distribution. See [SECURITY-HARDENING.md](SECURITY-HARDENING.md).

Couchjet Hardened is not affiliated with or endorsed by Sony Interactive Entertainment. The fork remains AGPL-3.0-only.
