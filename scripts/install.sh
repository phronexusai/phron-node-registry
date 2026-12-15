#!/usr/bin/env bash
# Install and connect Phron through the Nexus interactive installer.
# --download-only fetches registry binaries without enrollment or service setup.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/phronexusai/phron-node-registry/main/scripts/install.sh | bash
#   bash install.sh
#   bash install.sh --download-only --version 0.1.0
#
# Download-only env:
#   PHRON_INDEX_URL   package index (default: GitHub raw versions.json)
#   PHRON_VERSION     pin a version (same as --version)
#   PHRON_BIN_DIR     where to place the binary (default: ~/.local/bin)
#   PHRON_DATA_DIR    Phron data dir (default: ~/.local/share/phron)
#
# Needs: bash, curl or wget, tar, sha256sum (or shasum), awk. jq is used when
# present; python3 is not needed.
#
# Run without sudo. The Nexus installer requests privileges only for system mode.

set -euo pipefail

INDEX_URL="${PHRON_INDEX_URL:-https://raw.githubusercontent.com/phronexusai/phron-node-registry/main/versions.json}"
RELEASES_PAGE="https://github.com/phronexusai/phron-node-registry/releases"
ISSUES_PAGE="https://github.com/phronexusai/phron-node-registry/issues"

BIN_DIR="${PHRON_BIN_DIR:-${HOME}/.local/bin}"
# systemd workdir used by `phron enroll` / `phron install` when none is passed
WORK_DIR="${XDG_DATA_HOME:-${HOME}/.local/share}/phron"
DATA_DIR="${PHRON_DATA_DIR:-$WORK_DIR}"

PINNED_VERSION="${PHRON_VERSION:-}"
DOWNLOAD_ONLY=0
DOWNLOAD_OPTIONS=0
CONNECT_OPTIONS=0
NEXUS_URL=""
CODE=""
INSTALL_MODE=""
MODELS_DIR=""
CA_SHA256=""

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Install Phron for this machine.

Usage:
  $(basename "$0") [--url https://nexus.example --code XXXX-XXXX] [--mode user|system]
  $(basename "$0") --download-only [--version <ver>] [--bin-dir <dir>]
  curl -fsSL <install.sh url> | bash

Options:
  --url <url>      Nexus HTTPS address (prompted when omitted)
  --code <code>    Registration code from Nodes > New node
  --mode <mode>    user or system; otherwise choose interactively
  --models-dir <dir>  External model storage path
  --ca-sha256 <hex>   Verify a self-signed Nexus CA by fingerprint
  --download-only    Download binaries without enrollment or service setup
  --version <ver>   Download-only: select a version instead of the latest
  --bin-dir <dir>   Download-only: binary destination (default: ~/.local/bin)
  -h, --help        Show this help

Phron currently ships Linux x86_64 builds for glibc distributions. Other
platforms (including Alpine / musl) get a short note instead of a broken download.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --download-only)
      DOWNLOAD_ONLY=1
      shift
      ;;
    --url|--code|--mode|--models-dir|--ca-sha256)
      [[ $# -ge 2 && -n $2 && $2 != --* ]] || die "$1 needs a value"
      CONNECT_OPTIONS=1
      case "$1" in
        --url) NEXUS_URL="$2" ;;
        --code) CODE="$2" ;;
        --mode) INSTALL_MODE="$2" ;;
        --models-dir) MODELS_DIR="$2" ;;
        --ca-sha256) CA_SHA256="$2" ;;
      esac
      shift 2
      ;;
    --version)
      [[ $# -ge 2 && -n $2 && $2 != --* ]] || die '--version needs a value'
      DOWNLOAD_OPTIONS=1
      PINNED_VERSION="$2"
      shift 2
      ;;
    --bin-dir)
      [[ $# -ge 2 && -n $2 && $2 != --* ]] || die '--bin-dir needs a value'
      DOWNLOAD_OPTIONS=1
      BIN_DIR="$2"
      shift 2
      ;;
    *)
      die "unknown argument: $1 (try --help)"
      ;;
  esac
done

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "need '$1' on PATH to continue"
}

download() {
  local url="$1" dest="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --retry-delay 1 --connect-timeout 20 \
      -A "phron-install/1" -o "$dest" "$url" \
      || die "download failed: $url"
  elif command -v wget >/dev/null 2>&1; then
    wget -q --tries=3 --timeout=20 -O "$dest" "$url" \
      || die "download failed: $url"
  else
    die "need curl or wget to download Phron"
  fi
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    die "need sha256sum or shasum to verify the download"
  fi
}

launch_nexus_installer() {
  local tty_available=0 installer_dir ca_file='' actual
  local -a trust=() args=()
  [[ $EUID -ne 0 ]] || die 'run without sudo; select system service in the installer if needed'
  [[ $DOWNLOAD_OPTIONS -eq 0 && -z $PINNED_VERSION && -z ${PHRON_BIN_DIR:-} && -z ${PHRON_DATA_DIR:-} &&
     -z ${PHRON_INDEX_URL:-} && $BIN_DIR == "$HOME/.local/bin" ]] ||
    die 'version, binary, data and index overrides require --download-only'
  if (exec </dev/tty) 2>/dev/null; then
    exec 3<>/dev/tty
    tty_available=1
  fi
  if [[ -z $NEXUS_URL || -z $CODE ]]; then
    (( tty_available )) || die 'provide --url and --code, or use --download-only for binaries only'
    printf '\n  Connect Phron\n\n' >&3
    if [[ -z $NEXUS_URL ]]; then
      printf '  Nexus address: ' >&3
      read -r -u3 NEXUS_URL
    fi
    if [[ -z $CODE ]]; then
      printf '  Registration code (Nodes > New node): ' >&3
      read -rs -u3 CODE
      printf '\n' >&3
    fi
  fi
  NEXUS_URL="${NEXUS_URL%/}"
  [[ $NEXUS_URL == https://* ]] || die 'Nexus address must use HTTPS'
  # Credentials, queries and fragments do not belong in an installer base URL.
  # Disable curl URL globbing as well, so the address always means one server.
  [[ $NEXUS_URL =~ ^https://[^/?#@[:space:]\\]+(/[^?#@[:space:]\\]*)?$ ]] ||
    die 'provide a Nexus HTTPS address without credentials, query or fragment'
  [[ -n $CODE ]] || die 'a registration code is required'
  [[ -z $INSTALL_MODE || $INSTALL_MODE == user || $INSTALL_MODE == system ]] || die '--mode must be user or system'
  need_cmd curl
  installer_dir="$(mktemp -d "${TMPDIR:-/tmp}/phron-connect.XXXXXX")"
  CONNECT_TMP="$installer_dir"
  trap 'rm -rf -- "$CONNECT_TMP"' EXIT
  if [[ -n $CA_SHA256 ]]; then
    [[ $CA_SHA256 =~ ^[[:xdigit:]]{64}$ ]] || die '--ca-sha256 must be a 64-character SHA-256 fingerprint'
    ca_file="$installer_dir/ca.pem"
    curl --globoff --proto '=https' --proto-redir '=https' -fsSLk \
      "$NEXUS_URL/install/ca.pem" -o "$ca_file" || die 'could not fetch the Nexus CA'
    actual="$(sha256_file "$ca_file")"
    [[ ${actual,,} == "${CA_SHA256,,}" ]] || die 'Nexus CA fingerprint mismatch'
    trust=(--cacert "$ca_file")
    CA_SHA256="${CA_SHA256,,}"
    args+=(--ca-sha256 "$CA_SHA256")
  fi
  curl --globoff --proto '=https' --proto-redir '=https' -fsSL "${trust[@]}" \
    "$NEXUS_URL/install/node.sh" -o "$installer_dir/node.sh" || die 'could not fetch the Nexus installer'
  grep -q '^choose_install_mode()' "$installer_dir/node.sh" ||
    die 'this Nexus server has an older installer; update Nexus before continuing'
  bash -n "$installer_dir/node.sh" || die 'the Nexus installer is not a valid Bash script'
  args+=(--url "$NEXUS_URL" --code "$CODE")
  [[ -z $INSTALL_MODE ]] || args+=(--mode "$INSTALL_MODE")
  [[ -z $MODELS_DIR ]] || args+=(--models-dir "$MODELS_DIR")
  if [[ -n $ca_file ]]; then
    PHRON_CA_FILE="$ca_file" bash "$installer_dir/node.sh" "${args[@]}"
  else
    bash "$installer_dir/node.sh" "${args[@]}"
  fi
}

if (( ! DOWNLOAD_ONLY )); then
  launch_nexus_installer
  exit 0
fi
[[ $CONNECT_OPTIONS -eq 0 ]] ||
  die '--download-only cannot be combined with enrollment or service options'

detect_os() {
  local u
  u="$(uname -s | tr '[:upper:]' '[:lower:]')"
  case "$u" in
    linux*)            echo linux ;;
    darwin*)           echo darwin ;;
    mingw*|msys*|cygwin*) echo windows ;;
    *)                 echo "$u" ;;
  esac
}

detect_arch() {
  local a
  a="$(uname -m)"
  case "$a" in
    x86_64|amd64)  echo x86_64 ;;
    aarch64|arm64) echo aarch64 ;;
    *)             echo "$a" ;;
  esac
}

# Reading versions.json needs no python3: jq when present, otherwise awk (every
# Linux has one: gawk, mawk or busybox). Both pick the newest version listed for
# this os/arch by numeric comparison (0.2.99 > 0.2.9 > 0.1.0), whatever the order
# of the entries. The old grep fallback took the first URL and installed 0.1.0.

# Prints one line per phron package: os<TAB>arch<TAB>version<TAB>url<TAB>sha256<TAB>filename
index_rows() {
  local index="$1"
  if [[ -z "${PHRON_INDEX_PARSER:-}" || "${PHRON_INDEX_PARSER:-}" == jq ]] \
    && command -v jq >/dev/null 2>&1; then
    jq -r '.packages[]? | select(.name == "phron")
      | [(.os // ""), (.arch // ""), ((.version // "") | tostring),
         (.url // ""), (.sha256 // ""), (.filename // "")] | @tsv' "$index"
    return
  fi
  # Flat objects inside "packages": split the whole file on braces, then read the
  # string (or bare number) value of each key we need.
  awk '
    { doc = doc $0 " " }
    function val(obj, key,    re, s) {
      re = "\"" key "\"[ \t]*:[ \t]*\"[^\"]*\""
      if (match(obj, re)) {
        s = substr(obj, RSTART, RLENGTH)
        sub(/^"[^"]*"[ \t]*:[ \t]*"/, "", s); sub(/"$/, "", s)
        return s
      }
      re = "\"" key "\"[ \t]*:[ \t]*[0-9][0-9.]*"
      if (match(obj, re)) {
        s = substr(obj, RSTART, RLENGTH)
        sub(/^"[^"]*"[ \t]*:[ \t]*/, "", s)
        return s
      }
      return ""
    }
    END {
      p = index(doc, "\"packages\"")
      if (p == 0) exit 0
      rest = substr(doc, p)
      while ((o = index(rest, "{")) > 0) {
        rest = substr(rest, o + 1)
        c = index(rest, "}")
        if (c == 0) break
        obj = substr(rest, 1, c - 1)
        rest = substr(rest, c + 1)
        if (val(obj, "name") != "phron") continue
        printf "%s\t%s\t%s\t%s\t%s\t%s\n", val(obj, "os"), val(obj, "arch"),
          val(obj, "version"), val(obj, "url"), val(obj, "sha256"), val(obj, "filename")
      }
    }
  ' "$index"
}

index_parser_name() {
  if [[ -z "${PHRON_INDEX_PARSER:-}" || "${PHRON_INDEX_PARSER:-}" == jq ]] \
    && command -v jq >/dev/null 2>&1; then
    echo jq
  else
    echo awk
  fi
}

# Prints: url<TAB>sha256<TAB>version<TAB>filename<TAB>count  (count = builds listed
# for this platform). Exit 2 = no matching package, 3 = matching entry is malformed.
pick_package() {
  local index="$1" os="$2" arch="$3" pin="$4" rows
  rows="$(index_rows "$index")" || return 3
  printf '%s\n' "$rows" | awk -F '\t' -v os="$os" -v arch="$arch" -v pin="$pin" '
    # -1 / 0 / 1 comparing dotted versions numerically ("0.2.99" vs "0.2.9").
    function vercmp(a, b,    na, nb, x, y, i, n) {
      na = split(a, x, "."); nb = split(b, y, ".")
      n = (na > nb) ? na : nb
      for (i = 1; i <= n; i++) {
        xa = (i <= na) ? x[i] + 0 : 0
        yb = (i <= nb) ? y[i] + 0 : 0
        if (xa < yb) return -1
        if (xa > yb) return 1
      }
      return 0
    }
    $1 == os && $2 == arch {
      if (pin != "" && $3 != pin) next
      count++
      if (best == "" || vercmp($3, bestv) > 0) { best = $0; bestv = $3 }
    }
    END {
      if (best == "") exit 2
      split(best, f, "\t")
      if (f[4] !~ /^https:\/\// || f[5] !~ /^[0-9a-f]+$/ || length(f[5]) != 64 || f[6] == "") exit 3
      printf "%s\t%s\t%s\t%s\t%d\n", f[4], f[5], f[3], f[6], count
    }
  '
}

list_supported() {
  local index="$1" rows
  rows="$(index_rows "$index" 2>/dev/null || true)"
  if [[ -z "$rows" ]]; then
    printf '  (none listed in the index)\n'
    return
  fi
  # Newest version per platform, numerically compared like pick_package.
  printf '%s\n' "$rows" | awk -F '\t' '
    function vercmp(a, b,    na, nb, x, y, i, n, xa, yb) {
      na = split(a, x, "."); nb = split(b, y, ".")
      n = (na > nb) ? na : nb
      for (i = 1; i <= n; i++) {
        xa = (i <= na) ? x[i] + 0 : 0
        yb = (i <= nb) ? y[i] + 0 : 0
        if (xa != yb) return (xa < yb) ? -1 : 1
      }
      return 0
    }
    $1 != "" {
      k = $1 "/" $2
      if (!(k in best)) order[++n] = k
      if (!(k in best) || vercmp($3, best[k]) > 0) best[k] = $3
    }
    END { for (i = 1; i <= n; i++) printf "  - %s  Phron %s (newest)\n", order[i], best[order[i]] }
  '
}

platform_hint() {
  local os="$1"
  case "$os" in
    darwin)
      printf '%s\n' "macOS builds are not published yet. A Darwin script can live beside this one later."
      ;;
    windows)
      printf '%s\n' "Windows uses one installer, PhronSetup.exe. In Phronexus open Nodes > New node, choose Windows and run that PowerShell command. It installs Phron and Lemonade and enrolls this PC."
      printf '%s\n' "https://github.com/phronexusai/phron-node-registry/releases/latest/download/PhronSetup.exe"
      ;;
    linux)
      printf '%s\n' "A Linux build exists, but not for this CPU. x86_64 (amd64) is the current target."
      ;;
    *)
      printf '%s\n' "This operating system is not in the registry yet."
      ;;
  esac
}

unsupported() {
  local os="$1" arch="$2" index="$3" pin="$4"
  printf '\n'
  if [[ -n "$pin" ]] && [[ -n "$(pick_package "$index" "$os" "$arch" "" 2>/dev/null || true)" ]]; then
    # The platform is supported; only the pinned version is not published.
    printf 'Phron %s is not published for %s/%s.\n' "$pin" "$os" "$arch"
    printf 'Run without --version to get the newest build, or pick one listed at %s\n\n' "$RELEASES_PAGE"
    exit 1
  fi
  printf 'Phron does not yet have a build for %s/%s.\n' "$os" "$arch"
  printf '\n'
  platform_hint "$os"
  printf '\n'
  printf 'Builds listed in the registry right now:\n'
  list_supported "$index"
  if [[ -n "$pin" ]]; then
    printf '\n(You asked for version %s.)\n' "$pin"
  fi
  printf '\n'
  printf 'Detected this machine as %s/%s  (uname: %s / %s).\n' \
    "$os" "$arch" "$(uname -s)" "$(uname -m)"
  printf 'If that looks wrong, please tell us: %s\n' "$ISSUES_PAGE"
  printf 'Published archives: %s\n' "$RELEASES_PAGE"
  printf '\n'
  exit 1
}

need_cmd tar
need_cmd uname
command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 \
  || die "need curl or wget to download Phron"

OS="${PHRON_OS:-$(detect_os)}"
ARCH="${PHRON_ARCH:-$(detect_arch)}"
log "detected ${OS}/${ARCH}"

# Phron's Linux builds link against glibc. On musl (Alpine) they cannot start.
is_musl() {
  [[ "$OS" == linux ]] || return 1
  local ldd_out=""
  if command -v ldd >/dev/null 2>&1; then
    ldd_out="$(ldd --version 2>&1 || true)"
  fi
  if grep -qi musl <<<"$ldd_out"; then
    return 0
  fi
  ls /lib/ld-musl-* >/dev/null 2>&1
}
if [[ -z "${PHRON_SKIP_LIBC_CHECK:-}" ]] && is_musl; then
  printf '\n'
  printf 'Phron does not support musl-based Linux (Alpine) yet: its builds need glibc.\n'
  printf 'Use a glibc distribution such as Ubuntu 24.04+ or Debian 13+, or run Phron\n'
  printf 'in a glibc container (for example ubuntu:24.04).\n'
  printf 'Questions: %s\n\n' "$ISSUES_PAGE"
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/phron-install.XXXXXX")"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

INDEX="$TMP/versions.json"
log "reading package index"
download "$INDEX_URL" "$INDEX"

PICK_RC=0
PICK="$(pick_package "$INDEX" "$OS" "$ARCH" "$PINNED_VERSION")" || PICK_RC=$?
if [[ "$PICK_RC" -eq 2 || -z "${PICK:-}" ]]; then
  unsupported "$OS" "$ARCH" "$INDEX" "$PINNED_VERSION"
fi
[[ "$PICK_RC" -eq 0 ]] || die "could not read the package index (the entry for ${OS}/${ARCH} in versions.json is malformed)"

URL="$(printf '%s' "$PICK" | cut -f1)"
EXPECT_SHA="$(printf '%s' "$PICK" | cut -f2)"
VERSION="$(printf '%s' "$PICK" | cut -f3)"
FILENAME="$(printf '%s' "$PICK" | cut -f4)"
LISTED="$(printf '%s' "$PICK" | cut -f5)"

if [[ -n "$PINNED_VERSION" ]]; then
  log "selected Phron ${VERSION} (pinned)  ${FILENAME}"
else
  log "selected Phron ${VERSION}, the newest of ${LISTED} ${OS}/${ARCH} build(s) in the index  ${FILENAME}"
fi
log "index read with $(index_parser_name)"

ARCHIVE="$TMP/$FILENAME"
log "downloading"
download "$URL" "$ARCHIVE"

GOT_SHA="$(sha256_file "$ARCHIVE")"
[[ "$GOT_SHA" == "$EXPECT_SHA" ]] || die "checksum mismatch for ${FILENAME}
  expected: ${EXPECT_SHA}
  got:      ${GOT_SHA}
  the download may be corrupt — please try again"
log "sha256 verified (${GOT_SHA})"

EXTRACT="$TMP/extract"
mkdir -p "$EXTRACT"
tar -xzf "$ARCHIVE" -C "$EXTRACT"
[[ -f "$EXTRACT/phron" ]] || die "archive did not contain a phron binary"

VERSION_MARKER="${WORK_DIR}/.installed-version"
PREV_VERSION=""
if [[ -f "$VERSION_MARKER" ]]; then
  PREV_VERSION="$(head -n1 "$VERSION_MARKER" 2>/dev/null | tr -cd '0-9A-Za-z.+-' || true)"
elif [[ -x "$BIN_DIR/phron" ]]; then
  PREV_VERSION="$("$BIN_DIR/phron" --version 2>/dev/null | awk '{print $2}' | sed -E 's/^([0-9]+[.][0-9]+[.][0-9]+).*/\1/' || true)"
fi
if [[ -n "$PREV_VERSION" && "$PREV_VERSION" == "$VERSION" ]]; then
  log "reinstalling Phron ${VERSION}"
elif [[ -n "$PREV_VERSION" ]]; then
  log "replacing Phron ${PREV_VERSION} with ${VERSION}"
elif [[ -x "$BIN_DIR/phron" ]]; then
  log "replacing an earlier Phron install with ${VERSION}"
fi

mkdir -p "$BIN_DIR" "$WORK_DIR" \
  "$DATA_DIR/engines" "$DATA_DIR/models" "$DATA_DIR/downloads" "$DATA_DIR/updates"

cp -f "$EXTRACT/phron" "$BIN_DIR/phron"
chmod 755 "$BIN_DIR/phron"

# phron-updater installs later releases and restarts the node. Archives from
# Phron 0.1.3 and earlier do not carry it.
if [[ -f "$EXTRACT/phron-updater" ]]; then
  cp -f "$EXTRACT/phron-updater" "$BIN_DIR/phron-updater"
  chmod 755 "$BIN_DIR/phron-updater"
fi

# Embeddable Lemonade ships under vendor/lemonade from Phron 0.2.0 onward.
# Install it under the data dir so the node finds it without a separate fetch.
LEMONADE_SRC="$EXTRACT/vendor/lemonade"
if [[ -f "$LEMONADE_SRC/lemond" ]]; then
  LEMONADE_DEST="$DATA_DIR/lemonade/package"
  rm -rf "$LEMONADE_DEST"
  mkdir -p "$(dirname "$LEMONADE_DEST")"
  cp -a "$LEMONADE_SRC" "$LEMONADE_DEST"
  chmod 755 "$LEMONADE_DEST/lemond"
  [[ -f "$LEMONADE_DEST/lemonade" ]] && chmod 755 "$LEMONADE_DEST/lemonade"
  log "installed Lemonade runtime at ${LEMONADE_DEST}"
else
  case "$VERSION" in
    0.0.*|0.1.*)
      # Pre-Lemonade archives never bundled a runtime.
      ;;
    *)
      die "archive for Phron ${VERSION} is missing vendor/lemonade/lemond — cannot install a working node"
      ;;
  esac
fi

# The engine (lemond) is a dynamically linked binary. On minimal or CPU-only
# systems it can miss libraries (libdrm_amdgpu.so.1 on a stock Ubuntu image) or
# need a newer glibc than the distribution ships, and then it exits with 127 at
# run time. Check now and say exactly what to install.
apt_pkg_for_lib() {
  case "$1" in
    libdrm_amdgpu.so.1) echo libdrm-amdgpu1 ;;
    libdrm.so.2) echo libdrm2 ;;
    libssl.so.3|libcrypto.so.3)
      # Ubuntu 24.04+ and Debian 13 renamed the package for the 64-bit time_t move.
      if apt-cache show libssl3t64 >/dev/null 2>&1; then echo libssl3t64; else echo libssl3; fi ;;
    libz.so.1) echo zlib1g ;;
    libzstd.so.1) echo libzstd1 ;;
    libstdc++.so.6) echo libstdc++6 ;;
    libgcc_s.so.1) echo libgcc-s1 ;;
    libgomp.so.1) echo libgomp1 ;;
    *) echo "" ;;
  esac
}
dnf_pkg_for_lib() {
  case "$1" in
    libdrm_amdgpu.so.1|libdrm.so.2) echo libdrm ;;
    libssl.so.3|libcrypto.so.3) echo openssl-libs ;;
    libz.so.1) echo zlib ;;
    libzstd.so.1) echo libzstd ;;
    libstdc++.so.6) echo libstdc++ ;;
    libgcc_s.so.1) echo libgcc ;;
    libgomp.so.1) echo libgomp ;;
    *) echo "" ;;
  esac
}

ENGINE_OK=1
check_engine_deps() {
  local bin="$1" out missing glibc_need have_glibc lib pkg pkgs="" unknown=""
  [[ -x "$bin" ]] || return 0
  if ! command -v ldd >/dev/null 2>&1; then
    log "ldd not found; skipping the engine library check"
    return 0
  fi
  out="$(ldd "$bin" 2>&1 || true)"
  missing="$(printf '%s\n' "$out" | awk '/=> not found/ {print $1}' | sort -u)"
  glibc_need="$(printf '%s\n' "$out" | grep -o "GLIBC_[0-9.]*' not found" | sed "s/' not found//; s/GLIBC_//" | sort -t. -k1,1n -k2,2n | tail -1 || true)"
  if [[ -z "$missing" && -z "$glibc_need" ]]; then
    log "engine libraries: all present"
    return 0
  fi
  ENGINE_OK=0
  printf '\n'
  printf 'warning: Phron is installed, but its engine (Lemonade) cannot start on this machine yet.\n'
  printf '         Until it can, the node shows "engine unavailable" in Phronexus and cannot serve models.\n'
  if [[ -n "$glibc_need" ]]; then
    have_glibc="$(ldd --version 2>&1 | head -n1 | grep -oE '[0-9]+\.[0-9]+$' || true)"
    printf '\n  The engine needs glibc %s or newer; this system has glibc %s.\n' "$glibc_need" "${have_glibc:-unknown}"
    printf '  Use Ubuntu 24.04+, Debian 13+ or another distribution with glibc >= %s.\n' "$glibc_need"
  fi
  if [[ -n "$missing" ]]; then
    printf '\n  Missing libraries:\n'
    printf '%s\n' "$missing" | sed 's/^/    /'
    for lib in $missing; do
      if command -v apt-get >/dev/null 2>&1; then
        pkg="$(apt_pkg_for_lib "$lib")"
      elif command -v dnf >/dev/null 2>&1; then
        pkg="$(dnf_pkg_for_lib "$lib")"
      else
        pkg=""
      fi
      if [[ -n "$pkg" ]]; then
        case " $pkgs " in *" $pkg "*) ;; *) pkgs="${pkgs:+$pkgs }$pkg" ;; esac
      else
        unknown="${unknown:+$unknown }$lib"
      fi
    done
    if [[ -n "$pkgs" ]]; then
      if command -v apt-get >/dev/null 2>&1; then
        printf '\n  Install them with:\n    sudo apt-get update && sudo apt-get install -y %s\n' "$pkgs"
      else
        printf '\n  Install them with:\n    sudo dnf install -y %s\n' "$pkgs"
      fi
    fi
    if [[ -n "$unknown" ]]; then
      printf '\n  Install the packages that provide: %s\n' "$unknown"
    fi
  fi
  printf '\n  Then restart Phron (phron restart, or stop and start `phron run`).\n\n'
}
check_engine_deps "${DATA_DIR}/lemonade/package/lemond"

if ! HELP_OUT="$("$BIN_DIR/phron" --help 2>&1)"; then
  if grep -q 'GLIBC_' <<<"$HELP_OUT"; then
    die "this Phron build cannot start on this machine (GNU C library is too old)"
  fi
  die "phron did not start:
$HELP_OUT"
fi

if [[ -f "$EXTRACT/config.toml.example" ]]; then
  cp -f "$EXTRACT/config.toml.example" "$WORK_DIR/config.toml.example"
  if [[ ! -f "$WORK_DIR/config.toml" ]]; then
    cp "$EXTRACT/config.toml.example" "$WORK_DIR/config.toml"
    log "wrote ${WORK_DIR}/config.toml"
  else
    log "keeping existing ${WORK_DIR}/config.toml"
    if [[ -n "$PREV_VERSION" && "$PREV_VERSION" != "$VERSION" ]]; then
      printf '    It was written for Phron %s; this is Phron %s. Your settings are kept as they are.\n' "$PREV_VERSION" "$VERSION"
    elif [[ -z "$PREV_VERSION" ]]; then
      printf '    It comes from an earlier Phron install (version unknown). Your settings are kept as they are.\n'
    fi
    if [[ "$PREV_VERSION" != "$VERSION" ]]; then
      printf '    New options and defaults for %s are in config.toml.example next to it. To compare:\n' "$VERSION"
      printf '      diff %s %s\n' "${WORK_DIR}/config.toml" "${WORK_DIR}/config.toml.example"
      printf '    To start fresh, remove config.toml and run this installer again.\n'
    fi
  fi
fi
printf '%s\n' "$VERSION" > "$VERSION_MARKER" 2>/dev/null || true

printf '\n'
log "Phron ${VERSION} is installed"
printf '    binary:  %s\n' "${BIN_DIR}/phron"
if [[ -f "$BIN_DIR/phron-updater" ]]; then
  printf '    updater: %s\n' "${BIN_DIR}/phron-updater"
fi
if [[ -x "${DATA_DIR}/lemonade/package/lemond" ]]; then
  printf '    lemonade: %s\n' "${DATA_DIR}/lemonade/package"
fi
printf '    config:  %s\n' "${WORK_DIR}/config.toml"
printf '    data:    %s\n' "${DATA_DIR}"
printf '\n'

case ":${PATH}:" in
  *":${BIN_DIR}:"*) ;;
  *)
    printf 'warning: %s is not on PATH in this shell\n' "$BIN_DIR"
    printf '    Add it with:\n'
    printf '      echo '\''export PATH="%s:$PATH"'\'' >> ~/.profile\n' "$BIN_DIR"
    printf '      export PATH="%s:$PATH"\n' "$BIN_DIR"
    printf '\n'
    ;;
esac

cat <<EOF
Next, connect this machine to your Phronexus server. In Phronexus open
Nodes > New node, choose Linux and run the command it shows here. It looks like:

  curl --proto '=https' --proto-redir '=https' -fsSL '<phronexus-url>/install/node.sh' | bash -s -- --code 'ABCD-EFGH' --url '<phronexus-url>'

Or try Phron in the foreground first:

  phron run --config "${WORK_DIR}/config.toml"

EOF
if [[ ! -d /run/systemd/system ]]; then
  cat <<EOF
Note: systemd is not running here (a container, or WSL without systemd), so Phron
cannot run as a background service. The node.sh command registers the node; then keep
\`phron run --config "${WORK_DIR}/config.toml"\` running in the foreground
(tmux, your container's entrypoint, or another process supervisor).

EOF
fi
if [[ "$ENGINE_OK" -ne 1 ]]; then
  printf 'Reminder: fix the engine libraries listed above before loading models.\n\n'
fi
