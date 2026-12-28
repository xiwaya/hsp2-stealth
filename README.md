# HomeStealth Protocol v2 — Binary Releases

Binary-only release artifacts (no configs, private domains, or PSKs are stored in this repository).

## v2.0.0

- **RB5009 ARM64 Container Tar (`RouterOS 7.26+` compatible):** `releases/v2.0.0/hsp2-server-arm64.tar`
- **Android `arm64-v8a` Signed APK:** `releases/v2.0.0/HomeStealth-v2-arm64.apk`
- **SHA-256 Checksums:** `releases/v2.0.0/SHA256SUMS.txt`

On first boot, `hsp2` automatically generates fresh local 256-bit PSKs in `/config/server.toml` and `/config/pairing-uris.txt` directly on your router.
