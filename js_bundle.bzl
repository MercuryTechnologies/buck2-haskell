# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

# haskell_js_bundle: a web page of a Haskell program built with GHC's
# JavaScript backend. It takes the program's `all.js` from its `.jsexe`
# directory, an `index.html` of its own that loads `all.js` (or GHC's own),
# and static files, into one directory to serve.

def haskell_js_bundle_impl(ctx: AnalysisContext) -> list[Provider]:
    binary = ctx.attrs.binary[DefaultInfo]
    if "jsexe" not in binary.sub_targets:
        fail("{}: `{}` is not a program built with GHC's JavaScript backend; build with its toolchain (`-m javascript`)".format(ctx.label, ctx.attrs.binary.label))
    jsexe = binary.sub_targets["jsexe"][DefaultInfo].default_outputs[0]

    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    script = """\
out="$1"; jsexe="$2"; index="$3"; shift 3
mkdir -p "$out"
cp "$jsexe/all.js" "$out/all.js"
if [ -n "$index" ]; then cp "$index" "$out/index.html"; else cp "$jsexe/index.html" "$out/index.html"; fi
for f in "$@"; do cp "$f" "$out/$(basename "$f")"; done
"""
    ctx.actions.run(
        cmd_args(
            "bash",
            "-euc",
            script,
            "--",
            out.as_output(),
            jsexe,
            ctx.attrs.index_html if ctx.attrs.index_html else "",
            ctx.attrs.srcs,
        ),
        category = "haskell_js_bundle",
    )
    return [DefaultInfo(default_output = out)]
