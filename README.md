# Sparrow Wallet Installer for macOS

[![CI](https://img.shields.io/github/actions/workflow/status/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS/ci.yml?branch=main&label=CI)](https://github.com/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS/actions/workflows/ci.yml)
[![Version](https://img.shields.io/github/v/tag/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS?sort=semver&label=version)](https://github.com/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS/releases)
[![Platform](https://img.shields.io/badge/platform-macOS%20%28Apple%20Silicon%20%7C%20Intel%29-black?logo=apple)](https://github.com/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS)
[![License: MIT](https://img.shields.io/github/license/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS)](LICENSE)

A hardened, zero-bloat macOS shell installer for [Sparrow Bitcoin Wallet](https://sparrowwallet.com/) with **mandatory** PGP signature, SHA-256 checksum, and macOS code signature verification plus atomic upgrades and automatic rollback.

> **Verification is strictly mandatory.** There is no flag to skip PGP, SHA-256, or `codesign` checks. If any verification gate fails, installation aborts cleanly and your existing `Sparrow.app` remains untouched.

## Quick Start

```bash
git clone https://github.com/ArtSabintsev/Sparrow-Wallet-Installer-for-macOS.git
cd Sparrow-Wallet-Installer-for-macOS
./sparrow_verify.sh
```

> Do **not** run the script with `sudo`. It executes unprivileged and requests administrator privileges only if `/Applications` (or an existing root-owned `Sparrow.app`) requires elevation during the install swap.

## Features

- **Mandatory Cryptographic Verification** — Verifies Craig Raw's pinned PGP key fingerprint, detached manifest signature, DMG SHA-256 digest, and macOS `codesign` signature before and after installation.
- **Automatic Release & Architecture Detection** — Fetches the latest release from `sparrowwallet/sparrow` and selects `aarch64` (including Apple Silicon under Rosetta 2) or `x86_64` automatically.
- **Atomic Stage-and-Swap Upgrades** — Copies `Sparrow.app` with preserved metadata (`cp -RpP`) into a staging directory under `/Applications`, backs up any existing install, swaps into place, re-verifies `codesign`, and rolls back automatically on failure.
- **Isolated Execution & Cleanup** — Uses private `0700` temporary directories, an isolated `GNUPGHOME` (with `gpg-agent` shutdown), private DMG mounting (`hdiutil attach -mountrandom`), and `EXIT`/`INT`/`TERM` traps.
- **Stock macOS Compatible** — Written for macOS's built-in `/bin/bash` (Bash 3.2+) with clean TTY-aware progress output and `NO_COLOR` / non-TTY safety.

## Requirements

- **macOS** on Apple Silicon (`arm64`, native or Rosetta 2) or Intel (`x86_64`)
- **GnuPG** (`gpg`) — install via Homebrew:
  ```bash
  brew install gnupg
  ```
- **Standard macOS tools** (pre-installed): `/bin/bash`, `curl`, `hdiutil`, `codesign`, `shasum`, `awk`, `sed`, `grep`, `pgrep`, `mktemp`, `tr`, `wc`, and `/usr/libexec/PlistBuddy` (or `python3`)

## Usage & Options

```text
Usage: sparrow_verify.sh [OPTIONS]
```

| Option / Env Var | Description |
| :--- | :--- |
| `--debug` | Print detailed diagnostic output (URLs, manifest contents, signature hex preview, `codesign -dvv`, temp paths). |
| `--no-color` | Disable ANSI colors and use plain-text status markers (`[OK]`, `WARNING:`, `ERROR:`). |
| `-h`, `--help` | Show usage information and exit `0`. |
| `NO_COLOR` | Any non-empty value disables colored output (colors are also auto-disabled on non-TTY streams and `TERM=dumb`). |

Passing any unrecognized option (including the removed `--skip-verify` / `--insecure-skip-all-verification` flags) prints an error and usage to `stderr` and exits with status `2`.

### Example Output

```text
$ ./sparrow_verify.sh
Sparrow Wallet Installer for macOS
Mandatory PGP, SHA-256, and macOS code signature verification

==> [1/6] Detecting latest Sparrow Wallet release
  ✓ Latest release: 2.1.3 (architecture: aarch64)

==> [2/6] Downloading release artifacts
  Downloading Sparrow Wallet DMG (Sparrow-2.1.3-aarch64.dmg)...
######################################################################## 100.0%
  Downloading manifest file...
######################################################################## 100.0%
  Downloading manifest signature...
######################################################################## 100.0%
  Downloading developer's PGP key...
######################################################################## 100.0%

==> [3/6] Verifying PGP signature and SHA-256 checksum
  Importing developer's PGP key...
  ✓ PGP key fingerprint verified: D4D0D3202FC06849A257B38DE94618334C674B40
  Verifying manifest PGP signature...
  ✓ Manifest signature verified (signed by D4D0D3202FC06849A257B38DE94618334C674B40)
  Calculating SHA-256 checksum of Sparrow-2.1.3-aarch64.dmg...
  ✓ SHA-256 checksum verified (<64-char-sha256-checksum>)

==> [4/6] Mounting DMG and verifying macOS code signature
  Mounting DMG image...
  ✓ DMG mounted
  Verifying macOS code signature for mounted Sparrow.app...
  ✓ macOS code signature verified for mounted Sparrow.app
  Assessing mounted Sparrow.app with Gatekeeper...
  ✓ Gatekeeper assessment passed for mounted Sparrow.app

==> [5/6] Installing Sparrow.app to /Applications
  Staging Sparrow.app under /Applications...
  Existing Sparrow.app found; moving it to a temporary backup...
  Installing staged Sparrow.app to /Applications...
  Verifying macOS code signature for installed Sparrow.app...
  ✓ macOS code signature verified for installed Sparrow.app

==> [6/6] Cleaning up
  Unmounting DMG...
  ✓ DMG unmounted

  ✓ Sparrow Wallet 2.1.3 (aarch64) installed to /Applications/Sparrow.app
  Verified PGP key: D4D0D3202FC06849A257B38DE94618334C674B40
  You can now launch Sparrow from /Applications or Launchpad.
```

## How Verification Works

```mermaid
flowchart TD
    A["1. Detect Release & Mac Arch (arm64 / Rosetta 2 / x86_64)"] --> B["2. Download DMG, Manifest, Signature & PGP Key (HTTPS / TLS 1.2+)"]
    B --> C{"3a. Verify PGP Key & Signature (Pinned Fingerprint)"}
    C -->|Fail| X["Abort & Clean Up"]
    C -->|Pass| D{"3b. Verify DMG SHA-256 Against Signed Manifest"}
    D -->|Fail| X
    D -->|Pass| E{"4. Private DMG Mount & Pre-Install codesign Check"}
    E -->|Fail| X
    E -->|Pass| F["5a. Stage App & Atomically Swap into /Applications"]
    F --> G{"5b. Post-Install codesign Check"}
    G -->|Fail| R["Restore Previous Sparrow.app"] --> X
    G -->|Pass| H["6. Remove Backup, Unmount DMG & Clean Up"]
```

1. **Release & architecture detection** — Queries the GitHub Releases API over HTTPS (TLS 1.2+), validates the tag matches `v?X.Y.Z` (or `v?X.Y.Z.W`), and maps `arm64` (including Rosetta 2 via `sysctl.proc_translated`) to `aarch64` or Intel to `x86_64`.
2. **Hardened downloads** — Downloads the DMG, `sparrow-<version>-manifest.txt`, its `.asc` signature from GitHub Releases, and Craig Raw's public key from `https://keybase.io/craigraw/pgp_keys.asc` with `--proto '=https' --proto-redir '=https' --tlsv1.2`, retries, timeouts, and stall detection.
3. **Isolated PGP & SHA-256 verification** — Imports the key into a fresh `0700` temporary `GNUPGHOME`, confirms the primary key fingerprint equals `D4D0D3202FC06849A257B38DE94618334C674B40`, verifies the manifest via separated `--status-fd 1` and `stderr` streams (rejecting any `BADSIG`/`ERRSIG`/`EXPSIG`/`EXPKEYSIG`/`REVKEYSIG` and requiring exactly one `GOODSIG` + one `VALIDSIG` from the pinned key), then matches a single 64-character SHA-256 digest in the signed manifest against `shasum -a 256`.
4. **Private mount & pre-install code signing check** — Mounts the DMG into a private `0700` subdirectory (`hdiutil attach -plist -nobrowse -noverify -noautoopen -mountrandom`), parses the mount point via `PlistBuddy` or `python3`, enforces `codesign --verify --deep --strict`, and runs an advisory Gatekeeper check (`spctl --assess`).
5. **Atomic install & post-install check** — Ensures Sparrow is not running, stages `Sparrow.app` under `/Applications`, moves any existing app to a unique backup directory, swaps the staged app into `/Applications/Sparrow.app`, re-verifies `codesign --verify --deep --strict`, and commits before removing the backup.
6. **Cleanup** — Detaches the DMG (graceful retries, force retries, and device-entry fallback), kills any temporary `gpg-agent` process via `gpgconf`, and deletes all temporary directories.

## Security Model

| Trust Boundary | Protection |
| :--- | :--- |
| **Developer identity** | Pinned to Craig Raw's primary PGP fingerprint: `D4D0D3202FC06849A257B38DE94618334C674B40`. Key substitution or mismatched signing keys hard-fail. |
| **GnuPG parsing** | Runs in an ephemeral `0700` `GNUPGHOME` with `--batch --no-tty --auto-key-locate clear,local`. Machine-readable `--status-fd 1` is kept strictly separate from `stderr`. |
| **Download integrity** | Exact filename match against the PGP-signed manifest; requires exactly one valid 64-hex SHA-256 checksum. All network calls require HTTPS and TLS 1.2+. |
| **App bundle integrity** | `codesign --verify --deep --strict` is enforced both before copying from the privately mounted DMG and after swapping into `/Applications`. Gatekeeper (`spctl`) is logged as a warning-only check because it can report false failures in certain local environments. |
| **Least privilege** | Runs as your normal user; `sudo` is requested only for `/Applications` filesystem operations when necessary. |

> **Audit before you run:** Never blindly execute a script that installs Bitcoin software. Read [sparrow_verify.sh](sparrow_verify.sh) and independently cross-check Craig Raw's PGP fingerprint (`D4D0D3202FC06849A257B38DE94618334C674B40`) against [sparrowwallet.com/download](https://sparrowwallet.com/download/).

## Troubleshooting

- **`gpg is not installed`** — Install GnuPG via Homebrew: `brew install gnupg`.
- **GitHub API HTTP 403 / rate limit** — Unauthenticated GitHub API requests are rate-limited per IP. Wait a few minutes and re-run `./sparrow_verify.sh`.
- **Sparrow is currently running** — Quit Sparrow (`⌘Q`) when prompted and press Enter. In non-interactive shells (`! -t 0`), close Sparrow before running the script.
- **Permission denied / non-TTY `sudo`** — Run `./sparrow_verify.sh` directly in an interactive terminal without wrapping it in `sudo`; it prompts for administrator credentials only when `/Applications` requires them.
- **Inspecting a failure** — Re-run with `./sparrow_verify.sh --debug` to inspect download URLs, manifest contents, `hdiutil` output, and `codesign -dvv` details.

## Development & Testing

The repository includes an offline-only, zero-dependency test suite compatible with stock macOS `/bin/bash` (Bash 3.2+). Tests use mocked commands and local fixtures under `tests/fixtures/` and never access the network or touch `/Applications`.

```bash
# Syntax check with stock macOS /bin/bash
/bin/bash -n sparrow_verify.sh
/bin/bash -n tests/run_tests.sh

# Static analysis (install with: brew install shellcheck)
shellcheck -s bash sparrow_verify.sh tests/run_tests.sh

# Run full offline test suite
/bin/bash tests/run_tests.sh
```

For isolated testing, `sparrow_verify.sh` also honors optional `SPARROW_INSTALL_DIR` (default: `/Applications`) and `SPARROW_DETACH_RETRY_DELAY` (default: `1`) environment variables.

See [CHANGELOG.md](CHANGELOG.md) for release history.

## License

Licensed under the [MIT License](LICENSE).

---

*This project is an independent community installer and is not officially affiliated with Sparrow Wallet.*
