#!/bin/bash
set -euo pipefail

# Offline automated test suite for sparrow_verify.sh.
# Compatible with stock macOS /bin/bash (Bash 3.2+).
# Never touches the network or /Applications.

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
TARGET_SCRIPT="$REPO_ROOT/sparrow_verify.sh"
FIXTURES_DIR="$SCRIPT_DIR/fixtures"

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0

TEST_WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sparrow-tests.XXXXXXXXXX")

# Invoked indirectly via EXIT trap.
# shellcheck disable=SC2329
cleanup_tests() {
    local exit_code=$?
    set +e
    if [[ -n "${TEST_WORK_DIR:-}" && -d "$TEST_WORK_DIR" ]]; then
        rm -rf "$TEST_WORK_DIR" >/dev/null 2>&1 || true
    fi
    exit "$exit_code"
}
trap cleanup_tests EXIT

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  [PASS] %s\n' "$1"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '  [FAIL] %s\n' "$1" >&2
    if [[ -n "${2:-}" ]]; then
        printf '         %s\n' "$2" >&2
    fi
}

skip() {
    SKIP_COUNT=$((SKIP_COUNT + 1))
    printf '  [SKIP] %s\n' "$1"
}

section() {
    printf '\n==> %s\n' "$1"
}

assert_eq() {
    local expected=$1
    local actual=$2
    local name=$3

    if [[ "$expected" == "$actual" ]]; then
        pass "$name"
    else
        fail "$name" "expected: [$expected], actual: [$actual]"
    fi
}

assert_contains() {
    local haystack=$1
    local needle=$2
    local name=$3

    if printf '%s' "$haystack" | grep -Fq -- "$needle"; then
        pass "$name"
    else
        fail "$name" "expected output to contain [$needle], got: [$haystack]"
    fi
}

assert_not_contains() {
    local haystack=$1
    local needle=$2
    local name=$3

    if printf '%s' "$haystack" | grep -Fq -- "$needle"; then
        fail "$name" "did not expect output to contain [$needle]"
    else
        pass "$name"
    fi
}

assert_no_ansi() {
    local text=$1
    local name=$2
    local esc=$'\033'

    if printf '%s' "$text" | grep -Fq -- "$esc"; then
        fail "$name" "found unexpected ANSI escape sequence in output"
    else
        pass "$name"
    fi
}

# ---------------------------------------------------------------------------
# 1. Static analysis & Bash 3.2 syntax checks
# ---------------------------------------------------------------------------
section "Static analysis & Bash 3.2 compatibility"

if /bin/bash -n "$TARGET_SCRIPT"; then
    pass "/bin/bash -n sparrow_verify.sh"
else
    fail "/bin/bash -n sparrow_verify.sh"
fi

if /bin/bash -n "$0"; then
    pass "/bin/bash -n tests/run_tests.sh"
else
    fail "/bin/bash -n tests/run_tests.sh"
fi

if [[ -x "$TARGET_SCRIPT" ]]; then
    pass "sparrow_verify.sh is executable"
else
    fail "sparrow_verify.sh is executable"
fi

# Ensure no Bash 4+ constructs appear in sparrow_verify.sh (excluding comment lines).
bash4_hits=$(grep -nE '^[^#]*(\bdeclare[[:space:]]+-[a-zA-Z]*[Anlgu]|\b(mapfile|readarray)\b|\|\&|\&>>|\$\{[^}]*(,,|\^\^)\}|;;&|;&)' "$TARGET_SCRIPT" || true)
if [[ -z "$bash4_hits" ]]; then
    pass "No Bash 4+ constructs found in sparrow_verify.sh"
else
    fail "No Bash 4+ constructs found in sparrow_verify.sh" "$bash4_hits"
fi

if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -s bash "$TARGET_SCRIPT" "$0"; then
        pass "shellcheck passes cleanly on sparrow_verify.sh and tests/run_tests.sh"
    else
        fail "shellcheck reported warnings or errors"
    fi
else
    skip "shellcheck not installed locally (enforced when installed / in CI)"
fi

# ---------------------------------------------------------------------------
# 2. CLI argument parsing & color safety
# ---------------------------------------------------------------------------
section "CLI argument parsing & non-TTY / NO_COLOR safety"

stdout_file="$TEST_WORK_DIR/cli.out"
stderr_file="$TEST_WORK_DIR/cli.err"

rc=0
/bin/bash "$TARGET_SCRIPT" --help >"$stdout_file" 2>"$stderr_file" || rc=$?
assert_eq "0" "$rc" "--help exits 0"
assert_contains "$(cat "$stdout_file")" "Usage:" "--help prints Usage to stdout"
assert_eq "" "$(cat "$stderr_file")" "--help prints nothing to stderr"
assert_no_ansi "$(cat "$stdout_file")" "--help non-TTY output has no ANSI codes"

rc=0
/bin/bash "$TARGET_SCRIPT" -h >"$stdout_file" 2>"$stderr_file" || rc=$?
assert_eq "0" "$rc" "-h exits 0"
assert_contains "$(cat "$stdout_file")" "--no-color" "-h documents --no-color"

rc=0
/bin/bash "$TARGET_SCRIPT" --debug --help >"$stdout_file" 2>"$stderr_file" || rc=$?
assert_eq "0" "$rc" "--debug --help exits 0"
assert_not_contains "$(cat "$stdout_file")" "Debug mode enabled" "--debug --help does not emit debug banner before usage"

rc=0
NO_COLOR=1 /bin/bash "$TARGET_SCRIPT" --no-color --help >"$stdout_file" 2>"$stderr_file" || rc=$?
assert_eq "0" "$rc" "NO_COLOR=1 --no-color --help exits 0"
assert_no_ansi "$(cat "$stdout_file")" "NO_COLOR=1 produces no ANSI codes"

for bad_arg in "--invalid-flag" "--skip-verify" "--insecure-skip-all-verification" "unexpected-positional"; do
    rc=0
    /bin/bash "$TARGET_SCRIPT" "$bad_arg" >"$stdout_file" 2>"$stderr_file" || rc=$?
    assert_eq "2" "$rc" "unknown arg ($bad_arg) exits 2"
    assert_eq "" "$(cat "$stdout_file")" "unknown arg ($bad_arg) writes nothing to stdout"
    assert_contains "$(cat "$stderr_file")" "Unknown option: $bad_arg" "unknown arg ($bad_arg) reports exact offending option"
    assert_contains "$(cat "$stderr_file")" "Usage:" "unknown arg ($bad_arg) prints usage to stderr"
done

# Verify sourcing the script has no side effects and installs no EXIT trap.
trap_output=$(/bin/bash -c '
    set -euo pipefail
    source "$1"
    trap -p EXIT
' _ "$TARGET_SCRIPT")
assert_eq "" "$trap_output" "sourcing sparrow_verify.sh does not register an EXIT trap"

# ---------------------------------------------------------------------------
# 3. OS & Architecture detection (including Rosetta 2)
# ---------------------------------------------------------------------------
section "OS & Architecture detection"

arch_out=$(/bin/bash -c '
    set -euo pipefail
    source "$1"
    uname() {
        if [[ "$1" == "-s" ]]; then echo "Darwin"; else echo "arm64"; fi
    }
    require_macos_and_detect_arch
    printf "%s" "$ARCH"
' _ "$TARGET_SCRIPT")
assert_eq "aarch64" "$arch_out" "Darwin arm64 maps to aarch64"

arch_out=$(/bin/bash -c '
    set -euo pipefail
    source "$1"
    uname() {
        if [[ "$1" == "-s" ]]; then echo "Darwin"; else echo "x86_64"; fi
    }
    sysctl() { echo "0"; }
    require_macos_and_detect_arch
    printf "%s" "$ARCH"
' _ "$TARGET_SCRIPT")
assert_eq "x86_64" "$arch_out" "Darwin native x86_64 maps to x86_64"

arch_out=$(/bin/bash -c '
    set -euo pipefail
    source "$1"
    uname() {
        if [[ "$1" == "-s" ]]; then echo "Darwin"; else echo "x86_64"; fi
    }
    sysctl() { echo "1"; }
    require_macos_and_detect_arch
    printf "%s" "$ARCH"
' _ "$TARGET_SCRIPT")
assert_eq "aarch64" "$arch_out" "Darwin x86_64 under Rosetta 2 maps to aarch64"

rc=0
err_out=$(/bin/bash -c '
    set -euo pipefail
    source "$1"
    uname() { echo "Linux"; }
    require_macos_and_detect_arch
' _ "$TARGET_SCRIPT" 2>&1) || rc=$?
assert_eq "1" "$rc" "non-Darwin OS fails"
assert_contains "$err_out" "only supports macOS" "non-Darwin OS prints helpful error"

rc=0
err_out=$(/bin/bash -c '
    set -euo pipefail
    source "$1"
    uname() {
        if [[ "$1" == "-s" ]]; then echo "Darwin"; else echo "ppc64"; fi
    }
    require_macos_and_detect_arch
' _ "$TARGET_SCRIPT" 2>&1) || rc=$?
assert_eq "1" "$rc" "unsupported arch fails"
assert_contains "$err_out" "Unsupported Mac architecture: ppc64" "unsupported arch prints helpful error"

# ---------------------------------------------------------------------------
# 4. Version extraction (python3 + grep/sed fallback + malicious tag rejection)
# ---------------------------------------------------------------------------
section "GitHub release version parsing"

run_extract_version() {
    local json_input=$1
    local use_fallback=${2:-0}

    /bin/bash -c '
        set -euo pipefail
        source "$1"
        if [[ "$3" == "1" ]]; then
            # Shadow python3 so grep/sed fallback runs.
            command() {
                if [[ "${1:-}" == "-v" && "${2:-}" == "python3" ]]; then
                    return 1
                fi
                builtin command "$@"
            }
        fi
        extract_version "$2"
    ' _ "$TARGET_SCRIPT" "$json_input" "$use_fallback"
}

assert_eq "2.1.3" "$(run_extract_version '{"id": 1, "tag_name": "2.1.3", "draft": false}' 0)" "extract_version parses 2.1.3 (python3)"
assert_eq "v2.2.0" "$(run_extract_version '{"tag_name": "v2.2.0"}' 0)" "extract_version parses v-prefixed tag (python3)"
assert_eq "2.1.3.1" "$(run_extract_version '{"tag_name": "2.1.3.1"}' 0)" "extract_version parses 4-part numeric tag (python3)"
assert_eq "2.1.3" "$(run_extract_version '{"id": 1, "tag_name": "2.1.3", "draft": false}' 1)" "extract_version parses 2.1.3 (grep/sed fallback)"
assert_eq "v2.2.0" "$(run_extract_version '{"tag_name": "v2.2.0"}' 1)" "extract_version parses v-prefixed tag (grep/sed fallback)"

for bad_json in \
    '{"tag_name": "2.1.3/../../etc/passwd"}' \
    '{"tag_name": "2.1.3-beta1"}' \
    '{"tag_name": "2.1.3; rm -rf /"}' \
    '{"tag_name": null}' \
    '{"tag_name": ""}' \
    '{}' \
    '[]' \
    'not-json'
do
    rc=0
    run_extract_version "$bad_json" 0 >/dev/null 2>&1 || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        pass "extract_version rejects invalid payload: $bad_json"
    else
        fail "extract_version rejects invalid payload: $bad_json" "unexpectedly succeeded"
    fi
done

# ---------------------------------------------------------------------------
# 5. Manifest checksum parsing & SHA-256 verification
# ---------------------------------------------------------------------------
section "Manifest checksum parsing & SHA-256 verification"

manifest_dir="$TEST_WORK_DIR/manifest"
mkdir -p "$manifest_dir"

sample_dmg="$manifest_dir/Sparrow-2.1.3-aarch64.dmg"
printf 'fake-sparrow-dmg-payload-for-offline-tests\n' > "$sample_dmg"
real_sha=$(shasum -a 256 -- "$sample_dmg" | awk '{print tolower($1)}')
other_sha="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
upper_sha=$(printf '%s' "$real_sha" | tr 'a-f' 'A-F')

# Standard manifest + CRLF + binary '*' + './' + substring decoys
printf '%s  Sparrow-2.1.3-aarch64.dmg.asc\n%s  Sparrow-2.1.3-aarch64.dmg2\n%s  Sparrow-2.1.3-aarch64.dmg\r\n' \
    "$other_sha" "$other_sha" "$real_sha" > "$manifest_dir/standard.txt"

got_sha=$(/bin/bash -c 'set -euo pipefail; source "$1"; extract_expected_checksum "$2" "$3"' _ "$TARGET_SCRIPT" "$manifest_dir/standard.txt" "Sparrow-2.1.3-aarch64.dmg")
assert_eq "$real_sha" "$got_sha" "extract_expected_checksum handles CRLF and ignores substring decoys"

printf '%s *Sparrow-2.1.3-aarch64.dmg\n' "$real_sha" > "$manifest_dir/star.txt"
got_sha=$(/bin/bash -c 'set -euo pipefail; source "$1"; extract_expected_checksum "$2" "$3"' _ "$TARGET_SCRIPT" "$manifest_dir/star.txt" "Sparrow-2.1.3-aarch64.dmg")
assert_eq "$real_sha" "$got_sha" "extract_expected_checksum handles binary '*' prefix"

printf '%s  ./Sparrow-2.1.3-aarch64.dmg\n' "$upper_sha" > "$manifest_dir/dot_upper.txt"
got_sha=$(/bin/bash -c 'set -euo pipefail; source "$1"; extract_expected_checksum "$2" "$3"' _ "$TARGET_SCRIPT" "$manifest_dir/dot_upper.txt" "Sparrow-2.1.3-aarch64.dmg")
assert_eq "$real_sha" "$got_sha" "extract_expected_checksum handles './' prefix and normalizes uppercase hex"

# Duplicate entry fails
printf '%s  Sparrow-2.1.3-aarch64.dmg\n%s  Sparrow-2.1.3-aarch64.dmg\n' "$real_sha" "$other_sha" > "$manifest_dir/dup.txt"
rc=0
/bin/bash -c 'set -euo pipefail; source "$1"; extract_expected_checksum "$2" "$3"' _ "$TARGET_SCRIPT" "$manifest_dir/dup.txt" "Sparrow-2.1.3-aarch64.dmg" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "extract_expected_checksum rejects duplicate filename entries"

# Missing entry fails
rc=0
/bin/bash -c 'set -euo pipefail; source "$1"; extract_expected_checksum "$2" "$3"' _ "$TARGET_SCRIPT" "$manifest_dir/standard.txt" "Sparrow-9.9.9-aarch64.dmg" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "extract_expected_checksum rejects missing filename"

# Malformed checksum fails
printf 'not-a-valid-sha256  Sparrow-2.1.3-aarch64.dmg\n' > "$manifest_dir/badhex.txt"
rc=0
err_out=$(/bin/bash -c 'set -euo pipefail; source "$1"; extract_expected_checksum "$2" "$3"' _ "$TARGET_SCRIPT" "$manifest_dir/badhex.txt" "Sparrow-2.1.3-aarch64.dmg" 2>&1) || rc=$?
assert_eq "1" "$rc" "extract_expected_checksum rejects malformed digest"
assert_contains "$err_out" "not a valid 64-character SHA-256 hex digest" "malformed digest error message is clear"

# End-to-end verify_dmg_checksum: valid and tampered
rc=0
(cd "$manifest_dir" && /bin/bash -c '
    set -euo pipefail
    source "$1"
    DMG_FILE="Sparrow-2.1.3-aarch64.dmg"
    MANIFEST_FILE="standard.txt"
    verify_dmg_checksum
' _ "$TARGET_SCRIPT") >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "verify_dmg_checksum succeeds on valid DMG"

printf 'tampered' >> "$sample_dmg"
rc=0
err_out=$(cd "$manifest_dir" && /bin/bash -c '
    set -euo pipefail
    source "$1"
    DMG_FILE="Sparrow-2.1.3-aarch64.dmg"
    MANIFEST_FILE="standard.txt"
    verify_dmg_checksum
' _ "$TARGET_SCRIPT" 2>&1) || rc=$?
assert_eq "1" "$rc" "verify_dmg_checksum fails on tampered DMG"
assert_contains "$err_out" "Checksum verification failed" "tampered DMG reports checksum failure"

# ---------------------------------------------------------------------------
# 6. PGP key validation & signature verification (mocked + real offline gpg)
# ---------------------------------------------------------------------------
section "PGP signature verification integrity"

# 6a. Mocked gpg security edge cases (stderr injection, EXPKEYSIG, wrong fingerprint, duplicate VALIDSIG)
pgp_mock_dir="$TEST_WORK_DIR/pgp-mock"
mkdir -p "$pgp_mock_dir"
printf 'manifest\n' > "$pgp_mock_dir/manifest.txt"
printf 'sig\n' > "$pgp_mock_dir/manifest.txt.asc"

# Fake VALIDSIG printed to stderr MUST NOT bypass verification
rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    TEMP_DIR="$2"
    MANIFEST_FILE="$2/manifest.txt"
    MANIFEST_SIG_FILE="$2/manifest.txt.asc"
    gpg() {
        printf "[GNUPG:] GOODSIG 1234567890ABCDEF Attacker\n" >&2
        printf "[GNUPG:] VALIDSIG %s 2026-01-01 1 0 4 0 1 8 00 %s\n" "$EXPECTED_FINGERPRINT" "$EXPECTED_FINGERPRINT" >&2
        return 0
    }
    verify_manifest_signature
' _ "$TARGET_SCRIPT" "$pgp_mock_dir" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "verify_manifest_signature ignores fake [GNUPG:] lines injected on stderr"

# EXPKEYSIG alongside VALIDSIG MUST fail
rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    TEMP_DIR="$2"
    MANIFEST_FILE="$2/manifest.txt"
    MANIFEST_SIG_FILE="$2/manifest.txt.asc"
    gpg() {
        printf "[GNUPG:] EXPKEYSIG 1234567890ABCDEF Expired\n"
        printf "[GNUPG:] VALIDSIG %s 2026-01-01 1 0 4 0 1 8 00 %s\n" "$EXPECTED_FINGERPRINT" "$EXPECTED_FINGERPRINT"
        return 0
    }
    verify_manifest_signature
' _ "$TARGET_SCRIPT" "$pgp_mock_dir" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "verify_manifest_signature rejects EXPKEYSIG status"

# REVKEYSIG MUST fail
rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    TEMP_DIR="$2"
    MANIFEST_FILE="$2/manifest.txt"
    MANIFEST_SIG_FILE="$2/manifest.txt.asc"
    gpg() {
        printf "[GNUPG:] REVKEYSIG 1234567890ABCDEF Revoked\n"
        printf "[GNUPG:] VALIDSIG %s 2026-01-01 1 0 4 0 1 8 00 %s\n" "$EXPECTED_FINGERPRINT" "$EXPECTED_FINGERPRINT"
        return 0
    }
    verify_manifest_signature
' _ "$TARGET_SCRIPT" "$pgp_mock_dir" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "verify_manifest_signature rejects REVKEYSIG status"

# Wrong primary fingerprint MUST fail
rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    TEMP_DIR="$2"
    MANIFEST_FILE="$2/manifest.txt"
    MANIFEST_SIG_FILE="$2/manifest.txt.asc"
    gpg() {
        printf "[GNUPG:] GOODSIG 1234567890ABCDEF Other\n"
        printf "[GNUPG:] VALIDSIG FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF 2026-01-01 1 0 4 0 1 8 00 FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF\n"
        return 0
    }
    verify_manifest_signature
' _ "$TARGET_SCRIPT" "$pgp_mock_dir" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "verify_manifest_signature rejects unexpected primary key fingerprint"

# Multiple VALIDSIG lines MUST fail
rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    TEMP_DIR="$2"
    MANIFEST_FILE="$2/manifest.txt"
    MANIFEST_SIG_FILE="$2/manifest.txt.asc"
    gpg() {
        printf "[GNUPG:] GOODSIG 1234567890ABCDEF Key1\n"
        printf "[GNUPG:] VALIDSIG %s 2026-01-01 1 0 4 0 1 8 00 %s\n" "$EXPECTED_FINGERPRINT" "$EXPECTED_FINGERPRINT"
        printf "[GNUPG:] VALIDSIG %s 2026-01-01 1 0 4 0 1 8 00 %s\n" "$EXPECTED_FINGERPRINT" "$EXPECTED_FINGERPRINT"
        return 0
    }
    verify_manifest_signature
' _ "$TARGET_SCRIPT" "$pgp_mock_dir" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "verify_manifest_signature rejects multiple VALIDSIG entries"

# 6b. Real offline GPG end-to-end test (ephemeral keypair, no network)
if command -v gpg >/dev/null 2>&1; then
    gpg_signer_home=$(mktemp -d "/tmp/sparrow-test-gpg.XXXXXX")
    chmod 700 "$gpg_signer_home"
    gpg_fixture_dir="$TEST_WORK_DIR/pgp-real"
    mkdir -p "$gpg_fixture_dir"

    if GNUPGHOME="$gpg_signer_home" gpg --batch --no-tty --passphrase '' \
        --quick-generate-key "Offline Test Signer <test@example.invalid>" ed25519 sign never >/dev/null 2>&1; then

        test_fpr=$(GNUPGHOME="$gpg_signer_home" gpg --batch --no-tty --with-colons --list-keys 2>/dev/null | awk -F: '
            $1 == "pub" { want = 1; next }
            want && $1 == "fpr" { print toupper($10); want = 0 }
        ')
        GNUPGHOME="$gpg_signer_home" gpg --batch --no-tty --armor --export "$test_fpr" > "$gpg_fixture_dir/pub.asc"
        printf '%s  Sparrow-2.1.3-aarch64.dmg\n' "$real_sha" > "$gpg_fixture_dir/manifest.txt"
        GNUPGHOME="$gpg_signer_home" gpg --batch --no-tty --armor --detach-sign \
            -o "$gpg_fixture_dir/manifest.txt.asc" "$gpg_fixture_dir/manifest.txt"

        # Valid key + valid signature -> PASS
        gpg_run_dir="$TEST_WORK_DIR/pgp-run-1"
        mkdir -p "$gpg_run_dir"
        rc=0
        /bin/bash -c '
            set -euo pipefail
            source "$1"
            setup_traps
            TEMP_DIR="$4"
            EXPECTED_FINGERPRINT="$3"
            KEY_FILE="$2/pub.asc"
            MANIFEST_FILE="$2/manifest.txt"
            MANIFEST_SIG_FILE="$2/manifest.txt.asc"
            import_and_validate_pgp_key
            verify_manifest_signature
        ' _ "$TARGET_SCRIPT" "$gpg_fixture_dir" "$test_fpr" "$gpg_run_dir" >/dev/null 2>&1 || rc=$?
        assert_eq "0" "$rc" "real offline gpg: pinned key import and detached signature verify pass"
        if [[ ! -d "$gpg_run_dir" ]]; then
            pass "real offline gpg: cleanup trap removed temporary working directory"
        else
            fail "real offline gpg: cleanup trap removed temporary working directory"
        fi

        # Wrong pinned fingerprint -> FAIL
        gpg_run_dir="$TEST_WORK_DIR/pgp-run-2"
        mkdir -p "$gpg_run_dir"
        rc=0
        /bin/bash -c '
            set -euo pipefail
            source "$1"
            setup_traps
            TEMP_DIR="$3"
            EXPECTED_FINGERPRINT="0000000000000000000000000000000000000000"
            KEY_FILE="$2/pub.asc"
            import_and_validate_pgp_key
        ' _ "$TARGET_SCRIPT" "$gpg_fixture_dir" "$gpg_run_dir" >/dev/null 2>&1 || rc=$?
        assert_eq "1" "$rc" "real offline gpg: mismatched pinned fingerprint fails"

        # Tampered manifest -> FAIL
        gpg_run_dir="$TEST_WORK_DIR/pgp-run-3"
        mkdir -p "$gpg_run_dir"
        cp "$gpg_fixture_dir/manifest.txt" "$gpg_fixture_dir/manifest-tampered.txt"
        printf 'tampered\n' >> "$gpg_fixture_dir/manifest-tampered.txt"
        rc=0
        /bin/bash -c '
            set -euo pipefail
            source "$1"
            setup_traps
            TEMP_DIR="$4"
            EXPECTED_FINGERPRINT="$3"
            KEY_FILE="$2/pub.asc"
            MANIFEST_FILE="$2/manifest-tampered.txt"
            MANIFEST_SIG_FILE="$2/manifest.txt.asc"
            import_and_validate_pgp_key
            verify_manifest_signature
        ' _ "$TARGET_SCRIPT" "$gpg_fixture_dir" "$test_fpr" "$gpg_run_dir" >/dev/null 2>&1 || rc=$?
        assert_eq "1" "$rc" "real offline gpg: tampered manifest fails signature verification"
    else
        skip "ephemeral gpg key generation unavailable in this environment"
    fi

    if command -v gpgconf >/dev/null 2>&1; then
        gpgconf --homedir "$gpg_signer_home" --kill all >/dev/null 2>&1 || true
    fi
    rm -rf "$gpg_signer_home"
else
    skip "gpg not installed; skipping real offline GPG verification test"
fi

# ---------------------------------------------------------------------------
# 7. DMG plist parsing (spaces, APFS, missing mount-point) & detach retries
# ---------------------------------------------------------------------------
section "DMG plist parsing & detach retry logic"

if [[ -x /usr/libexec/PlistBuddy ]]; then
    mp=$(/bin/bash -c 'set -euo pipefail; source "$1"; parse_mount_point_with_plistbuddy "$2"' _ "$TARGET_SCRIPT" "$FIXTURES_DIR/apfs-attach.plist")
    assert_eq "/private/tmp/sparrow-install.XXXXXX/mnt/dmg.AbCdEf" "$mp" "PlistBuddy parses APFS mount-point"

    mp=$(/bin/bash -c 'set -euo pipefail; source "$1"; parse_mount_point_with_plistbuddy "$2"' _ "$TARGET_SCRIPT" "$FIXTURES_DIR/spaces-attach.plist")
    assert_eq "/Volumes/Sparrow Wallet 1" "$mp" "PlistBuddy preserves spaces in mount-point"

    dev=$(/bin/bash -c 'set -euo pipefail; source "$1"; parse_plist_field_with_plistbuddy "$2" "dev-entry"' _ "$TARGET_SCRIPT" "$FIXTURES_DIR/apfs-attach.plist")
    assert_eq "/dev/disk10" "$dev" "PlistBuddy parses primary dev-entry"

    rc=0
    /bin/bash -c 'set -euo pipefail; source "$1"; parse_mount_point_with_plistbuddy "$2"' _ "$TARGET_SCRIPT" "$FIXTURES_DIR/no-mount-attach.plist" >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "PlistBuddy returns non-zero when plist has no mount-point"
else
    skip "/usr/libexec/PlistBuddy not available"
fi

if command -v python3 >/dev/null 2>&1; then
    mp=$(/bin/bash -c 'set -euo pipefail; source "$1"; parse_mount_point_with_python "$2"' _ "$TARGET_SCRIPT" "$FIXTURES_DIR/apfs-attach.plist")
    assert_eq "/private/tmp/sparrow-install.XXXXXX/mnt/dmg.AbCdEf" "$mp" "python3 parses APFS mount-point"

    mp=$(/bin/bash -c 'set -euo pipefail; source "$1"; parse_mount_point_with_python "$2"' _ "$TARGET_SCRIPT" "$FIXTURES_DIR/spaces-attach.plist")
    assert_eq "/Volumes/Sparrow Wallet 1" "$mp" "python3 preserves spaces in mount-point"

    dev=$(/bin/bash -c 'set -euo pipefail; source "$1"; parse_plist_field_with_python "$2" "dev-entry"' _ "$TARGET_SCRIPT" "$FIXTURES_DIR/spaces-attach.plist")
    assert_eq "/dev/disk7" "$dev" "python3 parses primary dev-entry"

    rc=0
    /bin/bash -c 'set -euo pipefail; source "$1"; parse_mount_point_with_python "$2"' _ "$TARGET_SCRIPT" "$FIXTURES_DIR/no-mount-attach.plist" >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "python3 returns non-zero when plist has no mount-point"
else
    skip "python3 not available"
fi

# detach_dmg retry behavior when volume is transiently busy (fails twice, succeeds on 3rd attempt)
detach_counter="$TEST_WORK_DIR/detach_attempts"
printf '0\n' > "$detach_counter"
rc=0
/bin/bash -c '
    set -euo pipefail
    export SPARROW_DETACH_RETRY_DELAY=0
    source "$1"
    MOUNT_DIR="/Volumes/Sparrow Wallet 1"
    MOUNT_DEV="/dev/disk7"
    COUNTER_FILE="$2"
    hdiutil() {
        local count
        count=$(cat "$COUNTER_FILE")
        count=$((count + 1))
        printf "%s\n" "$count" > "$COUNTER_FILE"
        if [[ "$2" != "/Volumes/Sparrow Wallet 1" ]]; then
            echo "unexpected target: $2" >&2
            return 99
        fi
        if [[ $count -lt 3 ]]; then
            echo "hdiutil: couldn'\''t unmount - Resource busy" >&2
            return 16
        fi
        echo "\"disk7\" ejected."
        return 0
    }
    detach_dmg
    [[ -z "$MOUNT_DIR" && -z "$MOUNT_DEV" ]]
' _ "$TARGET_SCRIPT" "$detach_counter" >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "detach_dmg retries busy volume with spaces and clears mount state"
assert_eq "3" "$(cat "$detach_counter")" "detach_dmg performed exact retry count before succeeding"

# ---------------------------------------------------------------------------
# 8. Atomic staging, swap, symlink preservation, commit & rollback
# ---------------------------------------------------------------------------
section "Atomic install staging, swap, commit, and rollback"

fake_apps="$TEST_WORK_DIR/Applications"
fake_mount="$TEST_WORK_DIR/Mounted DMG"
mkdir -p "$fake_apps" "$fake_mount/Sparrow.app/Contents/MacOS"
printf 'v2-binary\n' > "$fake_mount/Sparrow.app/Contents/MacOS/Sparrow"
ln -s "MacOS/Sparrow" "$fake_mount/Sparrow.app/Contents/symlink-test"

# 8a. Fresh install + symlink preservation
rc=0
/bin/bash -c '
    set -euo pipefail
    export SPARROW_INSTALL_DIR="$2"
    source "$1"
    MOUNT_DIR="$3"
    create_application_stage
    swap_staged_app_into_place
    finish_successful_swap
' _ "$TARGET_SCRIPT" "$fake_apps" "$fake_mount" >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "fresh atomic install succeeds in temporary install dir"
assert_eq "v2-binary" "$(cat "$fake_apps/Sparrow.app/Contents/MacOS/Sparrow")" "fresh install copied app bundle payload"
if [[ -L "$fake_apps/Sparrow.app/Contents/symlink-test" ]]; then
    pass "fresh install preserves internal symlinks (cp -RpP)"
else
    fail "fresh install preserves internal symlinks (cp -RpP)"
fi
leftovers=$(find "$fake_apps" -maxdepth 1 -name '.Sparrow.*')
assert_eq "" "$leftovers" "fresh install leaves no staging or backup leftovers"

# 8b. Upgrade install replaces v1 with v2 and removes backup
rm -rf "$fake_apps/Sparrow.app"
mkdir -p "$fake_apps/Sparrow.app/Contents/MacOS"
printf 'v1-binary\n' > "$fake_apps/Sparrow.app/Contents/MacOS/Sparrow"

rc=0
/bin/bash -c '
    set -euo pipefail
    export SPARROW_INSTALL_DIR="$2"
    source "$1"
    MOUNT_DIR="$3"
    create_application_stage
    swap_staged_app_into_place
    finish_successful_swap
' _ "$TARGET_SCRIPT" "$fake_apps" "$fake_mount" >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "upgrade atomic install succeeds"
assert_eq "v2-binary" "$(cat "$fake_apps/Sparrow.app/Contents/MacOS/Sparrow")" "upgrade replaced v1 with v2"
leftovers=$(find "$fake_apps" -maxdepth 1 -name '.Sparrow.*')
assert_eq "" "$leftovers" "upgrade leaves no staging or backup leftovers"

# 8c. Rollback restores v1 intact when post-swap verification fails
rm -rf "$fake_apps/Sparrow.app"
mkdir -p "$fake_apps/Sparrow.app/Contents/MacOS"
printf 'v1-original\n' > "$fake_apps/Sparrow.app/Contents/MacOS/Sparrow"

rc=0
/bin/bash -c '
    set -euo pipefail
    export SPARROW_INSTALL_DIR="$2"
    source "$1"
    setup_traps
    MOUNT_DIR="$3"
    create_application_stage
    swap_staged_app_into_place
    # Simulate post-swap codesign failure
    error_exit "Simulated post-swap verification failure"
' _ "$TARGET_SCRIPT" "$fake_apps" "$fake_mount" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "failed post-swap verification exits non-zero"
assert_eq "v1-original" "$(cat "$fake_apps/Sparrow.app/Contents/MacOS/Sparrow")" "rollback restored previous v1 Sparrow.app intact"
leftovers=$(find "$fake_apps" -maxdepth 1 -name '.Sparrow.*')
assert_eq "" "$leftovers" "rollback cleans up staging and backup directories"

# 8d. Rollback on fresh install removes partial app
rm -rf "$fake_apps/Sparrow.app"
rc=0
/bin/bash -c '
    set -euo pipefail
    export SPARROW_INSTALL_DIR="$2"
    source "$1"
    setup_traps
    MOUNT_DIR="$3"
    create_application_stage
    swap_staged_app_into_place
    error_exit "Simulated fresh install verification failure"
' _ "$TARGET_SCRIPT" "$fake_apps" "$fake_mount" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "failed fresh install exits non-zero"
if [[ ! -e "$fake_apps/Sparrow.app" ]]; then
    pass "rollback removed incomplete fresh Sparrow.app"
else
    fail "rollback removed incomplete fresh Sparrow.app"
fi

# 8e. Committed install does NOT roll back even if removing old backup fails
rm -rf "$fake_apps/Sparrow.app"
mkdir -p "$fake_apps/Sparrow.app/Contents/MacOS"
printf 'v1-old\n' > "$fake_apps/Sparrow.app/Contents/MacOS/Sparrow"

rc=0
warn_out=$(/bin/bash -c '
    set -euo pipefail
    export SPARROW_INSTALL_DIR="$2"
    source "$1"
    setup_traps
    MOUNT_DIR="$3"
    create_application_stage
    swap_staged_app_into_place
    rm() { return 1; }
    finish_successful_swap
' _ "$TARGET_SCRIPT" "$fake_apps" "$fake_mount" 2>&1) || rc=$?
assert_eq "0" "$rc" "committed install still exits 0 if old backup removal warns"
assert_eq "v2-binary" "$(cat "$fake_apps/Sparrow.app/Contents/MacOS/Sparrow")" "committed install retains v2 even when backup removal fails"
assert_contains "$warn_out" "removing old backup failed" "backup removal failure emits clear warning"
find "$fake_apps" -maxdepth 1 -name '.Sparrow.*' -exec rm -rf {} +

# ---------------------------------------------------------------------------
# 9. Code signature, Gatekeeper & helper edge cases
# ---------------------------------------------------------------------------
section "Code signature, Gatekeeper & helper edge cases"

rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    codesign() { return 0; }
    verify_codesign_hard "$2/Sparrow.app" "mounted Sparrow.app"
' _ "$TARGET_SCRIPT" "$fake_mount" >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "verify_codesign_hard succeeds when codesign exits 0"

rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    codesign() { echo "invalid signature" >&2; return 1; }
    verify_codesign_hard "$2/Sparrow.app" "mounted Sparrow.app"
' _ "$TARGET_SCRIPT" "$fake_mount" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "verify_codesign_hard hard-fails when codesign fails"

rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    verify_codesign_hard "$2/NonExistent.app" "missing app"
' _ "$TARGET_SCRIPT" "$fake_mount" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "verify_codesign_hard fails when app directory is missing"

rc=0
warn_out=$(/bin/bash -c '
    set -euo pipefail
    source "$1"
    spctl() { echo "rejected" >&2; return 3; }
    assess_gatekeeper_warn "$2/Sparrow.app" "mounted Sparrow.app"
' _ "$TARGET_SCRIPT" "$fake_mount" 2>&1) || rc=$?
assert_eq "0" "$rc" "assess_gatekeeper_warn is warn-only on spctl failure"
assert_contains "$warn_out" "WARNING:" "assess_gatekeeper_warn logs warning on failure"

rc=0
/bin/bash -c '
    set -euo pipefail
    source "$1"
    pgrep() { return 1; }
    wait_for_sparrow_to_exit
' _ "$TARGET_SCRIPT" >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "wait_for_sparrow_to_exit succeeds when Sparrow is not running"

rc=0
err_out=$(/bin/bash -c '
    set -euo pipefail
    source "$1"
    pgrep() { return 0; }
    wait_for_sparrow_to_exit
' _ "$TARGET_SCRIPT" </dev/null 2>&1) || rc=$?
assert_eq "1" "$rc" "wait_for_sparrow_to_exit fails cleanly when Sparrow is running on non-TTY stdin"
assert_contains "$err_out" "stdin is not a TTY" "non-TTY Sparrow running message explains why it exited"

empty_file="$TEST_WORK_DIR/empty"
: > "$empty_file"
rc=0
/bin/bash -c 'set -euo pipefail; source "$1"; check_nonempty_file "$2" "empty file"' _ "$TARGET_SCRIPT" "$empty_file" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "check_nonempty_file rejects empty file"

rc=0
/bin/bash -c 'set -euo pipefail; source "$1"; check_nonempty_file "$2" "directory"' _ "$TARGET_SCRIPT" "$TEST_WORK_DIR" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "check_nonempty_file rejects directory"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
printf '\n========================================\n'
printf 'Results: %d passed, %d failed, %d skipped\n' "$PASS_COUNT" "$FAIL_COUNT" "$SKIP_COUNT"
printf '========================================\n'

if [[ $FAIL_COUNT -ne 0 ]]; then
    exit 1
fi
exit 0
