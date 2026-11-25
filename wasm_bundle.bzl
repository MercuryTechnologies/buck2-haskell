# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

# haskell_wasm_bundle: a web page of a Haskell program built with GHC's wasm
# backend as a reactor. Beside the module, a page needs the JavaScript half of
# its FFI, which GHC's post-linker (`post-link.mjs`, in the compiler's libdir)
# writes from the module, a loader that instantiates the module and calls its
# start export, and a WASI shim for the few system calls the runtime makes.

load(":toolchain.bzl", "HaskellToolchainInfo")

# The loader: the WASI shim and the FFI glue, then the start export.
_LOADER = """\
// Loads {wasm}: a WASI shim for its system calls, the JavaScript FFI glue
// GHC's post-linker wrote for it, then its start export, {start}.
import {{ WASI, OpenFile, File, ConsoleStdout }} from "./browser_wasi_shim/index.js";
import ghc_wasm_jsffi from "./ghc_wasm_jsffi.js";

const fds = [
  new OpenFile(new File([])),
  ConsoleStdout.lineBuffered((line) => console.log(line)),
  ConsoleStdout.lineBuffered((line) => console.warn(line)),
];
const wasi = new WASI([], [], fds);
const instance_exports = {{}};
const {{ instance }} = await WebAssembly.instantiateStreaming(fetch("{wasm}"), {{
  wasi_snapshot_preview1: wasi.wasiImport,
  ghc_wasm_jsffi: ghc_wasm_jsffi(instance_exports),
}});
Object.assign(instance_exports, instance.exports);
wasi.initialize(instance);
await instance.exports.{start}();
"""

def haskell_wasm_bundle_impl(ctx: AnalysisContext) -> list[Provider]:
    module = ctx.attrs.binary[DefaultInfo].default_outputs[0]
    if not module.short_path.endswith(".wasm"):
        fail("{}: `{}` is not a program built with GHC's wasm backend; build with its toolchain (`-m wasm`)".format(ctx.label, ctx.attrs.binary.label))
    toolchain = ctx.attrs._haskell_toolchain[HaskellToolchainInfo]

    loader = ctx.actions.write("index.js", _LOADER.format(wasm = module.basename, start = ctx.attrs.start))

    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    script = """\
out="$1"; module="$2"; libdir_file="$3"; node="$4"; shim="$5"; loader="$6"; index="$7"; shift 7
mkdir -p "$out/browser_wasi_shim"
cp "$module" "$out/"
"$node" "$(cat "$libdir_file")/post-link.mjs" -i "$module" -o "$out/ghc_wasm_jsffi.js"
cp "$shim"/*.js "$out/browser_wasi_shim/"
cp "$loader" "$out/index.js"
cp "$index" "$out/index.html"
for f in "$@"; do cp "$f" "$out/$(basename "$f")"; done
"""
    ctx.actions.run(
        cmd_args(
            "bash",
            "-euc",
            script,
            "--",
            out.as_output(),
            module,
            toolchain.ghc_dir,
            ctx.attrs._node[RunInfo],
            ctx.attrs._wasi_shim[DefaultInfo].default_outputs[0],
            loader,
            ctx.attrs.index_html,
            ctx.attrs.srcs,
        ),
        category = "haskell_wasm_bundle",
    )
    return [DefaultInfo(default_output = out)]
