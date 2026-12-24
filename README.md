# freebuff-nosigill

Unofficial **[Freebuff](https://github.com/CodebuffAI/freebuff)** CLI builds for
old x86-64 CPUs — plain **x86-64 (SSE2)** instruction floor, no AVX/AVX2/SSE4.2,
no POPCNT/TZCNT/LZCNT encodings in the embedded native helper. Part of the
[NoSIGILL](https://github.com/NoSIGILL) project.

## Why

Freebuff (the Codebuff successor) is a TypeScript monorepo built with Bun; the
CLI ships as `bun build --compile` standalone executables that the npm
launcher downloads from codebuff.com. The official **`-baseline` artifacts are
broken for pre-Nehalem x86-64**: POPCNT encodings in the runtime plus AVX
operands (upstream issues #1393 — Core 2 P8600 SIGILL — and #1445 — E7500
SSE4.1 SIGILL).

This repo rebuilds the CLI with the SSE2-floor
[bun-nosigill](https://github.com/NoSIGILL/bun-nosigill) 1.5.0 runtime via the
build's own `BUN_COMPILE_EXECUTABLE_PATH` hook, and rebuilds the only embedded
native helper at the same floor:

| helper | official prebuilt | this build |
|---|---|---|
| bun runtime (compile template) | POPCNT + AVX operands even in `-baseline` | **x86-64 (SSE2)** |
| `@opentui/core` 0.3.4 (libopentui.so / opentui.dll) | 25 linux / 56 win32 violations — 23 of them `lzcnt`, which on CPUs without ABM silently executes as `bsr` with **different zero-input semantics** (data corruption, not SIGILL) | rebuilt from source with `cpu_model = .baseline`, zero violations |

## Download

See [releases](https://github.com/NoSIGILL/freebuff-nosigill/releases).
Artifacts: `freebuff-<version>-linux-x64.tar.gz`,
`freebuff-<version>-windows-x64.zip` (+ tree-sitter.wasm sibling), `.sha256`
checksums, ISA scan reports and build logs.

The npm launcher is not needed — these are standalone binaries.

## Verification

Every release carries per-helper ISA scan reports (`isa-*.txt`, capstone-level
disassembly with symbol attribution against the SSE2 floor), floor-transfer
proofs (`cmp-*.txt` — the compiled CLI's executable sections are byte-identical
to the gated bun template) and a headless `--version` smoke run.

## License

The build scripts in this repo are MIT. The produced binaries are covered by
Freebuff's Apache-2.0 license.
