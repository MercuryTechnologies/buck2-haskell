# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

# The code a toolchain's GHC generates, its codegen: native code for now,
# JavaScript to come. Where the rules depend on it, they ask here rather than
# assume native code: the flags of a link style, the dynamic objects Template
# Haskell needs, bytecode, and the suffixes of objects and interfaces.

load("@prelude//linking:link_info.bzl", "LinkStyle")
load(":toolchain.bzl", "HaskellToolchainInfo")
load(":util.bzl", "output_extensions")

_codegens = ["native"]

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
    if link_style == LinkStyle("shared"):
        return ["-dynamic", "-fPIC"]
    elif link_style == LinkStyle("static_pic"):
        return ["-fPIC", "-fexternal-dynamic-refs"]
    return []

# Whether a static compile also makes dynamic objects and interfaces
# (`-dynamic-too`), which one-shot mode needs for Template Haskell to load.
def makes_dynamic_objects(codegen: str, link_style: LinkStyle, is_worker_execute: bool) -> bool:
    return link_style in [LinkStyle("static_pic"), LinkStyle("static")] and not is_worker_execute

# Whether the compiler makes bytecode, which GHC's interpreter can load for
# Template Haskell instead of objects.
def has_bytecode(codegen: str) -> bool:
    return True

# The suffixes of a compile's objects and interfaces.
def object_extensions(codegen: str, link_style: LinkStyle, profiled: bool) -> (str, str):
    return output_extensions(link_style, profiled)
