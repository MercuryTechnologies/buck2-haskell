# GHC's WebAssembly Backend

This opt-in proof of concept lets `haskell_binary` use the GHC 9.10
`wasm32-wasi` bindist from the pinned `ghc-wasm-meta` flake. The native Mercury
compiler, flags, package set, and worker behavior remain the defaults.

## Selection

`toolchains//:haskell` selects `:haskell_wasm` only for the wasm32 CPU constraint.
`wasm_binary` uses `transition_to_wasm32` in this directory, preserving other
target constraints, to build an ordinary Haskell binary in that configuration. The
`wasm_binary_attrs` select static, incremental compilation, no worker, and the
metadata hook in this directory. The Haskell toolchain uses only its own global
package DB; native Nix/Hackage libraries are never mixed into the wasm build.

The compiler bindist invokes its own WASI SDK tools. `toolchains//:wasi_sdk`
also exposes clang, wasm-ld, and LLVM binutils. Wasmtime comes from the same
pinned flake, which the toolchains cell provides.

## A Stock GHC

The rules assumed Mercury's patched compiler. They now ask the toolchain
instead: `wasm_haskell_toolchain` says `codegen = "wasm"` and turns off three
capabilities of Mercury's GHC (see `toolchain.bzl`):

- `dep_json`: the metadata step runs `tools/generate_target_metadata_stock.py`,
  which translates stock GHC's `-M` dependencies and `ghc-pkg dump` into the
  metadata the rules read, rather than Mercury's `-dep-json`.
- `show_iface_abi_hash`: `tools/ghc_wrapper.py` reads the ABI hash from the
  `ABI hash:` line of `--show-iface`.
- `package_db_byte_code`: no `-fpackage-db-byte-code`; a wasm compile has no
  bytecode anyway (see `codegen.bzl`).

The compiler is GHC itself, without a wrapper. The persistent worker embeds the
native GHC API, and the toolchain check refuses it for `wasm`.

## Boundaries

- Haskell binaries with boot-package dependencies only. Dependencies on local
  Haskell libraries, Nix-built Hackage packages, or native C libraries are not
  supported by this proof of concept.
- Static, nonprofiling compilation only. No Template Haskell/QuasiQuotes,
  compiler plugins, or GHCi. Explicit TH/QuasiQuotes extension flags and pragmas
  are rejected on a best-effort basis; generated uses are left to compilation.
  The small pragma check can reject inactive/commented pragmas and does not
  evaluate CPP. It does not force Safe Haskell or alter warning settings.
- Metadata currently rejects quoted/whitespace-containing arguments and package
  paths, versioned/renamed package flags, and dependencies it cannot resolve to
  the global package DB. This is intentionally not a general stock-GHC backend.
- The target is a WASI command, not a browser-ready JavaScript package.
- Verified host: x86_64 Linux. Other upstream bindist hosts are not locally
  verified.

See [puhoy](../examples/puhoy/README.md) for build/run commands. Linking a
wasm module through the rules is #74's work.

## Tests

```sh
buck2 test buck2-haskell//tools:ghc_wrapper_test buck2-haskell//tools:generate_target_metadata_stock_test
```

The metadata test runs the wasm GHC's real `-M` and `ghc-pkg`.

Follow-ups: upstream capabilities, cross-compiled Hackage dependencies and
first-party libraries, TH/GHCi/worker support, and macOS/ARM host validation.
