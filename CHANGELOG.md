# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [2.1.0] - 2026-12-29

### Added

- `--no-color` CLI flag and `NO_COLOR` environment variable support, with automatic ANSI color suppression for non-TTY streams and `TERM=dumb`.
- Structured 6-step progress output (`[1/6]` through `[6/6]`) with TTY-aware status symbols and plain-text fallbacks.
- Apple Silicon Rosetta 2 detection (`sysctl.proc_translated`), selecting native `aarch64` builds even when run from an `x86_64` shell on Apple Silicon.
- Offline automated test suite (`tests/run_tests.sh` with fixtures under `tests/fixtures/`) covering Bash 3.2 compatibility, ShellCheck, CLI parsing, version extraction, PGP/SHA-256 verification, plist parsing, DMG unmount retries, and atomic swap/rollback logic.
- GitHub Actions CI workflow (`.github/workflows/ci.yml`) running ShellCheck and the macOS test suite on pushes and pull requests.
- Repository metadata and contributor defaults (`.gitignore`, `.editorconfig`, `CHANGELOG.md`, and GitHub issue templates).
- Optional environment overrides `SPARROW_INSTALL_DIR` (defaults to `/Applications`) and `SPARROW_DETACH_RETRY_DELAY` (defaults to `1`) for isolated testing.

### Changed

- Unknown CLI options now report the offending flag (`ERROR: Unknown option: <arg>`) before printing usage to stderr and exiting with status `2`.
- Passing `--debug --help` no longer emits the debug banner before help output.
- Waiting for a running Sparrow instance in interactive TTY mode now re-prompts until Sparrow exits completely instead of failing on the first Enter press.
- `sparrow_verify.sh` now wraps execution in `main()` and guards invocation with `BASH_SOURCE[0] == $0` so it can be sourced safely without side effects.
- GitHub release version validation now accepts both 3-part and 4-part numeric tags (`v?X.Y.Z` and `v?X.Y.Z.W`).
- Network requests now enforce `--tlsv1.2`, send explicit GitHub API headers (`Accept`, `X-GitHub-Api-Version`, `User-Agent`) with rate-limit guidance on HTTP 403, detect stalled downloads (`--speed-limit 1024 --speed-time 30`), and switch to silent error reporting (`-sS`) when stderr is not a TTY.
- `check_dependencies` now uses a properly quoted array, verifies `tr` and `wc`, and removes the hard `xxd` requirement in `--debug` mode (falling back to `hexdump`).

### Fixed

- **Prevented rollback after committed install**: Marked `SWAP_IN_PROGRESS=0` before removing the old backup directory so a backup cleanup failure warns instead of rolling back an already-verified installation; `prepare_install_privileges` also checks ownership of an existing `Sparrow.app` (`! -O`) and handles non-TTY `sudo` cleanly.
- **Unique backups and full bundle fidelity**: Replaced timestamp-based backup names with `mktemp -d` under the install directory, switched staging copy from `cp -R` to `cp -RpP` to preserve permissions, timestamps, and symlinks, and protected backups from deletion if an automatic restore fails.
- **Resilient DMG detach and plist parsing**: Tracked `dev-entry` as a fallback, added graceful + force detach retries without failing a completed installation, and stopped PlistBuddy entity iteration early when entries end.
- **GnuPG agent cleanup and socket path limit**: Preferred `/tmp/sparrow-gpg.XXXXXX` to stay under macOS's 104-byte `AF_UNIX` socket path limit and terminated agents with `gpgconf --kill all` during cleanup.
- **Manifest and JSON parsing hardening**: Stripped CRLF (`\r`), normalized `*`/`./` filename prefixes and uppercase hex digests, avoided `awk -v` backslash expansion via `ENVIRON`, and hardened Python JSON extraction against non-object/null payloads.
- **Cleanup working directory safety**: Changed to `/` in `cleanup()` before deleting the temporary working directory.

### Security

- **PGP status stream isolation**: Separated `gpg --status-fd 1` stdout from stderr using dedicated temp files so stderr output cannot contaminate `[GNUPG:]` status parsing; added `--no-tty --auto-key-locate clear,local`, explicit rejection of `BADSIG`/`ERRSIG`/`EXPSIG`/`EXPKEYSIG`/`REVKEYSIG`, and strict validation requiring exactly one `GOODSIG` and one `VALIDSIG` (`NF >= 12`) pinned to Craig Raw's primary key fingerprint.
- **Private DMG mounting**: Mounted DMGs into a private `0700` temp directory via `hdiutil attach -mountrandom` to prevent `/Volumes` name collisions and TOCTOU races.

## [2.0.0] - 2026-05-09

### Breaking Changes

- Removed `--skip-verify` and `--insecure-skip-all-verification` flags; PGP signature and SHA-256 checksum verification are now strictly mandatory and `gpg` is always required.

### Added

- `set -euo pipefail`, structured CLI argument parsing, explicit macOS (`Darwin`) and architecture validation, upfront dependency checks, and `EXIT`/`INT`/`TERM` trap-based cleanup.
- Mandatory `codesign --verify --deep --strict` verification on the mounted `Sparrow.app` before copying and again on the installed app after swapping, plus warning-only Gatekeeper (`spctl`) assessment.
- Atomic stage-and-swap installation under `/Applications` with automatic backup and rollback on failure.
- Isolated temporary `GNUPGHOME`, imported key fingerprint verification, and `gpg --status-fd` `VALIDSIG` parsing.
- Literal `awk`-based manifest parsing requiring exactly one 64-character SHA-256 match.
- `hdiutil attach -plist` mount-point parsing via `/usr/libexec/PlistBuddy` or `python3`.
- Hardened `curl` flags (`-fL`, retries, timeouts, `--proto =https`) and release tag format validation.

### Changed

- Script now runs unprivileged and requests `sudo` only when writing to `/Applications`.

## [1.1.0] - 2026-03-17

### Added

- Pinned Craig Raw's PGP key fingerprint (`D4D0D3202FC06849A257B38DE94618334C674B40`) to prevent key substitution attacks.
- Support for both `Apple_HFS` and `Apple_APFS` DMG formats.
- Post-installation macOS `codesign` verification.

### Fixed

- Architecture fallback now uses detected system architecture instead of hardcoded `aarch64`.
- Corrected README filenames, repository references, security section, and example output.

[Unreleased]: https://github.com/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS/compare/v2.1.0...HEAD
[2.1.0]: https://github.com/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS/compare/v2.0.0...v2.1.0
[2.0.0]: https://github.com/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS/compare/v1.1.0...v2.0.0
[1.1.0]: https://github.com/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS/releases/tag/v1.1.0
