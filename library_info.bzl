# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

load(
    "@prelude//linking:link_info.bzl",
    "LinkStyle",
)
load(
    ":toolchain.bzl",
    "HaskellToolchainLibrary",
)

HaskellPackageConfInfo = record(
    final_conf = Artifact | None,
    empty_conf = Artifact | None,
    deps_conf = Artifact | None,
)

ExtraLibraryInfo = record(
    as_deps = list[Dependency],
    extra_libs = list[Artifact],
    extra_lib_dyns = list[DynamicValue],
)

# A record of a Haskell library.
HaskellLibraryInfo = record(
    # The library target name: e.g. "rts"
    name = str,
    # package config database: e.g. platform009/build/ghc/lib/package.conf.d
    db = Artifact,
    # package config database, referring to the empty lib which is only used for compilation
    empty_db = Artifact | None,
    # package config database, used for ghc -M
    deps_db = Artifact | None,
    # e.g. "base-4.13.0.0"
    id = str,
    # conf files
    conf = HaskellPackageConfInfo,
    # dynamic dependency information
    dynamic = None | dict[bool, DynamicValue],
    # Interface files indexed by profiling enabled/disabled
    interfaces = dict[bool, list[Artifact]],
    # Object files indexed by profiling enabled/disabled
    objects = dict[bool, list[Artifact]],
    # HIE files indexed by profiling enabled/disabled
    hie_files = dict[bool, list[Artifact]],
    stub_dirs = list[Artifact],
    # resultant libraries
    libs = field(list[Artifact], []),
    # Package version, used to specify the full package when exposing it,
    # e.g. filepath-1.4.2.1, deepseq-1.4.4.0.
    # Internal packages default to 1.0.0, e.g. `fbcode-dsi-logger-hs-types-1.0.0`.
    version = str,
    is_prebuilt = bool,
    profiling_enabled = bool,

    # Toolchain package dependencies
    toolchain_dependencies = list[HaskellToolchainLibrary],
    md_file = Artifact | None,
    skeleton = field(Artifact | None, None),
    # The modules of other packages the library exposes under its own
    # names, as "pkgname:Module" by name.
    reexported_modules = field(dict[str, str], {}),
    # The modules it exposes with no source, which the compiler provides.
    virtual_modules = field(list[str], []),
    # Whether GHC loads the library's interfaces without an import naming
    # them, as it does those of a wired-in unit such as ghc-internal.
    wired_in = field(bool, False),
)

# If the target is a haskell library, the HaskellLibraryProvider
# contains its HaskellLibraryInfo. (in contrast to a HaskellLinkInfo,
# which contains the HaskellLibraryInfo for all the transitive
# dependencies). Direct dependencies are treated differently from
# indirect dependencies for the purposes of module visibility.
HaskellLibraryProvider = provider(
    fields = {
        "lib": provider_field(dict[LinkStyle, HaskellLibraryInfo] | None, default = None),
        "prof_lib": provider_field(dict[LinkStyle, HaskellLibraryInfo] | None, default = None),
    },
)

def _project_as_package_db(lib: HaskellLibraryInfo) -> cmd_args:
    return cmd_args(lib.db)

def _project_as_empty_package_db(lib: HaskellLibraryInfo) -> cmd_args:
    return cmd_args(lib.empty_db) if lib.empty_db != None else cmd_args()

def _project_as_deps_package_db(lib: HaskellLibraryInfo) -> cmd_args:
    return cmd_args(lib.deps_db) if lib.deps_db != None else cmd_args()

def _project_as_libs(lib: HaskellLibraryInfo) -> cmd_args:
    return cmd_args(lib.libs)

def _project_as_interfaces(lib: HaskellLibraryInfo) -> cmd_args:
    args = cmd_args()
    for _profiling, ifaces in lib.interfaces.items():
        args.add(ifaces)
    return args

def _json_as_dep_units(lib: HaskellLibraryInfo) -> struct:
    return struct(
        name = lib.name,
        build_plan = lib.md_file,
    )

HaskellLibraryInfoTSet = transitive_set(
    args_projections = {
        "package_db": _project_as_package_db,
        "empty_package_db": _project_as_empty_package_db,
        "deps_package_db": _project_as_deps_package_db,
        "libs": _project_as_libs,
        "interfaces": _project_as_interfaces,
    },
    json_projections = {
        "dep_units": _json_as_dep_units,
    },
)

# The toolchain libraries used by any library in `libs`, deduplicated.
#
# This deliberately traverses instead of using a tset reduction: reductions are
# computed and retained at every node, which costs memory proportional to
# nodes x closure size. Post-order traversal yields the same order a
# "children first, then own deps" reduction would.
def transitive_toolchain_libraries(libs: HaskellLibraryInfoTSet) -> list[HaskellToolchainLibrary]:
    seen = set()
    for lib in libs.traverse(ordering = "postorder"):
        seen.update(lib.toolchain_dependencies)
    return list(seen)

# Transitive set carrying (module_path, source_artifact) pairs from haskell_library targets.
# Each node's value is a list of (str, Artifact) where str is the path relative to the
# source root (strip_prefix applied), e.g. "App/Foo.hs".
HaskellSourcesTSet = transitive_set()

HaskellSourceInfo = provider(
    fields = {
        "srcs": provider_field(HaskellSourcesTSet),
    },
)

# This seems extremely incorrect but it's what
# `../linking/link_info.bzl` does as well!
def get_libname(linkable):
    return (linkable.lib.basename.removeprefix("lib").removesuffix(linkable.lib.extension))
