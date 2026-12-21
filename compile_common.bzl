# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

# What the one-shot and the worker compile paths share: the records and
# providers of compiled modules, and the helpers both paths call. compile.bzl,
# compile_oneshot.bzl and compile_worker.bzl load it; it loads none of them.

load("@prelude//linking:link_info.bzl", "LinkStyle")
load("@prelude//utils:arglike.bzl", "ArgLike")
load(":codegen.bzl", "makes_dynamic_objects")
load(":ghc_plugin.bzl", "PluginParams")
load(":library_info.bzl", "HaskellLibraryInfo", "HaskellLibraryInfoTSet")
load(":link_info.bzl", "HaskellLinkGroupInfo", "HaskellLinkInfo")
load(":toolchain.bzl", "HaskellToolchainInfo", "HaskellToolchainPackageDbTSet")

CompiledModuleInfo = provider(fields = {
    "name": provider_field(str),
    "abi": provider_field(Artifact | None),
    "interfaces": provider_field(list[Artifact]),
    "hie_files": provider_field(list[Artifact]),
    # object files to link for this module. For most modules this contains one
    # element, but for hs-boot modules it contains none, because the
    # corresponding objects (.o-boot) are empty and shouldn't be linked.
    "objects": provider_field(list[Artifact]),
    # TODO[AH] track this module's package-name/id & package-db instead.
    "db_deps": provider_field(list[Artifact]),
    "package": provider_field(str),
})

# Module dependency graph transitive sets including package deps as leaves
ModGraphTSet = transitive_set()

GraphInfo = record(
    graph = dict[str, list[str]],  # `dict[modname, list[modname]]`
    graph_set = dict[str, ModGraphTSet],
)

ArtifactOutputMap = record(
    outputs = dict[Artifact, OutputArtifact],
)

def _compiled_module_project_as_abi(mod: CompiledModuleInfo) -> cmd_args:
    if mod.abi:
        return cmd_args(mod.abi)
    else:
        return cmd_args()

def _compiled_module_project_as_interfaces(mod: CompiledModuleInfo) -> cmd_args:
    return cmd_args(mod.interfaces)

def _compiled_module_project_as_hie_files(mod: CompiledModuleInfo) -> cmd_args:
    return cmd_args(mod.hie_files)

def _compiled_module_project_as_objects(mod: CompiledModuleInfo) -> cmd_args:
    return cmd_args(mod.objects)

def _compiled_module_reduce_as_packagedb_deps(children: list[dict[Artifact, None]], mod: CompiledModuleInfo | None) -> dict[Artifact, None]:
    # TODO[AH] is there a better way to avoid duplicate package-dbs?
    #   Using a projection instead would produce duplicates.
    result = {db: None for db in mod.db_deps} if mod else {}
    for child in children:
        result.update(child)
    return result

# The module and package of each transitive dependency, for the worker to
# restore before an evaluation.
def _compiled_module_json_as_dep_modules(mod: CompiledModuleInfo) -> struct:
    return struct(name = mod.name, package = mod.package)

CompiledModuleTSet = transitive_set(
    args_projections = {
        "abi": _compiled_module_project_as_abi,
        "interfaces": _compiled_module_project_as_interfaces,
        "hie_files": _compiled_module_project_as_hie_files,
        "objects": _compiled_module_project_as_objects,
    },
    reductions = {
        "packagedb_deps": _compiled_module_reduce_as_packagedb_deps,
    },
    json_projections = {
        "dep_modules": _compiled_module_json_as_dep_modules,
    },
)

DynamicCompileResultInfo = provider(fields = {
    "modules": dict[str, CompiledModuleTSet],
})

# The type of the return value of the `_compile()` function.
CompileResultInfo = record(
    objects = field(list[Artifact]),
    extra_objects = field(list[Artifact]),
    interfaces = field(list[Artifact]),
    extra_interfaces = field(list[Artifact]),
    hie = field(list[Artifact]),
    stubs = field(Artifact),
    hashes = field(list[Artifact]),
    producing_indices = field(bool),
    module_tsets = field(DynamicValue),
)

PackagesInfo = record(
    exposed_package_args = cmd_args,
    packagedb_args = cmd_args,
    local_packagedb_args = cmd_args,
    extra_libs_args = cmd_args,
    transitive_deps = field(HaskellLibraryInfoTSet),
)

# A record that holds module compilation results.
# NOTE: extra_interfaces and extra_objects are needed to hold
# dyn_hi/dyn_o artifacts built with static build. Those files
# are needed for compiling modules with TH for one-shot mode,
# unfortunately.
HaskellModule = record(
    name = field(str),
    source = field(Artifact),
    interfaces = field(list[Artifact]),
    extra_interfaces = field(list[Artifact]),
    hash = field(Artifact | None),
    objects = field(list[Artifact]),
    extra_objects = field(list[Artifact]),
    hie_files = field(list[Artifact]),
    stub_dir = field(Artifact | None),
    prefix_dir = field(str),
)

_gbc_enabled = read_root_config("haskell", "gbc", "false").lower() in ["true", "yes", "on"]

def bytecode_flags(haskell_toolchain: HaskellToolchainInfo) -> list[str]:
    """The flags that make a compile write bytecode next to object code.

    A GHC with bytecode artifacts writes the bytecode to a `.gbc` file
    instead of keeping the module's Core bindings in its interface. The rules
    declare no `.gbc` output yet, so such a file would land next to the
    source and miss the action cache. Unless `haskell.gbc` asks for the
    files, the compile therefore keeps the Core bindings in the interface,
    as a GHC without bytecode artifacts does.
    """
    flags = ["-fbyte-code-and-object-code"]
    if haskell_toolchain.bytecode_artifacts and not _gbc_enabled:
        flags += ["-fno-write-byte-code", "-fwrite-if-simplified-core"]
    return flags

def add_output_dirs(args: cmd_args, output_dir: cmd_args):
    for dir in ["o", "hi", "hie", "dump"] + (["gbc"] if _gbc_enabled else []):
        args.add("-{}dir".format(dir), output_dir)

def add_dynamic_too_if_required(codegen: str, is_worker_execute: bool, link_style: LinkStyle, args: cmd_args) -> bool:
    if makes_dynamic_objects(codegen, link_style, is_worker_execute):
        args.add("-dynamic-too")
        return True
    else:
        return False

CommonCompileModuleArgs = record(
    pkgname = field(str),
    command = field(cmd_args),
    args_for_file = field(cmd_args),
    oneshot_args_for_file = field(cmd_args),
    oneshot_wrapper_args = field(cmd_args),
    common_args_file = field(Artifact),
    package_env_args = field(cmd_args),
    target_deps_args = field(cmd_args),
    toolchain_package_db = field(dict[str, HaskellToolchainPackageDbTSet]),
    is_interp = field(bool),
)

# This _should_ be `tuple[Artifact, ResolvedDynamicValue]`, but:
#     error: `tuple[]` is implemented only for `tuple[T, ...]`
#
# This _could_ be `tuple[Artifact | ResolvedDynamicValue, ...]` but
# `buildifier` hard-errors when `...` is used.
DirectDep = typing.Any

def direct_dep_artifact(dep: DirectDep) -> Artifact:
    """Get the `Artifact` out of a `DirectDep`.

    `DirectDep` is `Any`, so we provide type-annotated accessors for
    `DirectDep` fields.
    """
    return dep[0]

def direct_dep_compile_result(dep: DirectDep) -> DynamicCompileResultInfo:
    """Get the `DynamicCompileResultInfo` out of a `DirectDep`.

    `DirectDep` is `Any`, so we provide type-annotated accessors for
    `DirectDep` fields.
    """
    return dep[1].providers[DynamicCompileResultInfo]

IndexedPackageDeps = record(
    # this will be deprecated.
    toolchain_deps = list[str],
    # this unified package_deps will be used later on.
    package_deps = list[str],
    exposed_package_modules = list[CompiledModuleTSet],
    exposed_package_dbs = list[Artifact],
)

DepsByNameInfo = record(
    direct = dict[str, DirectDep],
    toolchain = dict[str, None],
)

ModulePackageDeps = record(
    packages = dict[str, list[str]],  # `dict[pkgname, list[modname]]`
)

def categorize_package_deps(
        *,
        module_name: str,
        module_package_deps: ModulePackageDeps,
        deps_by_name: DepsByNameInfo) -> IndexedPackageDeps:
    toolchain_deps = []
    exposed_package_modules = []
    exposed_package_dbs = []

    for (dep_pkgname, dep_modules) in module_package_deps.packages.items():
        if dep_pkgname in deps_by_name.toolchain:
            toolchain_deps.append(dep_pkgname)
        elif dep_pkgname in deps_by_name.direct:
            direct_dep = deps_by_name.direct[dep_pkgname]

            exposed_package_dbs.append(direct_dep_artifact(direct_dep))

            for dep_modname in dep_modules:
                exposed_package_modules.append(direct_dep_compile_result(direct_dep).modules[dep_modname])
        else:
            fail("Unknown library dependency '{}' for module '{}'. Add the library to the `deps` attribute".format(dep_pkgname, module_name))

    return IndexedPackageDeps(
        toolchain_deps = toolchain_deps,
        package_deps = [],
        exposed_package_modules = exposed_package_modules,
        exposed_package_dbs = exposed_package_dbs,
    )

UnitParams = record(
    name = field(str),
    link_style = field(LinkStyle),
    enable_profiling = field(bool),
    main = field(None | str),
    enable_haddock = field(bool),
    external_tool_paths = field(list[RunInfo]),
    artifact_suffix = field(str),
    haskell_toolchain = field(HaskellToolchainInfo),
    compiler_flags = field(list[str | ResolvedStringWithMacros]),
    is_worker_execute = field(bool),
    # GHC plugin flags applied to all modules in the unit.
    plugin_flags = field(cmd_args | None, default = None),
)

MetadataUnitParams = record(
    unit = field(UnitParams),
    # List of toolchain libraries that may be needed it. This includes regular
    # direct dependencies and direct plugin packages.
    toolchain_libs = field(list[str]),
    deps = field(list[Dependency]),
    direct_extra_libs = field(list[Dependency]),
    is_binary = field(bool),
)

MetadataParams = record(
    unit = field(MetadataUnitParams),
    direct_deps_link_info = field(list[HaskellLinkInfo]),
    haskell_direct_deps_lib_infos = field(list[HaskellLibraryInfo]),
    md_gen = field(RunInfo),
    sources = field(list[Artifact]),
    strip_prefix = field(str),
    suffix = field(str),
    worker = field(None | WorkerInfo),
    allow_worker = field(bool),
    allow_cache_upload = field(bool),
    label = field(Label),
    incremental = field(bool),
    linker_info = field(typing.Any),
    # JSON file mapping module names to lists of per-module GHC mod_flags (e.g. -fplugin=...).
    # Passed to the build-plan step and to generate_target_metadata.py.
    per_module_flags_json = field(Artifact | None, default = None),
)

DynamicDoCompileOptions = record(
    artifact_suffix = str,
    compiler_flags = list[typing.Any],  # Arguments.
    ghc_rts_flags = list[typing.Any],  # Arguments.
    deps = list[Dependency],
    direct_extra_libs = list[Dependency],
    direct_deps_info = list[HaskellLibraryInfoTSet],
    direct_deps_link_info = list[HaskellLinkInfo],
    haskell_direct_deps_lib_infos = list[HaskellLibraryInfo],
    enable_haddock = bool,
    enable_profiling = bool,
    external_tool_paths = list[RunInfo],
    ghc_wrapper = RunInfo,
    haskell_toolchain = HaskellToolchainInfo,
    linker_info = typing.Any,
    label = Label,
    link_style = LinkStyle,
    link_args = ArgLike,
    main = str | None,
    md_file = Artifact,
    modules = dict[str, HaskellModule],
    pkgname = str,
    sources = list[typing.Any],  # Source.
    sources_deps = dict[typing.Any, list[typing.Any]],  # Source -> list[Source].
    srcs_envs = dict[typing.Any, dict[str, typing.Any]],  # Source -> (str -> Argument).
    toolchain_deps_by_name = dict[str, None],
    worker = WorkerInfo | None,
    allow_worker = bool,
    is_worker_execute = bool,
    allow_cache_upload = bool,
    link_group_libs = list[HaskellLinkGroupInfo],
    plugin_params = PluginParams,
    is_interp = field(bool, default = False),
)
