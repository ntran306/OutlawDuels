#!/usr/bin/env bash
# Installs Swift 6.3.3 (the Swift inside Xcode 26.6 on the build runner, PLAN.md §2) in a
# Claude Code cloud session, which runs on Linux, so `swift test --package-path Core` works
# there. Run by the SessionStart hook in .claude/settings.json; does nothing elsewhere.
#
# Never fails the session: on any problem it prints why and exits 0, and the session falls
# back to the `core-tests` CI job (CLAUDE.md "Working in a cloud session").
#
# (U) untested in a cloud session so far: the swiftly flags, the system packages it needs,
# and whether the environment's network setting allows download.swift.org.

set -u
[ "${CLAUDE_CODE_REMOTE:-}" = "true" ] || exit 0

SWIFT_VERSION="6.3.3"
SWIFTLY_HOME="${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}"

log() { echo "[cloud_setup] $*" >&2; }
done_msg() { echo "$*"; exit 0; }   # stdout: one line the session sees

use_dir() {
    export PATH="$1:$PATH"
    # Keep it on the PATH for every later command of the session.
    if [ -n "${CLAUDE_ENV_FILE:-}" ]; then
        echo "export PATH=\"$1:\$PATH\"" >> "$CLAUDE_ENV_FILE"
    fi
}

if command -v swift >/dev/null 2>&1 && swift --version 2>/dev/null | grep -q "Swift version $SWIFT_VERSION"; then
    done_msg "Swift $SWIFT_VERSION is ready (already installed)."
fi
if [ -x "$SWIFTLY_HOME/bin/swift" ]; then
    use_dir "$SWIFTLY_HOME/bin"
    if swift --version 2>/dev/null | grep -q "Swift version $SWIFT_VERSION"; then
        done_msg "Swift $SWIFT_VERSION is ready (from swiftly)."
    fi
fi

# System packages the Swift toolchain needs on Ubuntu (swift.org install guide).
if command -v apt-get >/dev/null 2>&1 && [ "$(id -u)" = "0" ]; then
    log "installing system packages"
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >&2 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
        binutils git gnupg2 libc6-dev libcurl4-openssl-dev libedit2 libpython3-dev \
        libsqlite3-0 libxml2-dev libncurses-dev libz3-dev pkg-config tzdata unzip zlib1g-dev >&2 || true
fi

if [ ! -x "$SWIFTLY_HOME/bin/swiftly" ]; then
    arch="$(uname -m)"
    tmp="$(mktemp -d)"
    log "downloading swiftly for $arch"
    curl -fsSL "https://download.swift.org/swiftly/linux/swiftly-${arch}.tar.gz" -o "$tmp/swiftly.tar.gz" \
        || done_msg "Swift setup skipped: could not download swiftly (network?). Use the core-tests CI job."
    tar -xzf "$tmp/swiftly.tar.gz" -C "$tmp" \
        || done_msg "Swift setup skipped: swiftly archive unreadable. Use the core-tests CI job."
    "$tmp/swiftly" init --quiet-shell-followup --assume-yes --skip-install >&2 \
        || done_msg "Swift setup skipped: swiftly init failed. Use the core-tests CI job."
fi

# shellcheck disable=SC1091
. "$SWIFTLY_HOME/env.sh"
log "installing Swift $SWIFT_VERSION (a few minutes)"
swiftly install "$SWIFT_VERSION" --use --assume-yes >&2 \
    || done_msg "Swift setup skipped: swiftly install $SWIFT_VERSION failed. Use the core-tests CI job."
use_dir "$SWIFTLY_HOME/bin"

if swift --version 2>/dev/null | grep -q "Swift version $SWIFT_VERSION"; then
    done_msg "Swift $SWIFT_VERSION is ready. Run: swift test --package-path Core"
fi
done_msg "Swift setup finished but 'swift --version' is not $SWIFT_VERSION. Use the core-tests CI job."
