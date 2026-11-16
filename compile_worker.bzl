# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

# The worker path of compiling a unit: the metadata step and the module
# compiles that go through the persistent worker, in its make mode. Native
# code only; compile.bzl calls into it where the worker runs the actions.

load("@prelude//linking:link_info.bzl", "LinkStyle")
load(
    ":compile_common.bzl",
    "ArtifactOutputMap",
    "CommonCompileModuleArgs",
    "HaskellModule",
    "MetadataParams",
    "PackagesInfo",
)
load(":ghc_plugin.bzl", "compute_plugin_flags")
load(":library_info.bzl", "HaskellLibraryInfo")
load(":toolchain.bzl", "HaskellToolchainInfo")

# Collect the metadata outputs of the transitive closure of the current unit's dependencies.
def transitive_metadata(actions: AnalysisActions, pkgname: str, packages_info: PackagesInfo) -> Artifact:
    dep_units_file = actions.declare_output("dep-units-{}.json".format(pkgname))
    dep_units = reversed(packages_info.transitive_deps.project_as_json("dep_units", ordering = "topological").traverse())
    actions.write_json(dep_units_file, dep_units, pretty = True)
    return dep_units_file

# Static variant of the dependency unit list for the persistent worker's metadata calculation.
def direct_metadata_static(actions: AnalysisActions, pkgname: str, libs: list[HaskellLibraryInfo]) -> cmd_args:
    dep_units_file = actions.declare_output("dep-units-static-{}.json".format(pkgname))
    dep_units = [struct(name = lib.name, build_plan = lib.skeleton) for lib in libs]
    return cmd_args(
        actions.write_json(dep_units_file, dep_units, with_inputs = True, pretty = True),
        prepend = "--dep-units-static",
    )

# NOTE [the worker in action keys]: The worker writes the cache entries that a
# later build restores units from, and it runs as `exe = WorkerRunInfo(...)`,
# which Buck leaves out of the action's key. So a partly cached build would
# restore units from entries an older worker wrote, which may lack what the
# current one needs, such as a module's external units or import levels, and
# compile against a module graph with edges missing. Making the worker's
# command, its executables included, a hidden input puts the worker in the key:
# a new worker reruns the actions it runs, at the cost of a cold build.
def worker_key_inputs(worker: WorkerInfo | None) -> list:
    return [worker.exe] if worker != None else []

def add_worker_args(
        haskell_toolchain: HaskellToolchainInfo,
        command: cmd_args,
        identifier: str) -> None:
    # The GHC worker socket path is /tmp/ghc-persistent-worker/<build_id>_<target_id>/server,
    # which must stay under the Unix socket path limit (108 bytes). With a
    # 36-char UUID build_id, the target_id must be ≤ 35 chars. We hash the full
    # identifier to keep it short.
    target_id = str(hash(identifier) & 0x7fffffff)
    command.add("--worker-target-id", target_id)

def get_module_outputs(
        module: HaskellModule,
        outputs: ArtifactOutputMap) -> list[OutputArtifact]:
    outputs_dict = outputs.outputs
    objects = [outputs_dict[obj] for obj in module.objects]
    extra_objects = [outputs_dict[obj] for obj in module.extra_objects]
    his = [outputs_dict[hi] for hi in module.interfaces]
    extra_his = [outputs_dict[hi] for hi in module.extra_interfaces]
    hies = [outputs_dict[hie] for hie in module.hie_files]
    return objects + extra_objects + his + extra_his + hies

# Arguments for the worker when running in make mode.
def compile_make_args(
        common_args: CommonCompileModuleArgs,
        module_name: str,
        module: HaskellModule,
        outputs: ArtifactOutputMap,
        md_file: Artifact) -> cmd_args:
    args = cmd_args(
        "--unit",
        common_args.pkgname,
        "--module",
        module_name,
        "--home-unit",
        md_file,
        "-c",
        hidden = [
            common_args.common_args_file,
            get_module_outputs(module, outputs),
            module.source,
        ],
    )
    if common_args.is_interp:
        args.add("--interp")
    return args

def worker_metadata_ghc_args(
        actions: AnalysisActions,
        unit_name: str,
        ghc_args: cmd_args,
        output: OutputArtifact,
        sources: list[Artifact]) -> Artifact:
    makefile = actions.declare_output(unit_name + ".depends.make")

    ghc_args.add("-include-pkg-deps")
    ghc_args.add("-dep-json", cmd_args(output, ignore_artifacts = True))
    ghc_args.add("-dep-makefile", cmd_args(makefile, ignore_artifacts = True))
    ghc_args.add(cmd_args(sources))
    return makefile

# The metadata step through the worker: its build plan for the unit.
def worker_run_metadata(
        actions: AnalysisActions,
        *,
        arg: MetadataParams,
        packages_info: PackagesInfo,
        buck2_args: cmd_args,
        buck_args_file: cmd_args,
        ghc_args_file: cmd_args,
        output: OutputArtifact,
        makefile: Artifact) -> None:
    munit = arg.unit
    unit = munit.unit
    haskell_toolchain = unit.haskell_toolchain

    md_args = cmd_args()
    md_args.add("-M")
    md_args.add("--ghc-dir", haskell_toolchain.ghc_dir)

    # We use the artifact suffix to produce different workers for each
    # combination of link_style and enable_profiling. The worker does not
    # support mixing requests with variations of these parameters.
    add_worker_args(haskell_toolchain, md_args, unit.artifact_suffix)

    md_args.add(buck2_args)

    # Specifying this activates the new build plan logic
    md_args.add("--build-plan", cmd_args(output, ignore_artifacts = True))
    md_args.add("--fields", "exposed_modules,imports,units,th_modules,cache")
    md_args.add(direct_metadata_static(actions, unit.name, arg.haskell_direct_deps_lib_infos))
    md_args.add("--unit", unit.name)
    if munit.is_binary:
        md_args.add("--unit-is-binary")
    md_args.add("--unit-buck-args-path", buck_args_file)
    md_args.add("--dep-units-path", transitive_metadata(actions, unit.name, packages_info))
    md_args.add(cmd_args(ghc_args_file, prepend = "--ghc-args", hidden = [output, makefile.as_output()]))
    if arg.per_module_flags_json:
        md_args.add("--per-module-flags", arg.per_module_flags_json)

    # See NOTE [the worker in action keys].
    md_args.add(cmd_args(hidden = worker_key_inputs(arg.worker)))

    actions.run(
        md_args,
        category = "haskell_metadata",
        identifier = arg.suffix if arg.suffix else None,
        exe = WorkerRunInfo(worker = arg.worker),
        allow_cache_upload = arg.allow_cache_upload,
        # NOTE [worker and remote execution]: Hybrid execution might race
        # the worker locally and remotely. This is pointless when both
        # scenarios use the same worker process, and problematic when the
        # executor aims to terminate the losing side, which would affect all
        # of the compilation requests in progress.
        local_only = True,
    )

# Plugin flags for the worker's build-plan step, which records them in the
# unit's DynFlags for the compile step. Adds the plugins' toolchain
# libraries to `toolchain_libs`.
def worker_metadata_plugin_flags(
        ctx: AnalysisContext,
        link_style: LinkStyle,
        toolchain_libs: list[str],
        link_suffix: str,
        prof_suffix: str) -> (cmd_args, Artifact | None):
    _plugin_flags = compute_plugin_flags(ctx, link_style)

    # combine pkg_flags dictionaries
    all_pkg_flags = dict(_plugin_flags.unit.pkg_flags)
    for per_module_plugin_flags in _plugin_flags.per_module.values():
        all_pkg_flags.update(per_module_plugin_flags.pkg_flags)

    # convert combined pkg_flags to cmd_args
    per_module_pkgs_args = cmd_args()
    for args in all_pkg_flags.values():
        per_module_pkgs_args.add(args)

    # Note how we skip the hidden inputs of the plugins, they should be
    # needed only by the compile step.
    worker_plugin_flags = cmd_args(per_module_pkgs_args, _plugin_flags.unit.mod_flags)
    for name in _plugin_flags.plugin_toolchain_deps:
        if name not in toolchain_libs:
            toolchain_libs.append(name)

    # Create a JSON file mapping module names to their per-module GHC mod_flags
    # (e.g. -fplugin=..., -fplugin-opt=...) for the worker build-plan step.
    _per_module_plugin_flags = {
        module_name: plugin_flags.mod_flags
        for module_name, plugin_flags in _plugin_flags.per_module.items()
    }
    if _per_module_plugin_flags:
        per_module_flags_json = ctx.actions.write_json(
            "metadata_per_module_flags_{}{}{}.json".format(ctx.label.name, link_suffix, prof_suffix),
            _per_module_plugin_flags,
        )
    else:
        per_module_flags_json = None
    return (worker_plugin_flags, per_module_flags_json)

# A module's compile arguments in the worker's make mode, added to
# `wrapper_args_for_file`. Gives the ABI hash inputs and the dep files.
def worker_compile_module_args(
        actions: AnalysisActions,
        *,
        common_args: CommonCompileModuleArgs,
        module_name: str,
        module: HaskellModule,
        outputs: ArtifactOutputMap,
        md_file: Artifact,
        artifact_suffix: str,
        abi_tag: ArtifactTag,
        abi_hash_inputs: typing.Any,  # the ABI projection of the module's dependencies
        wrapper_args_for_file: cmd_args) -> (typing.Any, dict[str, ArtifactTag]):
    wrapper_args_for_file.add(compile_make_args(
        common_args = common_args,
        module_name = module_name,
        module = module,
        outputs = outputs,
        md_file = md_file,
    ))

    # The worker narrows the dep file to the files GHC actually consulted.
    # Tagging here keeps an ABI change from invalidating every module that can reach the
    # change, deferring to the worker's narrowed set.
    abi_hash_inputs = abi_tag.tag_artifacts(abi_hash_inputs)

    # The make worker does not support stub dirs at the moment, so we create it directly.
    # Since the entire module graph's flags are supposed to be fully initialized in the metadata step, we can't pass
    # any module-specific args to the worker (or rather, the worker ignores them in that case).
    if module.stub_dir != None:
        stubs = outputs.outputs[module.stub_dir]
        actions.run(
            cmd_args(["bash", "-euc", "mkdir -p \"$0\"", stubs]),
            category = "haskell_stubs",
            identifier = "worker-dummy-stubdir-{}-{}".format(module_name, artifact_suffix),
            local_only = True,
            # FIXME(jadel): determine whether this is safe to upload to cache
            allow_cache_upload = False,
        )

    dep_files = {
        "abi": abi_tag,
    }
    return (abi_hash_inputs, dep_files)
