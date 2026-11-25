# Stock-GHC/Wasm Compatibility Shim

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

## Why a Shim?

The pinned external `buck2-haskell` rules assume Mercury's patched compiler:

- `compiler.py` removes exactly `-fpackage-db-byte-code`, including in response
  files. Other unknown options are left to GHC to reject. It also normalizes
  the wasm driver's `.wasm` suffix to Buck's declared executable output path.
- `metadata.py` replaces the `_generate_target_metadata` hook. It translates
  stock GHC's real `-M` dependencies and matching package DB into the metadata
  schema the rules consume, rather than using Mercury's `-dep-json` extension.
- `--show-iface-abi-hash` is implemented using stock GHC's `--show-iface` ABI
  hash, matching Mercury GHC's output byte for byte (32 hex digits and two
  newlines). Missing or ambiguous hashes fail. Persistent workers are disabled
  because they embed the native GHC API.

No external cell is edited or repointed. A proper upstream solution would add
compiler capability flags and supported stock-GHC metadata/ABI backends to
`buck2-haskell`, allowing this compatibility shim to be removed.

The nonincremental path in the pinned rules is broken: `compile.bzl:1840`
indexes the `DynamicCompileResultInfo` provider as `module_tsets[module_name]`
instead of `module_tsets.modules[module_name]`. Fixing that line is a separate
DUX/upstream follow-up; this proof of concept uses the working incremental path.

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

See [puhoy](../examples/puhoy/README.md) for build/run commands.

## Tests

```sh
buck2 test buck2-haskell//haskell_wasm:compiler_test buck2-haskell//haskell_wasm:metadata_test
```

These include real wasm-GHC metadata, linking, and ABI tests, plus a byte-for-byte
comparison with native Mercury GHC's ABI-hash mode. Buck supplies both compilers;
no separately installed Python packages or GHC are required.

Follow-ups: upstream capabilities, cross-compiled Hackage dependencies and
first-party libraries, TH/GHCi/worker support, and macOS/ARM host validation.
