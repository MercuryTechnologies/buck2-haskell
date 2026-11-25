# Puhoy

A boot-package-only Haskell executable built for native hosts or `wasm32-wasi`
with the same `haskell_binary` target.

```sh
# Build the real Haskell target under the wasm transition and export puhoy.wasm.
buck2 build buck2-haskell//examples/puhoy:wasm --show-output
file "$(buck2 build buck2-haskell//examples/puhoy:wasm --show-full-simple-output)"

# Run using ghc-wasm-meta's Wasmtime; stdout is Puhoy there!
buck2 run buck2-haskell//examples/puhoy:wasm

# Native control: no wasm configuration is applied.
buck2 run buck2-haskell//examples/puhoy:puhoy
```

The `:wasm` rule transitions `:puhoy` to wasm32, exports the linked binary as
`puhoy.wasm`, and supplies Wasmtime as its runner. It does not compile Haskell
itself. See [the compatibility shim](../../haskell_wasm/README.md).
