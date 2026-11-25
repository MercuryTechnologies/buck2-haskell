# Puhoy

A Haskell program that prints a line, with boot packages only. Built
natively, it is an ordinary executable; built with `-m wasm`, GHC's wasm
backend makes it a WASI command, `puhoy.wasm`, which Node.js runs.

```sh
# Native
buck2 run buck2-haskell//examples/puhoy:puhoy

# wasm: build the module, and run it in Node.js
buck2 build -m wasm buck2-haskell//examples/puhoy:puhoy --show-output
buck2 test -m wasm buck2-haskell//examples/puhoy:node_test
```
