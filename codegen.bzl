# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

# The code a toolchain's GHC generates, its codegen: native code, or
# JavaScript from a GHC built for javascript-unknown-ghcjs. Where the rules
# depend on it, they ask here rather than assume native code: the flags of a
# link style, the dynamic objects Template Haskell needs, bytecode, and the
# suffixes of objects and interfaces.
#
# A JavaScript compile has none of the dynamic objects or bytecode: its GHC
# runs Template Haskell splices in `node`, through its external interpreter.
# Its objects are `js_o`, so they never pass for native ones; its interfaces
# stay `hi`, the only suffix GHC looks for in other packages. The persistent
# worker compiles native code only.
#
# A wasm compile, from a GHC built for wasm32-wasi, is static like a
# JavaScript one, with `wasm_o` objects and `hi` interfaces, but has C stubs:
# the JavaScript FFI of the wasm backend goes through C.

load("@prelude//linking:link_info.bzl", "LinkStyle")
load(":toolchain.bzl", "HaskellToolchainInfo")
load(":util.bzl", "output_extensions")

_codegens = ["native", "javascript", "wasm"]

def toolchain_codegen(toolchain: HaskellToolchainInfo) -> str:
    codegen = toolchain.codegen
    if codegen not in _codegens:
        fail("Unknown codegen `{}` in the Haskell toolchain; expected one of {}".format(
            codegen,
            _codegens,
        ))
    return codegen

# The flags a link style adds to a compile.
def link_style_flags(codegen: str, link_style: LinkStyle) -> list[str]:
    if codegen in ["javascript", "wasm"]:
        return []
    if link_style == LinkStyle("shared"):
        return ["-dynamic", "-fPIC"]
    elif link_style == LinkStyle("static_pic"):
        return ["-fPIC", "-fexternal-dynamic-refs"]
    return []

# Whether a static compile also makes dynamic objects and interfaces
# (`-dynamic-too`), which one-shot mode needs for Template Haskell to load.
def makes_dynamic_objects(codegen: str, link_style: LinkStyle, is_worker_execute: bool) -> bool:
    if codegen in ["javascript", "wasm"]:
        return False
    return link_style in [LinkStyle("static_pic"), LinkStyle("static")] and not is_worker_execute

# Whether the compiler makes bytecode, which GHC's interpreter can load for
# Template Haskell instead of objects.
def has_bytecode(codegen: str) -> bool:
    return codegen == "native"

# The suffixes of a compile's objects and interfaces.
def object_extensions(codegen: str, link_style: LinkStyle, profiled: bool) -> (str, str):
    if codegen == "javascript":
        # Interfaces keep GHC's own suffixes: for another package's modules,
        # GHC looks for `hi` (or `p_hi`), whatever `-hisuf` says.
        return ("p_js_o", "p_hi") if profiled else ("js_o", "hi")
    if codegen == "wasm":
        return ("p_wasm_o", "p_hi") if profiled else ("wasm_o", "hi")
    return output_extensions(link_style, profiled)

# Whether GHC writes a module's C stubs into its `-stubdir`. A JavaScript
# compile has no C stubs and never creates the directory.
def writes_stub_dirs(codegen: str) -> bool:
    return codegen in ["native", "wasm"]

# Fail at analysis, before any action runs, when the worker would compile code
# other than native.
def check_worker_codegen(codegen: str, is_worker_execute: bool) -> None:
    if is_worker_execute and codegen != "native":
        fail(
            "The GHC persistent worker compiles native code only, but the Haskell toolchain's codegen is `{}`. ".format(codegen) +
            "Build with the worker off (`-c ghc-worker.enable=false`), or set `allow_worker = False` on the target.",
        )
