#!/usr/bin/env bash
# Offline entry-point tests. Never installs binaries or starts services.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/work" "$TMP/home/.local/share/phron"
# Isolate every writable location and ignore ambient installer overrides.
unset PHRON_VERSION PHRON_BIN_DIR PHRON_DATA_DIR PHRON_INDEX_URL
export FIXTURE="$TMP" PATH="$TMP/bin:$PATH" HOME="$TMP/home" TMPDIR="$TMP/work"
printf 'existing private configuration\n' > "$HOME/.local/share/phron/config.toml"
cp "$HOME/.local/share/phron/config.toml" "$TMP/config-before"
cat > "$TMP/node.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
choose_install_mode() { :; }
printf '%s\n' "$@" > "$FIXTURE/forwarded"
printf '%s' "${PHRON_CA_FILE:-}" > "$FIXTURE/ca-path"
[[ -z ${PHRON_CA_FILE:-} || -r $PHRON_CA_FILE ]]
exit "${CHILD_STATUS:-0}"
SH
printf 'fixture ca' > "$TMP/ca.pem"
cat > "$TMP/bin/curl" <<'SH'
#!/usr/bin/env bash
set -eu
options=" $* "
printf '%s\n' "$*" >> "$FIXTURE/requests"
[[ ${FETCH_FAILURE:-0} == 0 ]] || exit 93
out='' url=''
while (( $# )); do
  case "$1" in
    -o) out=$2; shift 2 ;;
    https://*) url=$1; shift ;;
    *) shift ;;
  esac
done
if [[ $url == */install/* ]]; then
  [[ $options == *" --proto =https "* && $options == *" --proto-redir =https "* && $options == *" --globoff "* ]] || exit 91
fi
case "$url" in
  https://registry.example/versions.json) printf '{"packages":[]}' > "$out" ;;
  */install/node.sh) cp "$FIXTURE/node.sh" "$out" ;;
  */install/ca.pem) cp "$FIXTURE/ca.pem" "$out" ;;
  *) exit 92 ;;
esac
SH
chmod +x "$TMP/bin/curl"
run() { bash "$ROOT/scripts/install.sh" --url https://nexus.example --code ABCD-EFGH "$@" </dev/null; }
reset_case() { rm -f "$TMP/requests" "$TMP/forwarded" "$TMP/ca-path"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
assert_clean() {
  [[ -z $(find "$TMP/work" -mindepth 1 -print -quit) ]] || fail 'temporary files leaked'
  cmp "$TMP/config-before" "$HOME/.local/share/phron/config.toml" || fail 'existing config changed'
}

# Normal launch delegates instead of silently downloading a second installation.
run --mode user --models-dir '/srv/shared models'
printf '%s\n' --url https://nexus.example --code ABCD-EFGH --mode user --models-dir '/srv/shared models' > "$TMP/expected"
cmp "$TMP/expected" "$TMP/forwarded" || fail 'forwarded arguments'
[[ $(wc -l < "$TMP/requests") -eq 1 ]] || fail 'unexpected package download'

# The child, not this entry point, selects and configures the service mode.
reset_case
run --mode system
grep -qx system "$TMP/forwarded" || fail 'system mode missing'
reset_case
run
! grep -qx -- --mode "$TMP/forwarded" || fail 'interactive choice was suppressed'

# Fingerprint verification precedes script execution and CA survives through delegation.
reset_case
SHA="$(sha256sum "$TMP/ca.pem" | cut -d' ' -f1)"
run --mode user --ca-sha256 "$SHA"
grep -q -- --cacert "$TMP/requests" || fail 'trusted CA not used'
[[ -s $TMP/ca-path ]] || fail 'CA not forwarded'
[[ ! -e $(< "$TMP/ca-path") ]] || fail 'temporary directory was not cleaned'
reset_case
if run --mode user --ca-sha256 "$(printf '%064d' 0)" > "$TMP/output" 2>&1; then fail 'wrong fingerprint accepted'; fi
[[ ! -e $TMP/forwarded ]] || fail 'child ran before verification'
[[ $(wc -l < "$TMP/requests") -eq 1 ]] || fail 'installer fetched before CA verification'

# Old Nexus versions must not silently fall back to a root-only installation.
reset_case
cp "$TMP/node.sh" "$TMP/saved-node.sh"
printf '#!/bin/sh\necho old installer\n' > "$TMP/node.sh"
if run --mode user > "$TMP/output" 2>&1; then fail 'legacy installer accepted'; fi
grep -q 'update Nexus' "$TMP/output" || fail 'missing upgrade guidance'
[[ ! -e $TMP/forwarded ]] || fail 'legacy installer executed'
printf 'choose_install_mode() { :; }\nprintf "must not execute" > "$FIXTURE/forwarded"\nif\n' > "$TMP/node.sh"
if run --mode user > "$TMP/output" 2>&1; then fail 'invalid Bash installer accepted'; fi
[[ ! -e $TMP/forwarded ]] || fail 'invalid Bash installer partially executed'
mv "$TMP/saved-node.sh" "$TMP/node.sh"

reset_case
if bash "$ROOT/scripts/install.sh" --url http://nexus.example --code ABCD-EFGH --mode user > "$TMP/output" 2>&1; then fail 'HTTP accepted'; fi
[[ ! -e $TMP/requests ]] || fail 'HTTP request attempted'
if run --download-only > "$TMP/output" 2>&1; then fail 'conflicting download-only options accepted'; fi
[[ ! -e $TMP/requests ]] || fail 'conflicting options fetched data'
bash "$ROOT/scripts/install.sh" --help | grep -q -- --download-only || fail 'help missing download-only'
assert_clean

# Invalid flags and ambiguous addresses fail before fetching anything.
for option in --url --code --mode --models-dir --ca-sha256 --version --bin-dir; do
  reset_case
  if run "$option" > "$TMP/output" 2>&1; then fail "missing value accepted: $option"; fi
  if run "$option" '' > "$TMP/output" 2>&1; then fail "empty value accepted: $option"; fi
  if run "$option" --download-only > "$TMP/output" 2>&1; then fail "option consumed as value: $option"; fi
  [[ ! -e $TMP/requests ]] || fail 'invalid flags fetched data'
done
for url in 'https://' 'https://user:password@nexus.example' 'https://nexus.example?query' 'https://nexus.example/#fragment' 'https://nexus.example/with space'; do
  reset_case
  if run --url "$url" > "$TMP/output" 2>&1; then fail 'invalid URL accepted'; fi
  [[ ! -e $TMP/requests ]] || fail 'invalid URL fetched data'
done
reset_case
for option in '--mode invalid' '--ca-sha256 invalid' '--version 0.1.0' '--bin-dir /tmp/example'; do
  # These fixed test cases intentionally expand to two words.
  if run $option > "$TMP/output" 2>&1; then fail "invalid option accepted: $option"; fi
  [[ ! -e $TMP/requests ]] || fail 'invalid option fetched data'
done
if PHRON_DATA_DIR="$HOME/.local/share/phron" run > "$TMP/output" 2>&1; then fail 'data override ignored'; fi
[[ ! -e $TMP/requests ]] || fail 'override fetched data'

# Failed fetches and failed delegated installers clean up and propagate failure.
reset_case
if FETCH_FAILURE=1 run > "$TMP/output" 2>&1; then fail 'fetch failure ignored'; fi
[[ ! -e $TMP/forwarded ]] || fail 'child executed after failed fetch'
assert_clean
reset_case
status=0
CHILD_STATUS=42 run > "$TMP/output" 2>&1 || status=$?
[[ $status == 42 ]] || fail 'child exit status lost'
assert_clean

# Binary-only mode retains index/platform handling without delegating, installing
# a binary, or touching existing data (the fixture publishes no packages).
reset_case
if PHRON_OS=fixture PHRON_ARCH=fixture PHRON_INDEX_URL=https://registry.example/versions.json \
    bash "$ROOT/scripts/install.sh" --download-only --version 0.1.0 --bin-dir "$TMP/binaries" > "$TMP/output" 2>&1; then
  fail 'empty index unexpectedly succeeded'
fi
grep -q 'Phron does not yet have a build for fixture/fixture' "$TMP/output" || fail 'download-only path not preserved'
[[ $(wc -l < "$TMP/requests") -eq 1 && ! -e $TMP/forwarded && ! -e $TMP/binaries ]] || fail 'download-only delegated or installed'
assert_clean

# Missing inputs with no controlling terminal must not hang or fetch a script.
reset_case
if setsid bash "$ROOT/scripts/install.sh" </dev/null > "$TMP/output" 2>&1; then fail 'missing inputs accepted'; fi
grep -q 'provide --url and --code' "$TMP/output" || fail 'missing noninteractive guidance'
[[ ! -e $TMP/requests ]] || fail 'missing inputs fetched data'

# Exercise the real curl-pipe UX with a private pseudo-terminal; the downloaded
# child remains the inert fixture above. No real server or installer is used.
need_python() { command -v python3 >/dev/null || fail 'python3 is required for terminal regression tests'; }
need_python
reset_case
python3 - "$ROOT/scripts/install.sh" <<'PY'
import errno
import os
import pty
import select
import signal
import sys
import time

pid, fd = pty.fork()
if pid == 0:
    # stdin is the script pipe, not the terminal. Prompts must use /dev/tty.
    os.execlp('bash', 'bash', '-c', 'cat -- "$1" | "$BASH" -s', 'test', sys.argv[1])
output = b''
sent_url = sent_code = False
reaped = False
try:
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        ready, _, _ = select.select([fd], [], [], 0.1)
        if not ready:
            continue
        try:
            chunk = os.read(fd, 4096)
        except OSError as exc:
            if exc.errno == errno.EIO:
                break
            raise
        if not chunk:
            break
        output += chunk
        if not sent_url and b'Nexus address:' in output:
            os.write(fd, b'https://nexus.example\n')
            sent_url = True
        if not sent_code and b'Registration code' in output:
            os.write(fd, b'ABCD-EFGH\n')
            sent_code = True
    else:
        raise AssertionError('terminal test timed out')
    _, status = os.waitpid(pid, 0)
    reaped = True
    assert os.waitstatus_to_exitcode(status) == 0, output
    assert sent_url and sent_code, output
    assert b'ABCD-EFGH' not in output, 'registration code echoed to terminal'
finally:
    os.close(fd)
    if not reaped:
        try:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
        except ProcessLookupError:
            pass
PY
printf '%s\n' --url https://nexus.example --code ABCD-EFGH > "$TMP/expected"
cmp "$TMP/expected" "$TMP/forwarded" || fail 'prompted arguments not forwarded'
assert_clean
printf 'All entry-point tests passed.\n'
