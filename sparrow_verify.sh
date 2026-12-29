#!/bin/bash
set -euo pipefail

# Script to download, cryptographically verify, and install Sparrow Wallet on macOS.
# Usage: ./sparrow_verify.sh [--debug] [--no-color] [-h|--help]

DEBUG=0
NO_COLOR_FLAG=0
USE_SUDO=0
SWAP_IN_PROGRESS=0

ARCH=""
TEMP_DIR=""
GNUPGHOME_DIR=""
MOUNT_DIR=""
MOUNT_DEV=""
STAGE_PARENT=""
STAGE_PATH=""
BACKUP_PARENT=""
BACKUP_PATH=""
DMG_FILE=""
MANIFEST_FILE=""
MANIFEST_SIG_FILE=""
KEY_FILE=""

INSTALL_DIR="${SPARROW_INSTALL_DIR:-/Applications}"
DEST_PATH="$INSTALL_DIR/Sparrow.app"
EXPECTED_FINGERPRINT="D4D0D3202FC06849A257B38DE94618334C674B40"
DETACH_RETRY_DELAY="${SPARROW_DETACH_RETRY_DELAY:-1}"

USE_COLOR_STDOUT=0
USE_COLOR_STDERR=0
C_BOLD=""
C_DIM=""
C_CYAN=""
C_GREEN=""
C_RESET=""
CE_BOLD=""
CE_YELLOW=""
CE_RED=""
CE_RESET=""

init_colors() {
    USE_COLOR_STDOUT=0
    USE_COLOR_STDERR=0
    C_BOLD=""
    C_DIM=""
    C_CYAN=""
    C_GREEN=""
    C_RESET=""
    CE_BOLD=""
    CE_YELLOW=""
    CE_RED=""
    CE_RESET=""

    if [[ $NO_COLOR_FLAG -eq 1 || -n "${NO_COLOR:-}" || "${TERM:-}" == "dumb" ]]; then
        return 0
    fi

    if [[ -t 1 ]]; then
        USE_COLOR_STDOUT=1
        C_BOLD=$'\033[1m'
        C_DIM=$'\033[2m'
        C_CYAN=$'\033[36m'
        C_GREEN=$'\033[32m'
        C_RESET=$'\033[0m'
    fi

    if [[ -t 2 ]]; then
        USE_COLOR_STDERR=1
        CE_BOLD=$'\033[1m'
        CE_YELLOW=$'\033[33m'
        CE_RED=$'\033[31m'
        CE_RESET=$'\033[0m'
    fi
}

print_banner() {
    if [[ $USE_COLOR_STDOUT -eq 1 ]]; then
        printf '%s%sSparrow Wallet Installer for macOS%s\n' "$C_BOLD" "$C_CYAN" "$C_RESET"
        printf '%sMandatory PGP, SHA-256, and macOS code signature verification%s\n' "$C_DIM" "$C_RESET"
    else
        printf 'Sparrow Wallet Installer for macOS\n'
        printf 'Mandatory PGP, SHA-256, and macOS code signature verification\n'
    fi
}

step() {
    local phase=$1
    local title=$2

    if [[ $USE_COLOR_STDOUT -eq 1 ]]; then
        printf '\n%s%s==> [%s] %s%s\n' "$C_BOLD" "$C_CYAN" "$phase" "$title" "$C_RESET"
    else
        printf '\n==> [%s] %s\n' "$phase" "$title"
    fi
}

info() {
    printf '  %s\n' "$1"
}

success() {
    if [[ $USE_COLOR_STDOUT -eq 1 ]]; then
        printf '  %s✓%s %s\n' "$C_GREEN" "$C_RESET" "$1"
    else
        printf '  [OK] %s\n' "$1"
    fi
}

warn() {
    if [[ $USE_COLOR_STDERR -eq 1 ]]; then
        printf '  %s! Warning:%s %s\n' "$CE_YELLOW" "$CE_RESET" "$1" >&2
    else
        printf 'WARNING: %s\n' "$1" >&2
    fi
}

debug() {
    if [[ $DEBUG -eq 1 ]]; then
        if [[ $USE_COLOR_STDOUT -eq 1 ]]; then
            printf '  %s[debug] %s%s\n' "$C_DIM" "$1" "$C_RESET"
        else
            printf '[DEBUG] %s\n' "$1"
        fi
    fi
}

error_exit() {
    if [[ $USE_COLOR_STDERR -eq 1 ]]; then
        printf '%s%s✗ Error:%s %s\n' "$CE_BOLD" "$CE_RED" "$CE_RESET" "$1" >&2
    else
        printf 'ERROR: %s\n' "$1" >&2
    fi
    exit 1
}

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Downloads, cryptographically verifies, and installs Sparrow Wallet for macOS.
PGP signature, SHA-256 checksum, and macOS code signature checks are mandatory.

Options:
  --debug       Enable detailed debugging information
  --no-color    Disable colored output (also respects NO_COLOR)
  -h, --help    Show this help message and exit

Environment:
  NO_COLOR      Set to any non-empty value to disable colored output
EOF
}

run_install_cmd() {
    if [[ $USE_SUDO -eq 1 ]]; then
        sudo "$@"
    else
        "$@"
    fi
}

detach_dmg_quiet() {
    local target=""

    if [[ -n "$MOUNT_DIR" ]]; then
        target="$MOUNT_DIR"
    elif [[ -n "$MOUNT_DEV" ]]; then
        target="$MOUNT_DEV"
    else
        return 0
    fi

    if ! hdiutil detach "$target" >/dev/null 2>&1; then
        hdiutil detach "$target" -force >/dev/null 2>&1 || true
    fi

    if [[ -n "$MOUNT_DEV" && "$MOUNT_DEV" != "$target" ]]; then
        hdiutil detach "$MOUNT_DEV" -force >/dev/null 2>&1 || true
    fi

    MOUNT_DIR=""
    MOUNT_DEV=""
}

restore_backup() {
    if [[ $SWAP_IN_PROGRESS -ne 1 ]]; then
        return 0
    fi

    if [[ -n "$BACKUP_PATH" && ( -e "$BACKUP_PATH" || -L "$BACKUP_PATH" ) ]]; then
        warn "Installation failed; restoring previous Sparrow.app..."
    else
        warn "Installation failed; removing incomplete Sparrow.app..."
    fi

    if [[ -e "$DEST_PATH" || -L "$DEST_PATH" ]]; then
        run_install_cmd rm -rf "$DEST_PATH" || true
    fi

    if [[ -n "$BACKUP_PATH" && ( -e "$BACKUP_PATH" || -L "$BACKUP_PATH" ) ]]; then
        if run_install_cmd mv "$BACKUP_PATH" "$DEST_PATH"; then
            if [[ -n "$BACKUP_PARENT" && -d "$BACKUP_PARENT" ]]; then
                run_install_cmd rm -rf "$BACKUP_PARENT" >/dev/null 2>&1 || true
            fi
            BACKUP_PARENT=""
            BACKUP_PATH=""
        else
            warn "Failed to automatically restore previous Sparrow.app from $BACKUP_PATH"
        fi
    elif [[ -n "$BACKUP_PARENT" && -d "$BACKUP_PARENT" ]]; then
        run_install_cmd rm -rf "$BACKUP_PARENT" >/dev/null 2>&1 || true
        BACKUP_PARENT=""
        BACKUP_PATH=""
    fi

    SWAP_IN_PROGRESS=0
}

cleanup() {
    local exit_code=$?
    set +e
    trap - EXIT INT TERM

    cd / >/dev/null 2>&1 || true

    detach_dmg_quiet
    restore_backup

    if [[ -n "$STAGE_PARENT" && -d "$STAGE_PARENT" ]]; then
        run_install_cmd rm -rf "$STAGE_PARENT" >/dev/null 2>&1 || true
        STAGE_PARENT=""
    fi

    if [[ -n "$BACKUP_PARENT" && -d "$BACKUP_PARENT" ]]; then
        if [[ -z "$BACKUP_PATH" || ( ! -e "$BACKUP_PATH" && ! -L "$BACKUP_PATH" ) ]]; then
            run_install_cmd rm -rf "$BACKUP_PARENT" >/dev/null 2>&1 || true
            BACKUP_PARENT=""
        fi
    fi

    if [[ -n "$GNUPGHOME_DIR" ]]; then
        if command -v gpgconf >/dev/null 2>&1; then
            gpgconf --homedir "$GNUPGHOME_DIR" --kill all >/dev/null 2>&1 || true
        fi
        rm -rf "$GNUPGHOME_DIR" >/dev/null 2>&1 || true
        GNUPGHOME_DIR=""
    fi

    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
        rm -rf "$TEMP_DIR" >/dev/null 2>&1 || true
        TEMP_DIR=""
    fi

    exit "$exit_code"
}

setup_traps() {
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

parse_args() {
    local arg

    for arg in "$@"; do
        case "$arg" in
            --debug)
                DEBUG=1
                ;;
            --no-color)
                NO_COLOR_FLAG=1
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                printf 'ERROR: Unknown option: %s\n\n' "$arg" >&2
                usage >&2
                exit 2
                ;;
        esac
    done
}

require_macos_and_detect_arch() {
    local os_name
    local machine_arch
    local translated=""

    os_name=$(uname -s)
    if [[ "$os_name" != "Darwin" ]]; then
        error_exit "This installer only supports macOS (Darwin). Detected: $os_name"
    fi

    machine_arch=$(uname -m)
    case "$machine_arch" in
        arm64)
            ARCH="aarch64"
            ;;
        x86_64)
            if command -v sysctl >/dev/null 2>&1; then
                translated=$(sysctl -n sysctl.proc_translated 2>/dev/null || true)
            fi
            if [[ "$translated" == "1" ]]; then
                ARCH="aarch64"
                debug "Detected Apple Silicon running under Rosetta 2; selecting aarch64."
            else
                ARCH="x86_64"
            fi
            ;;
        *)
            error_exit "Unsupported Mac architecture: $machine_arch"
            ;;
    esac
}

check_command() {
    local command_name=$1
    local install_hint=${2:-}

    if ! command -v "$command_name" >/dev/null 2>&1; then
        if [[ -n "$install_hint" ]]; then
            printf 'ERROR: %s is not installed. %s\n' "$command_name" "$install_hint" >&2
        else
            printf 'ERROR: %s is not installed or is not in PATH.\n' "$command_name" >&2
        fi
        return 1
    fi

    return 0
}

check_dependencies() {
    local missing_deps=0
    local required_commands=(curl hdiutil codesign shasum awk sed grep pgrep mktemp tr wc)
    local command_name

    for command_name in "${required_commands[@]}"; do
        if ! check_command "$command_name"; then
            missing_deps=1
        fi
    done

    if ! check_command "gpg" "Install it with: brew install gnupg"; then
        missing_deps=1
    fi

    if [[ ! -x /usr/libexec/PlistBuddy ]] && ! command -v python3 >/dev/null 2>&1; then
        printf 'ERROR: Either /usr/libexec/PlistBuddy or python3 is required to parse hdiutil plist output.\n' >&2
        missing_deps=1
    fi

    if [[ $missing_deps -eq 1 ]]; then
        error_exit "Missing required dependencies. Please install them and try again."
    fi
}

create_working_directory() {
    TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sparrow-install.XXXXXXXXXX") || error_exit "Failed to create temporary directory."
    chmod 700 "$TEMP_DIR" || error_exit "Failed to secure temporary directory."
    cd "$TEMP_DIR" || error_exit "Failed to enter temporary directory: $TEMP_DIR"
    debug "Working in temporary directory: $TEMP_DIR"
}

curl_latest_release_json() {
    local err_file
    local response=""
    local err_msg=""

    err_file=$(mktemp "${TEMP_DIR:-${TMPDIR:-/tmp}}/curl-api-err.XXXXXX") || error_exit "Failed to create temporary error file."

    if ! response=$(curl -fsSL \
        --tlsv1.2 \
        --retry 3 \
        --retry-delay 2 \
        --connect-timeout 15 \
        --max-time 60 \
        --proto '=https' \
        --proto-redir '=https' \
        -H "Accept: application/vnd.github+json" \
        -H "X-GitHub-Api-Version: 2022-11-28" \
        -H "User-Agent: Sparrow-Wallet-Installer-for-macOS" \
        "https://api.github.com/repos/sparrowwallet/sparrow/releases/latest" 2>"$err_file"); then
        err_msg=$(cat "$err_file" 2>/dev/null || true)
        rm -f "$err_file"
        if [[ -n "$err_msg" ]]; then
            printf '%s\n' "$err_msg" >&2
        fi
        if printf '%s' "$err_msg" | grep -q '403'; then
            warn "GitHub API returned HTTP 403 (this is often an unauthenticated rate limit). Wait a few minutes and try again."
        fi
        return 1
    fi

    rm -f "$err_file"
    printf '%s\n' "$response"
}

download_file() {
    local url=$1
    local output_path=$2
    local description=$3
    local progress_args=()

    if [[ -t 2 ]]; then
        progress_args=(--progress-bar)
    else
        progress_args=(-sS)
    fi

    info "Downloading $description..."
    if ! curl -fL \
        --tlsv1.2 \
        --retry 3 \
        --retry-delay 2 \
        --connect-timeout 15 \
        --speed-limit 1024 \
        --speed-time 30 \
        --proto '=https' \
        --proto-redir '=https' \
        "${progress_args[@]}" \
        -o "$output_path" \
        "$url"; then
        error_exit "Failed to download $description from $url"
    fi
}

extract_version() {
    local latest_version_info=$1
    local version=""
    local version_re='^v?[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$'

    if command -v python3 >/dev/null 2>&1; then
        version=$(printf '%s' "$latest_version_info" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if isinstance(data, dict):
    tag = data.get("tag_name")
    if isinstance(tag, str):
        print(tag)
' 2>/dev/null || true)
    fi

    if [[ -z "$version" ]]; then
        version=$(printf '%s' "$latest_version_info" | grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' | sed -n '1s/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' || true)
    fi

    if [[ -z "$version" ]]; then
        return 1
    fi

    if [[ ! "$version" =~ $version_re ]]; then
        printf 'ERROR: Unexpected release tag format: %s\n' "$version" >&2
        return 1
    fi

    printf '%s\n' "$version"
}

check_nonempty_file() {
    local file_path=$1
    local description=$2

    if [[ ! -f "$file_path" || ! -s "$file_path" ]]; then
        error_exit "$description is missing, empty, or not a regular file: $file_path"
    fi
}

setup_gpg_home() {
    # Prefer /tmp to avoid exceeding macOS's 104-byte AF_UNIX path limit for gpg-agent sockets.
    if ! GNUPGHOME_DIR=$(mktemp -d "/tmp/sparrow-gpg.XXXXXX" 2>/dev/null); then
        GNUPGHOME_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sparrow-gpg.XXXXXX") || error_exit "Failed to create temporary GnuPG home."
    fi
    chmod 700 "$GNUPGHOME_DIR" || error_exit "Failed to secure temporary GnuPG home."
    export GNUPGHOME="$GNUPGHOME_DIR"
}

import_and_validate_pgp_key() {
    local import_output
    local imported_primary_fingerprints

    setup_gpg_home

    info "Importing developer's PGP key..."
    if ! import_output=$(gpg --batch --no-tty --import "$KEY_FILE" 2>&1); then
        printf '%s\n' "$import_output" >&2
        error_exit "Failed to import developer's PGP key."
    fi
    debug "$import_output"

    if ! imported_primary_fingerprints=$(gpg --batch --no-tty --with-colons --list-keys 2>/dev/null | awk -F: '
        $1 == "pub" { want_fpr = 1; next }
        want_fpr && $1 == "fpr" { print toupper($10); want_fpr = 0 }
    '); then
        error_exit "Failed to list imported PGP keys."
    fi

    if ! printf '%s\n' "$imported_primary_fingerprints" | grep -Fqx -- "$EXPECTED_FINGERPRINT"; then
        printf 'Imported primary fingerprints:\n' >&2
        printf '%s\n' "$imported_primary_fingerprints" >&2
        error_exit "Imported PGP key did not match expected fingerprint: $EXPECTED_FINGERPRINT"
    fi

    success "PGP key fingerprint verified: $EXPECTED_FINGERPRINT"
}

verify_manifest_signature() {
    local status_file
    local stderr_file
    local status_content=""
    local stderr_content=""
    local bad_status_count
    local goodsig_count
    local valid_primary_fingerprints
    local valid_count
    local signing_primary_fingerprint
    local fpr_re='^[A-F0-9]{40}$'

    info "Verifying manifest PGP signature..."
    status_file=$(mktemp "${TEMP_DIR:-${TMPDIR:-/tmp}}/gpg-status.XXXXXX") || error_exit "Failed to create temporary file for GPG status."
    stderr_file=$(mktemp "${TEMP_DIR:-${TMPDIR:-/tmp}}/gpg-stderr.XXXXXX") || {
        rm -f "$status_file"
        error_exit "Failed to create temporary file for GPG output."
    }

    if ! gpg --batch --no-tty --auto-key-locate clear,local --status-fd 1 --verify "$MANIFEST_SIG_FILE" "$MANIFEST_FILE" >"$status_file" 2>"$stderr_file"; then
        stderr_content=$(cat "$stderr_file" 2>/dev/null || true)
        rm -f "$status_file" "$stderr_file"
        if [[ -n "$stderr_content" ]]; then
            printf '%s\n' "$stderr_content" >&2
        fi
        error_exit "Manifest signature verification failed. Cannot verify the authenticity of the download."
    fi

    status_content=$(cat "$status_file" 2>/dev/null || true)
    stderr_content=$(cat "$stderr_file" 2>/dev/null || true)
    rm -f "$status_file" "$stderr_file"
    debug "$stderr_content"

    bad_status_count=$(printf '%s\n' "$status_content" | awk '
        $1 == "[GNUPG:]" && ($2 == "BADSIG" || $2 == "ERRSIG" || $2 == "EXPSIG" || $2 == "EXPKEYSIG" || $2 == "REVKEYSIG") { count++ }
        END { print count + 0 }
    ')
    if [[ "$bad_status_count" != "0" ]]; then
        printf '%s\n' "$status_content" >&2
        error_exit "Manifest signature status indicates an invalid, expired, or revoked signature or key."
    fi

    goodsig_count=$(printf '%s\n' "$status_content" | awk '
        $1 == "[GNUPG:]" && $2 == "GOODSIG" { count++ }
        END { print count + 0 }
    ')
    if [[ "$goodsig_count" != "1" ]]; then
        printf '%s\n' "$status_content" >&2
        error_exit "Expected exactly one GOODSIG status line, found $goodsig_count."
    fi

    valid_primary_fingerprints=$(printf '%s\n' "$status_content" | awk '
        $1 == "[GNUPG:]" && $2 == "VALIDSIG" && NF >= 12 && $12 != "" { print toupper($12) }
    ')
    valid_count=$(printf '%s\n' "$valid_primary_fingerprints" | sed '/^$/d' | wc -l | tr -d '[:space:]')

    if [[ "$valid_count" != "1" ]]; then
        printf '%s\n' "$status_content" >&2
        error_exit "Expected exactly one VALIDSIG primary fingerprint, found $valid_count."
    fi

    signing_primary_fingerprint=$(printf '%s\n' "$valid_primary_fingerprints" | sed -n '1p')
    if [[ ! "$signing_primary_fingerprint" =~ $fpr_re ]]; then
        printf '%s\n' "$status_content" >&2
        error_exit "Invalid VALIDSIG primary fingerprint: $signing_primary_fingerprint"
    fi

    if [[ "$signing_primary_fingerprint" != "$EXPECTED_FINGERPRINT" ]]; then
        printf '%s\n' "$status_content" >&2
        error_exit "Manifest was signed by unexpected primary key $signing_primary_fingerprint. Expected: $EXPECTED_FINGERPRINT"
    fi

    success "Manifest signature verified (signed by $EXPECTED_FINGERPRINT)"
}

extract_expected_checksum() {
    local manifest_path=$1
    local target_filename=$2
    local matches
    local match_count
    local checksum
    local sha256_re='^[0-9a-f]{64}$'

    if [[ ! -f "$manifest_path" ]]; then
        error_exit "Manifest file not found: $manifest_path"
    fi

    matches=$(TARGET_FILENAME="$target_filename" awk '
        {
            sub(/\r$/, "")
            if ($0 ~ /^[[:space:]]*$/) {
                next
            }
            if (match($0, /^[^[:space:]]+[[:space:]]+/)) {
                digest = $1
                filename = substr($0, RLENGTH + 1)
                sub(/^\*/, "", filename)
                sub(/^\.\//, "", filename)
                if (filename == ENVIRON["TARGET_FILENAME"]) {
                    print tolower(digest)
                }
            }
        }
    ' "$manifest_path")

    match_count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d '[:space:]')
    if [[ "$match_count" != "1" ]]; then
        error_exit "Expected exactly one checksum match for $target_filename in manifest, found $match_count."
    fi

    checksum=$(printf '%s\n' "$matches" | sed '/^$/d' | sed -n '1p')
    if [[ ! "$checksum" =~ $sha256_re ]]; then
        error_exit "Manifest checksum for $target_filename is not a valid 64-character SHA-256 hex digest: $checksum"
    fi

    printf '%s\n' "$checksum"
}

verify_dmg_checksum() {
    local downloaded_checksum
    local expected_checksum
    local sha256_re='^[0-9a-f]{64}$'

    info "Calculating SHA-256 checksum of $DMG_FILE..."

    if ! downloaded_checksum=$(shasum -a 256 -- "$DMG_FILE" | awk '{print tolower($1)}'); then
        error_exit "Failed to calculate SHA-256 checksum for $DMG_FILE"
    fi

    if [[ ! "$downloaded_checksum" =~ $sha256_re ]]; then
        error_exit "Calculated checksum is not a valid lowercase SHA-256 digest: $downloaded_checksum"
    fi

    expected_checksum=$(extract_expected_checksum "$MANIFEST_FILE" "$DMG_FILE")

    debug "Computed SHA-256: $downloaded_checksum"
    debug "Expected SHA-256: $expected_checksum"

    if [[ "$downloaded_checksum" != "$expected_checksum" ]]; then
        printf 'Computed SHA-256: %s\n' "$downloaded_checksum" >&2
        printf 'Expected SHA-256: %s\n' "$expected_checksum" >&2
        error_exit "Checksum verification failed. The downloaded file may be corrupted or tampered with."
    fi

    success "SHA-256 checksum verified ($downloaded_checksum)"
}

debug_verification_files() {
    if [[ $DEBUG -ne 1 ]]; then
        return 0
    fi

    debug "Manifest content:"
    cat "$MANIFEST_FILE"
    printf '\n'
    if command -v xxd >/dev/null 2>&1; then
        debug "Manifest signature (first 100 bytes):"
        xxd -l 100 "$MANIFEST_SIG_FILE"
    elif command -v hexdump >/dev/null 2>&1; then
        debug "Manifest signature (first 100 bytes):"
        hexdump -C -n 100 "$MANIFEST_SIG_FILE"
    fi
    debug "Downloaded file sizes:"
    ls -la "$DMG_FILE" "$MANIFEST_FILE" "$MANIFEST_SIG_FILE" "$KEY_FILE"
}

parse_plist_field_with_plistbuddy() {
    local plist_path=$1
    local field_name=$2
    local index
    local value

    for ((index = 0; index < 50; index++)); do
        if ! /usr/libexec/PlistBuddy -c "Print :system-entities:$index" "$plist_path" >/dev/null 2>&1; then
            break
        fi
        value=$(/usr/libexec/PlistBuddy -c "Print :system-entities:$index:$field_name" "$plist_path" 2>/dev/null || true)
        if [[ -n "$value" ]]; then
            printf '%s\n' "$value"
            return 0
        fi
    done

    return 1
}

parse_plist_field_with_python() {
    local plist_path=$1
    local field_name=$2

    python3 -c '
import plistlib
import sys

with open(sys.argv[1], "rb") as plist_file:
    data = plistlib.load(plist_file)

field = sys.argv[2]
for entity in data.get("system-entities", []):
    value = entity.get(field)
    if value:
        print(value)
        sys.exit(0)

sys.exit(1)
' "$plist_path" "$field_name"
}

parse_mount_point_with_plistbuddy() {
    parse_plist_field_with_plistbuddy "$1" "mount-point"
}

parse_mount_point_with_python() {
    parse_plist_field_with_python "$1" "mount-point"
}

parse_mount_point() {
    local plist_path=$1

    if [[ -x /usr/libexec/PlistBuddy ]]; then
        parse_mount_point_with_plistbuddy "$plist_path"
        return $?
    fi

    parse_mount_point_with_python "$plist_path"
}

parse_dev_entry() {
    local plist_path=$1

    if [[ -x /usr/libexec/PlistBuddy ]]; then
        parse_plist_field_with_plistbuddy "$plist_path" "dev-entry"
        return $?
    fi

    parse_plist_field_with_python "$plist_path" "dev-entry"
}

mount_dmg() {
    local attach_plist
    local attach_err
    local mount_root
    local err_content=""

    info "Mounting DMG image..."
    attach_plist="$TEMP_DIR/hdiutil-attach.plist"
    attach_err="$TEMP_DIR/hdiutil-attach.err"
    mount_root="$TEMP_DIR/mnt"
    mkdir -p "$mount_root" || error_exit "Failed to create private DMG mount directory."

    if ! hdiutil attach -plist -nobrowse -noverify -noautoopen -mountrandom "$mount_root" "$DMG_FILE" < /dev/null > "$attach_plist" 2> "$attach_err"; then
        err_content=$(cat "$attach_err" 2>/dev/null || true)
        if [[ -n "$err_content" ]]; then
            printf '%s\n' "$err_content" >&2
        fi
        error_exit "Failed to mount the DMG file."
    fi

    err_content=$(cat "$attach_err" 2>/dev/null || true)
    if [[ -n "$err_content" ]]; then
        debug "$err_content"
    fi

    MOUNT_DEV=$(parse_dev_entry "$attach_plist" 2>/dev/null || true)

    if ! MOUNT_DIR=$(parse_mount_point "$attach_plist"); then
        error_exit "Failed to find the DMG mount point in hdiutil plist output."
    fi

    if [[ -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
        error_exit "DMG mount point is invalid: $MOUNT_DIR"
    fi

    debug "DMG mounted at: $MOUNT_DIR (device: ${MOUNT_DEV:-unknown})"
    success "DMG mounted"
}

detach_dmg() {
    local target=""
    local attempt
    local detach_output=""

    if [[ -n "$MOUNT_DIR" ]]; then
        target="$MOUNT_DIR"
    elif [[ -n "$MOUNT_DEV" ]]; then
        target="$MOUNT_DEV"
    else
        return 0
    fi

    info "Unmounting DMG..."
    for attempt in 1 2 3; do
        if detach_output=$(hdiutil detach "$target" 2>&1); then
            debug "$detach_output"
            MOUNT_DIR=""
            MOUNT_DEV=""
            success "DMG unmounted"
            return 0
        fi
        debug "Graceful detach attempt $attempt failed: $detach_output"
        if [[ "$DETACH_RETRY_DELAY" != "0" ]]; then
            sleep "$DETACH_RETRY_DELAY"
        fi
    done

    for attempt in 1 2 3; do
        if detach_output=$(hdiutil detach "$target" -force 2>&1); then
            debug "$detach_output"
            MOUNT_DIR=""
            MOUNT_DEV=""
            success "DMG unmounted"
            return 0
        fi
        debug "Force detach attempt $attempt failed: $detach_output"
        if [[ "$DETACH_RETRY_DELAY" != "0" ]]; then
            sleep "$DETACH_RETRY_DELAY"
        fi
    done

    if [[ -n "$MOUNT_DEV" && "$MOUNT_DEV" != "$target" ]]; then
        if detach_output=$(hdiutil detach "$MOUNT_DEV" -force 2>&1); then
            debug "$detach_output"
            MOUNT_DIR=""
            MOUNT_DEV=""
            success "DMG unmounted"
            return 0
        fi
    fi

    warn "Could not unmount DMG cleanly ($target). You may eject it manually from Finder."
    debug "$detach_output"
    MOUNT_DIR=""
    MOUNT_DEV=""
    return 0
}

verify_codesign_hard() {
    local app_path=$1
    local context=$2
    local output
    local details=""

    if [[ ! -d "$app_path" ]]; then
        error_exit "Application bundle not found for code signature verification: $app_path"
    fi

    info "Verifying macOS code signature for $context..."
    if output=$(codesign --verify --deep --strict "$app_path" 2>&1); then
        if [[ $DEBUG -eq 1 ]]; then
            details=$(codesign -dvv "$app_path" 2>&1 || true)
            debug "$details"
        fi
        success "macOS code signature verified for $context"
    else
        if [[ -n "$output" ]]; then
            printf '%s\n' "$output" >&2
        fi
        error_exit "macOS code signature verification failed for $context."
    fi
}

assess_gatekeeper_warn() {
    local app_path=$1
    local context=$2
    local output

    if ! command -v spctl >/dev/null 2>&1; then
        warn "spctl is not available; skipping Gatekeeper assessment for $context."
        return 0
    fi

    info "Assessing $context with Gatekeeper..."
    if output=$(spctl --assess --type execute --verbose=4 "$app_path" 2>&1); then
        success "Gatekeeper assessment passed for $context"
        if [[ -n "$output" ]]; then
            debug "$output"
        fi
    else
        warn "Gatekeeper assessment failed for $context. Continuing because this can fail in development environments."
        if [[ -n "$output" ]]; then
            debug "$output"
        fi
    fi
}

wait_for_sparrow_to_exit() {
    if ! pgrep -x "Sparrow" >/dev/null 2>&1; then
        return 0
    fi

    warn "Sparrow is currently running. Please close it before continuing."
    if [[ ! -t 0 ]]; then
        error_exit "Sparrow is running and stdin is not a TTY, so the installer cannot prompt. Close Sparrow and run the script again."
    fi

    while pgrep -x "Sparrow" >/dev/null 2>&1; do
        if ! read -r -p "  Press Enter after closing Sparrow to continue (or Ctrl+C to cancel)... " _; then
            error_exit "Failed to read confirmation."
        fi
        if pgrep -x "Sparrow" >/dev/null 2>&1; then
            warn "Sparrow is still running. Please quit Sparrow completely before continuing."
        fi
    done

    success "Sparrow is closed"
}

prepare_install_privileges() {
    local need_sudo=0

    if [[ $EUID -eq 0 ]]; then
        USE_SUDO=0
        return 0
    fi

    if [[ ! -w "$INSTALL_DIR" ]]; then
        need_sudo=1
    elif [[ -e "$DEST_PATH" && ! -L "$DEST_PATH" && ! -O "$DEST_PATH" ]]; then
        # Existing bundle is owned by another user (e.g. root from an earlier sudo install);
        # sudo may be needed to cleanly remove the backup after swapping.
        need_sudo=1
    fi

    if [[ $need_sudo -eq 0 ]]; then
        USE_SUDO=0
        return 0
    fi

    USE_SUDO=1
    if ! command -v sudo >/dev/null 2>&1; then
        error_exit "Administrator privileges are required to write to $INSTALL_DIR, but sudo is not available."
    fi

    if ! sudo -n true >/dev/null 2>&1; then
        if [[ ! -t 0 ]]; then
            error_exit "Administrator privileges are required to write to $INSTALL_DIR, and stdin is not a TTY to prompt for a password."
        fi
        info "Administrator privileges are required to write to $INSTALL_DIR."
        if ! sudo -v; then
            error_exit "Failed to obtain administrator privileges for $INSTALL_DIR."
        fi
    fi
}

create_application_stage() {
    prepare_install_privileges

    STAGE_PARENT=$(run_install_cmd mktemp -d "$INSTALL_DIR/.Sparrow.install.XXXXXX") || error_exit "Failed to create staging directory under $INSTALL_DIR."
    run_install_cmd chmod 755 "$STAGE_PARENT" || error_exit "Failed to set permissions on staging directory."
    STAGE_PATH="$STAGE_PARENT/Sparrow.app"

    info "Staging Sparrow.app under $INSTALL_DIR..."
    if ! run_install_cmd cp -RpP "$MOUNT_DIR/Sparrow.app" "$STAGE_PARENT/"; then
        error_exit "Failed to stage Sparrow.app under $INSTALL_DIR."
    fi

    if [[ ! -d "$STAGE_PATH" ]]; then
        error_exit "Staged Sparrow.app was not created at $STAGE_PATH."
    fi
}

swap_staged_app_into_place() {
    BACKUP_PARENT=""
    BACKUP_PATH=""

    if [[ -e "$DEST_PATH" || -L "$DEST_PATH" ]]; then
        BACKUP_PARENT=$(run_install_cmd mktemp -d "$INSTALL_DIR/.Sparrow.backup.XXXXXX") || error_exit "Failed to create backup directory under $INSTALL_DIR."
        BACKUP_PATH="$BACKUP_PARENT/Sparrow.app"

        info "Existing Sparrow.app found; moving it to a temporary backup..."
        if ! run_install_cmd mv "$DEST_PATH" "$BACKUP_PATH"; then
            error_exit "Failed to move existing Sparrow.app to backup."
        fi
    fi

    SWAP_IN_PROGRESS=1

    info "Installing staged Sparrow.app to $INSTALL_DIR..."
    if ! run_install_cmd mv "$STAGE_PATH" "$DEST_PATH"; then
        error_exit "Failed to move staged Sparrow.app into place."
    fi

    if [[ -n "$STAGE_PARENT" && -d "$STAGE_PARENT" ]]; then
        run_install_cmd rmdir "$STAGE_PARENT" >/dev/null 2>&1 || true
        STAGE_PARENT=""
    fi
}

finish_successful_swap() {
    # Mark swap committed before removing backup so a backup cleanup warning
    # can never trigger rollback of an already-verified installation.
    SWAP_IN_PROGRESS=0

    if [[ -n "$BACKUP_PARENT" && -d "$BACKUP_PARENT" ]]; then
        if ! run_install_cmd rm -rf "$BACKUP_PARENT"; then
            warn "New Sparrow.app is installed and verified, but removing old backup failed: $BACKUP_PARENT"
        fi
    fi

    BACKUP_PARENT=""
    BACKUP_PATH=""
}

main() {
    local latest_version_info
    local version
    local asset_version
    local dmg_url
    local manifest_url
    local manifest_sig_url
    local key_url

    parse_args "$@"
    init_colors
    setup_traps

    print_banner
    if [[ $DEBUG -eq 1 ]]; then
        debug "Debug mode enabled"
    fi

    require_macos_and_detect_arch
    check_dependencies
    create_working_directory

    step "1/6" "Detecting latest Sparrow Wallet release"
    if ! latest_version_info=$(curl_latest_release_json); then
        error_exit "Failed to fetch latest version information from GitHub."
    fi

    if ! version=$(extract_version "$latest_version_info"); then
        error_exit "Failed to extract a valid version from GitHub API response."
    fi

    asset_version=${version#v}
    success "Latest release: $version (architecture: $ARCH)"

    DMG_FILE="Sparrow-$asset_version-$ARCH.dmg"
    MANIFEST_FILE="sparrow-$asset_version-manifest.txt"
    MANIFEST_SIG_FILE="$MANIFEST_FILE.asc"
    KEY_FILE="pgp_keys.asc"

    dmg_url="https://github.com/sparrowwallet/sparrow/releases/download/$version/$DMG_FILE"
    manifest_url="https://github.com/sparrowwallet/sparrow/releases/download/$version/$MANIFEST_FILE"
    manifest_sig_url="https://github.com/sparrowwallet/sparrow/releases/download/$version/$MANIFEST_SIG_FILE"
    key_url="https://keybase.io/craigraw/pgp_keys.asc"

    debug "DMG URL: $dmg_url"
    debug "Manifest URL: $manifest_url"
    debug "Manifest signature URL: $manifest_sig_url"
    debug "Key URL: $key_url"

    step "2/6" "Downloading release artifacts"
    download_file "$dmg_url" "$DMG_FILE" "Sparrow Wallet DMG ($DMG_FILE)"
    check_nonempty_file "$DMG_FILE" "DMG file"

    download_file "$manifest_url" "$MANIFEST_FILE" "manifest file"
    download_file "$manifest_sig_url" "$MANIFEST_SIG_FILE" "manifest signature"
    download_file "$key_url" "$KEY_FILE" "developer's PGP key"

    check_nonempty_file "$MANIFEST_FILE" "Manifest file"
    check_nonempty_file "$MANIFEST_SIG_FILE" "Manifest signature file"
    check_nonempty_file "$KEY_FILE" "PGP key file"

    debug_verification_files

    step "3/6" "Verifying PGP signature and SHA-256 checksum"
    import_and_validate_pgp_key
    verify_manifest_signature
    verify_dmg_checksum

    step "4/6" "Mounting DMG and verifying macOS code signature"
    mount_dmg

    if [[ ! -d "$MOUNT_DIR/Sparrow.app" ]]; then
        error_exit "Could not find Sparrow.app in the mounted DMG."
    fi

    verify_codesign_hard "$MOUNT_DIR/Sparrow.app" "mounted Sparrow.app"
    assess_gatekeeper_warn "$MOUNT_DIR/Sparrow.app" "mounted Sparrow.app"

    step "5/6" "Installing Sparrow.app to $INSTALL_DIR"
    wait_for_sparrow_to_exit
    create_application_stage
    swap_staged_app_into_place

    verify_codesign_hard "$DEST_PATH" "installed Sparrow.app"
    finish_successful_swap

    step "6/6" "Cleaning up"
    detach_dmg

    printf '\n'
    success "Sparrow Wallet $version ($ARCH) installed to $DEST_PATH"
    info "Verified PGP key: $EXPECTED_FINGERPRINT"
    info "You can now launch Sparrow from $INSTALL_DIR or Launchpad."
}

if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]:-}" == "$0" ]]; then
    main "$@"
fi
