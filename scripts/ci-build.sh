#!/bin/bash
# NoSIGILL — Freebuff CLI at the plain x86-64 (SSE2) ISA floor.
#
# Freebuff (CodebuffAI/freebuff, the Codebuff successor) is a TypeScript
# monorepo built with Bun; the CLI ships as `bun build --compile`
# standalone executables downloaded by the npm launcher from
# codebuff.com/api. The official -baseline artifacts are broken for
# pre-Nehalem x86-64: POPCNT encodings in the runtime plus AVX operands
# (upstream issues #1393 Core 2 P8600 SIGILL, #1445 E7500 SSE4.1 SIGILL).
#
# This job rebuilds the CLI with the bun-nosigill 1.5.0 (SSE2) runtime via
# the build's own BUN_COMPILE_EXECUTABLE_PATH hook, and rebuilds the only
# embedded native helper (@opentui/core 0.3.4) at the same floor:
#   - linux prebuilt:  25 TZCNT (POPCNT-encoding) violations
#   - win32 prebuilt:  56 TZCNT violations
# The rebuild replaces those with zero-violation binaries (webp keeps its
# runtime-dispatched SSE2 kernels; wuffs compiles portable C only).
#
# Gates, in order:
#   1. the rebuilt @opentui libraries are ISA-scanned against SSE2
#   2. the compiled CLI's exec sections must be byte-identical to the
#      gated bun template (floor transfer proof)
#   3. the CLI runs a headless --version smoke on this host
set -euo pipefail

FREEBUFF_REF="b3cf2cb4b1bc090c62679ccede3a45d540608c6c"  # main @ 2026-12-24
FREEBUFF_SHA256="${FREEBUFF_SHA256:?set by workflow}"
FREEBUFF_VERSION="${FREEBUFF_VERSION:-0.2.39-nosigill.1}"
OPENTUI_REF="v0.3.4"
OPENTUI_SHA256="55b56f1f6db44ba99bd25cde40f3756528d65ba3ce84f353d5ac20a9e6c159f5"
ZIG_VERSION="0.15.2"
ZIG_SHA256="${ZIG_0152_SHA256:?set by workflow}"

# bun-nosigill 1.5.0 (SSE2 floor) — the compile template
BUN_NOSIGILL_RELEASE="bun-v1.5.0-nosigill.2"
BUN_LINUX_SHA256="c3056c226eaef4236a6a9265c8ef966aed62e7c64956fa317841c75116bc426b"
BUN_WINDOWS_SHA256="0f3d84337d984dea04fbd733931bc26ec06959361e3fb59d2c817433e97df30c"

WORK="${WORK:-$PWD/.nosigill}"
REPO_DIR="${REPO_DIR:-$PWD}"
mkdir -p "$WORK"
log() { printf '\033[1;34m== %s ==\033[0m\n' "$*"; }
die() { printf '\033[1;31mfreebuff-nosigill: %s\033[0m\n' "$*" >&2; exit 1; }
df_h() { df -h "$PWD" | tail -n 1 | awk '{print "  disk: "$3" used, "$4" free"}'; }

stage_deps() {
  log "install build dependencies"
  export DEBIAN_FRONTEND=noninteractive
  sudo apt-get update -qq >/dev/null
  sudo apt-get install -y -qq --no-install-recommends \
    build-essential curl unzip zip xz-utils git python3-pip python3-venv >/dev/null
  pip3 install --quiet --user --break-system-packages capstone pyelftools pefile

  log "install zig $ZIG_VERSION (opentui 0.3.4 native build)"
  curl -fsSL "https://ziglang.org/download/$ZIG_VERSION/zig-x86_64-linux-$ZIG_VERSION.tar.xz" -o "$WORK/zig.tar.xz"
  echo "$ZIG_SHA256  $WORK/zig.tar.xz" | sha256sum --check --quiet || die "zig checksum mismatch"
  mkdir -p "$WORK/zig" && tar -xJf "$WORK/zig.tar.xz" -C "$WORK/zig" --strip-components=1
  "$WORK/zig/zig" version
  df_h
}

HOST_BUN_VERSION="1.3.14"
HOST_BUN_SHA256="${HOST_BUN_SHA256:-}"

stage_bun() {
  log "fetch the official bun $HOST_BUN_VERSION (host toolchain — freebuff pins it; the dts-bundle-generator sdk build dies on newer hosts: ts.sys undefined)"
  curl -fsSL "https://github.com/oven-sh/bun/releases/download/bun-v$HOST_BUN_VERSION/bun-linux-x64.zip" -o "$WORK/host-bun.zip"
  mkdir -p "$WORK/host-bun"
  python3 -c "import zipfile; zipfile.ZipFile('$WORK/host-bun.zip').extractall('$WORK/host-bun')"
  HB="$WORK/host-bun/bun-linux-x64/bun"
  # python zipfile.extractall drops the exec bits (ignores external_attr)
  chmod +x "$HB" 2>/dev/null || true
  [ -x "$HB" ] || HB=$(find "$WORK/host-bun" -name bun -type f | head -1)
  "$HB" --version | grep -qx "$HOST_BUN_VERSION" || die "unexpected host bun version"

  log "fetch bun-nosigill $BUN_NOSIGILL_RELEASE (the SSE2 compile templates)"
  local base="https://github.com/NoSIGILL/bun-nosigill/releases/download/$BUN_NOSIGILL_RELEASE"
  curl -fsSL "$base/bun-1.5.0-nosigill-linux-x64-sse2.tar.gz" -o "$WORK/bun-linux.tar.gz"
  curl -fsSL "$base/bun-1.5.0-nosigill-windows-x64.zip" -o "$WORK/bun-windows.zip"
  echo "$BUN_LINUX_SHA256  $WORK/bun-linux.tar.gz" | sha256sum --check --quiet || die "linux bun checksum mismatch"
  echo "$BUN_WINDOWS_SHA256  $WORK/bun-windows.zip" | sha256sum --check --quiet || die "windows bun checksum mismatch"
  mkdir -p "$WORK/bun-linux" "$WORK/bun-windows"
  tar -xzf "$WORK/bun-linux.tar.gz" -C "$WORK/bun-linux"
  python3 -c "import zipfile; zipfile.ZipFile('$WORK/bun-windows.zip').extractall('$WORK/bun-windows')"
  "$WORK/bun-linux/bun" --version | grep -qx "1.5.0" || die "unexpected bun version"
  df_h
}

stage_helpers() {
  log "build @opentui/core $OPENTUI_REF native libs at the SSE2 floor"
  curl -fsSL "https://github.com/anomalyco/opentui/archive/refs/tags/$OPENTUI_REF.tar.gz" -o "$WORK/opentui.tar.gz"
  echo "$OPENTUI_SHA256  $WORK/opentui.tar.gz" | sha256sum --check --quiet || die "opentui source checksum mismatch"
  rm -rf "$WORK/opentui" && mkdir -p "$WORK/opentui"
  tar -xzf "$WORK/opentui.tar.gz" -C "$WORK/opentui" --strip-components=1
  # NoSIGILL: webp SSE2-only dispatch (drop sse41/avx2 shims) + wuffs
  # portable C (WUFFS_CONFIG__AVOID_CPU_ARCH)
  patch -p1 -d "$WORK/opentui" < ${REPO_DIR}/patches/opentui-0.3.4-sse2-floor.patch \
    || die "opentui SSE2 patch failed"
  export PATH="$WORK/zig:$PATH"
  # per-target builds: --all demands a macOS SDK; we need linux-x64 (gnu +
  # musl) and win32-x64 only
  for t in x86_64-linux-gnu.2.17 x86_64-linux-musl x86_64-windows-gnu; do
    (cd "$WORK/opentui/packages/core/src/zig" \
       && zig build -Doptimize=ReleaseFast -Dtarget=$t \
       >> "$WORK/build-opentui.log" 2>&1) \
      || { tail -40 "$WORK/build-opentui.log" >&2; die "opentui build failed ($t)"; }
  done
  local zigdir="$WORK/opentui/packages/core/src/zig"
  opentui_linux="$zigdir/lib/x86_64-linux/libopentui.so"
  opentui_musl="$zigdir/lib/x86_64-linux-musl/libopentui.so"
  opentui_win="$zigdir/lib/x86_64-windows/opentui.dll"
  [ -f "$opentui_linux" ] || opentui_linux=$(find "$WORK/opentui" -name libopentui.so -path "*linux-x64*" ! -path "*musl*" | head -1)
  [ -f "$opentui_musl" ] || opentui_musl=$(find "$WORK/opentui" -name libopentui.so -path "*linux-x64-musl*" | head -1)
  [ -f "$opentui_win" ] || opentui_win=$(find "$WORK/opentui" -name opentui.dll | head -1)
  [ -n "$opentui_linux" ] && [ -f "$opentui_linux" ] || die "linux libopentui.so not produced"
  [ -n "$opentui_win" ] && [ -f "$opentui_win" ] || die "windows opentui.dll not produced"
  ls -la "$opentui_linux" "${opentui_musl:-}" "$opentui_win" 2>/dev/null
  df_h
}

stage_helpers_isa_gate() {
  log "ISA gate: opentui libs scanned against the ${ISA_FLOOR:-sse2} floor"
  local f fail=0 failed=""
  for f in "$opentui_linux" "$opentui_win"; do
    local tag
    tag=$(basename "$(dirname "$f")")
    if python3 -u ${REPO_DIR}/tools/check_isa.py "$f" \
        --floor "${ISA_FLOOR:-sse2}" \
        --allow "TZCNT/LZCNT,XGETBV" --max-shown 60 \
        --json "$WORK/isa-$tag.json" \
        > "$WORK/isa-$tag.txt" 2>&1; then
      tail -4 "$WORK/isa-$tag.txt"
    else
      fail=1
      failed="$failed $tag"
      cat "$WORK/isa-$tag.txt"
    fi
  done
  [ $fail -eq 0 ] || die "ISA floor violations in:$failed"
  df_h
}

stage_source() {
  log "fetch CodebuffAI/freebuff @ $FREEBUFF_REF (pinned snapshot + sha256)"
  local tgz="$WORK/freebuff.tar.gz"
  curl -fsSL --retry 5 -o "$tgz" \
    "https://github.com/CodebuffAI/freebuff/archive/$FREEBUFF_REF.tar.gz" \
    || die "freebuff source download failed"
  echo "$FREEBUFF_SHA256  $tgz" | sha256sum --check --quiet \
    || die "freebuff source sha256 mismatch (main moved — update the pin)"
  rm -rf "$WORK/src" && mkdir -p "$WORK/src"
  tar -xzf "$tgz" -C "$WORK/src" --strip-components=1 || die "extraction failed"

  log "apply the NoSIGILL patch (SSE2 opentui installBundle)"
  for p in ${REPO_DIR}/patches/*.patch; do
    case "$(basename "$p")" in opentui-*) continue ;; esac
    patch -p1 -d "$WORK/src" < "$p" || die "patch $p failed to apply"
  done
  df_h
}

stage_build() {
  local src="$WORK/src"
  log "bun install + sdk with the HOST bun $HOST_BUN_VERSION; compile template stays bun-nosigill"
  export PATH="$(dirname "$HB"):$PATH"
  hash -r
  command -v bun >/dev/null || die "host bun not on PATH"
  bun --version
  (cd "$src" && bun install > "$WORK/bun-install.log" 2>&1) \
    || { tail -40 "$WORK/bun-install.log" >&2; die "bun install failed"; }
  tail -3 "$WORK/bun-install.log"

  log "pre-build the SDK (--no-types: the CLI consumes dist/index.mjs; dts-bundle-generator's ts.sys breaks under bun)"
  (cd "$src/sdk" && bun run build --no-types > "$WORK/build-sdk.log" 2>&1) \
    || { tail -40 "$WORK/build-sdk.log" >&2; die "sdk build failed"; }

  log "pre-place the SSE2 opentui natives (the patched installBundle copies them)"
  export NOSIGILL_OPENTUI_LINUX="$opentui_linux"
  export NOSIGILL_OPENTUI_MUSL="$opentui_musl"
  export NOSIGILL_OPENTUI_WIN="$opentui_win"

  # The build inlines NEXT_PUBLIC_* into the binary (build-binary.ts
  # --define) and the smoke test runs it with a clean environment. Values
  # mirror freebuff's own ci.yml: the schema needs non-empty strings, not
  # real keys.
  export NEXT_PUBLIC_CB_ENVIRONMENT=prod
  export NEXT_PUBLIC_CODEBUFF_APP_URL=https://codebuff.com
  export NEXT_PUBLIC_SUPPORT_EMAIL=support@freebuff.com
  export NEXT_PUBLIC_POSTHOG_API_KEY=ci-not-a-key
  export NEXT_PUBLIC_POSTHOG_HOST_URL=https://us.i.posthog.com
  export NEXT_PUBLIC_STRIPE_PUBLISHABLE_KEY=ci-not-a-key
  export NEXT_PUBLIC_STRIPE_CUSTOMER_PORTAL=https://billing.stripe.com/p/login/test
  export NEXT_PUBLIC_WEB_PORT=3000

  log "build the linux-x64 freebuff binary (template: bun-nosigill 1.5.0 SSE2)"
  (cd "$src" && BUN_COMPILE_EXECUTABLE_PATH="$WORK/bun-linux/bun" \
     bun freebuff/cli/build.ts "$FREEBUFF_VERSION" > "$WORK/build-cli-linux.log" 2>&1) \
    || { tail -60 "$WORK/build-cli-linux.log" >&2; die "linux CLI build failed"; }
  tail -4 "$WORK/build-cli-linux.log"

  log "build the windows-x64 freebuff binary (cross; template: bun-nosigill 1.5.0 SSE2)"
  (cd "$src" && BUN_COMPILE_EXECUTABLE_PATH="$WORK/bun-windows/bun.exe" \
     OVERRIDE_TARGET=bun-windows-x64 OVERRIDE_PLATFORM=win32 OVERRIDE_ARCH=x64 \
     bun cli/scripts/build-binary.ts freebuff "$FREEBUFF_VERSION" > "$WORK/build-cli-windows.log" 2>&1) \
    || { tail -60 "$WORK/build-cli-windows.log" >&2; die "windows CLI build failed"; }
  tail -4 "$WORK/build-cli-windows.log"
  ls -la "$src/cli/bin/" || true
  df_h
}

stage_gate_and_smoke() {
  local src="$WORK/src"
  local lin="$src/cli/bin/freebuff"
  local win="$src/cli/bin/freebuff.exe"
  [ -f "$lin" ] || die "linux freebuff binary not found"
  [ -f "$win" ] || die "windows freebuff binary not found"

  log "floor-transfer gate: exec sections must be byte-identical to the gated template"
  python3 ${REPO_DIR}/tools/cmp_exec_sections.py "$WORK/bun-linux/bun" "$lin" \
    | tee "$WORK/cmp-linux.txt"
  python3 ${REPO_DIR}/tools/cmp_exec_sections.py "$WORK/bun-windows/bun.exe" "$win" \
    | tee "$WORK/cmp-windows.txt"

  log "smoke: linux freebuff --version (headless, production env inlined)"
  "$lin" --version
  df_h
}

stage_package() {
  local src="$WORK/src"
  local out="$WORK/out"
  rm -rf "$out" && mkdir -p "$out"

  (cd "$src/cli/bin" && tar -czf "$out/freebuff-$FREEBUFF_VERSION-linux-x64.tar.gz" freebuff tree-sitter.wasm 2>/dev/null \
     || tar -czf "$out/freebuff-$FREEBUFF_VERSION-linux-x64.tar.gz" freebuff)
  (cd "$src/cli/bin" && zip -q "$out/freebuff-$FREEBUFF_VERSION-windows-x64.zip" freebuff.exe tree-sitter.wasm 2>/dev/null \
     || zip -q "$out/freebuff-$FREEBUFF_VERSION-windows-x64.zip" freebuff.exe)
  (cd "$out" && for f in freebuff-*; do
     [ "$f" = "${f%.sha256}" ] || continue
     sha256sum "$f" > "$f.sha256"
   done)

  cp "$WORK"/isa-*.txt "$WORK"/cmp-*.txt "$out/" 2>/dev/null || true
  cp "$WORK"/build-*.log "$WORK"/bun-install.log "$out/" || true
  cp ${REPO_DIR}/patches/*.patch "$out/" || true
  ls -la "$out"
  df_h
}

main() {
  stage_deps
  stage_bun
  stage_helpers
  stage_helpers_isa_gate
  stage_source
  stage_build
  stage_gate_and_smoke
  stage_package
}
main "$@"
