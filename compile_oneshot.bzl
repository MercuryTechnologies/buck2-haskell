# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

# The one-shot path of compiling a unit: the metadata step through `ghc -M`,
# and one `ghc -c` per module through `ghc_wrapper`, with package DBs. compile.bzl
# calls into it where the worker does not run the actions.

load("@prelude//linking:link_info.bzl", "LinkStyle")
load("@prelude//utils:argfile.bzl", "argfile", "at_argfile")
load("@prelude//utils:arglike.bzl", "ArgLike")
load(":codegen.bzl", "has_bytecode", "object_extensions", "toolchain_codegen", "writes_stub_dirs")
load(
    ":compile_common.bzl",
    "ArtifactOutputMap",
    "CommonCompileModuleArgs",
    "CompiledModuleTSet",
    "DepsByNameInfo",
    "DirectDep",
    "DynamicDoCompileOptions",
    "GraphInfo",
    "HaskellModule",
    "IndexedPackageDeps",
    "MetadataParams",
    "ModulePackageDeps",
    "add_dynamic_too_if_required",
    "add_output_dirs",
    "categorize_package_deps",
)
load(":library_info.bzl", "HaskellLibraryInfoTSet", "transitive_toolchain_libraries")
load(
    ":toolchain.bzl",
    "HaskellToolchainInfo",
    "HaskellToolchainLibrary",
    "HaskellToolchainPackageDbTSet",
    "augment_toolchain_package_db",
)
load(":util.bzl", "check_is_worker_execute")

def make_package_env(
        *,
        actions: AnalysisActions,
        haskell_toolchain: HaskellToolchainInfo,
        label: Label,
        link_style: LinkStyle,
        enable_profiling: bool,
        allow_worker: bool,
        worker: WorkerInfo | None,
        packagedb_args: cmd_args) -> Artifact:
    # TODO[AH] Avoid duplicates and share identical env files.
    #   The set of package-dbs can be known at the package level, not just the
    #   module level. So, we could generate this file outside of the
    #   dynamic_output action.
    package_env_file = actions.declare_output(".".join([
        label.name,
        "package-db",
        object_extensions(toolchain_codegen(haskell_toolchain), link_style, enable_profiling)[1],
        "env",
    ]))
    package_env = cmd_args(delimiter = "\n")

    is_worker_execute = check_is_worker_execute(worker, allow_worker, haskell_toolchain.use_worker)
    if not is_worker_execute:
        package_env.add(cmd_args(
            packagedb_args,
            format = "package-db {}",
        ).relative_to(package_env_file, parent = 1))
    actions.write(
        package_env_file,
        package_env,
    )
    return package_env_file

# Only add RTS argument list markers if the attribute was specified and is nonempty.
def add_rts_flags(args: cmd_args, flags: None | list[str]):
    if flags:
        args.add(["+RTS"] + flags + ["-RTS"])

def categorize_package_deps_oneshot(
        *,
        module_name: str,
        graph_info: GraphInfo,
        deps_by_name: DepsByNameInfo) -> IndexedPackageDeps:
    tset = graph_info.graph_set.get(module_name)

    categorized = categorize_package_deps(
        module_name = module_name,
        module_package_deps = ModulePackageDeps(packages = tset.value[1] if tset else {}),
        deps_by_name = deps_by_name,
    )

    package_deps = []
    if tset != None:
        for (p, _) in tset.traverse():
            if p[0] == "_":
                package_deps.append(p[1:])

    return IndexedPackageDeps(
        toolchain_deps = categorized.toolchain_deps,
        package_deps = package_deps,
        exposed_package_modules = categorized.exposed_package_modules,
        exposed_package_dbs = categorized.exposed_package_dbs,
    )

# Arguments for GHC when running in oneshot mode.
def compile_oneshot_args(
        actions: AnalysisActions,
        common_args: CommonCompileModuleArgs,
        codegen: str,
        is_worker_execute: bool,
        link_style: LinkStyle,
        link_args: ArgLike,
        enable_th: bool,
        module: HaskellModule,
        md_file: Artifact,
        outputs: ArtifactOutputMap,
        artifact_suffix: str,
        package_deps: list[str],
        packagedb_tag: ArtifactTag) -> cmd_args:
    args = cmd_args()
    args.add(packagedb_tag.tag_artifacts(common_args.package_env_args))

    outputs_dict = outputs.outputs
    objects = [outputs_dict[obj] for obj in module.objects]
    extra_objects = [outputs_dict[obj] for obj in module.extra_objects]
    his = [outputs_dict[hi] for hi in module.interfaces]
    extra_his = [outputs_dict[hi] for hi in module.extra_interfaces]
    hies = [outputs_dict[hie] for hie in module.hie_files]

    args.add("-o", objects[0])
    if not hies:
        args.add(cmd_args("-ohi", his[0]))
    else:
        args.add(cmd_args("-ohi", his[0], hidden = [hies[0]]))

    output_dir = cmd_args([cmd_args(md_file, ignore_artifacts = True, parent = 1), module.prefix_dir], delimiter = "/")
    add_output_dirs(args, output_dir)

    if enable_th and has_bytecode(codegen):
        args.add("-fprefer-byte-code")

    if module.stub_dir != None:
        stubs = outputs_dict[module.stub_dir]
        if writes_stub_dirs(codegen):
            args.add("-stubdir", stubs)
        else:
            # The module has no C stubs, and GHC writes no directory: create
            # it empty, as it is one of the module's outputs.
            actions.run(
                cmd_args(["bash", "-euc", "mkdir -p \"$0\"", stubs]),
                category = "haskell_stubs",
                identifier = "empty-stubdir-{}".format(module.name),
                local_only = True,
                allow_cache_upload = False,
            )

    is_dynamic_too_added = add_dynamic_too_if_required(codegen, is_worker_execute, link_style, args)
    if is_dynamic_too_added:
        args.add("-dyno", extra_objects[0])
        args.add("-dynohi", extra_his[0])

    args.add(link_args)

    args.add(
        cmd_args(
            cmd_args(md_file, format = "-i{}", ignore_artifacts = True, parent = 1),
            "/",
            module.prefix_dir,
            delimiter = "",
        ),
    )

    args.add(cmd_args(package_deps, prepend = "-package"))

    if common_args.is_interp:
        args.add("--interp")

    args.add(module.source)
    return args

# Arguments for `ghc_wrapper` or the worker when running in oneshot mode.
def wrapper_oneshot_args(
        actions: AnalysisActions,
        codegen: str,
        link_style: LinkStyle,
        enable_profiling: bool,
        label: Label,
        module_name: str,
        dependency_modules: CompiledModuleTSet,
        src_envs: None | dict[str, ArgLike],
        packagedb_tag: ArtifactTag):
    args = cmd_args()
    args.add(cmd_args(dependency_modules.reduce("packagedb_deps").keys(), prepend = "--buck2-package-db"))

    dep_file = actions.declare_output(".".join([
        label.name,
        module_name or "pkg",
        "package-db",
        object_extensions(codegen, link_style, enable_profiling)[1],
        "dep",
    ])).as_output()
    tagged_dep_file = packagedb_tag.tag_artifacts(dep_file)
    args.add("--buck2-packagedb-dep", tagged_dep_file)

    # Environment variables are configured per module, and they are global to a process.
    # The worker runs in a single process per target or build, so these would be shared with other modules.
    # Furthermore, lots of entries here would cause high memory usage spikes in the worker, since these have to be
    # decoded as Strings.
    if src_envs:
        for k, v in src_envs.items():
            args.add(cmd_args(
                k,
                format = "--extra-env-key={}",
            ))
            args.add(cmd_args(
                v,
                format = "--extra-env-value={}",
            ))
    return args

# The metadata step in one-shot mode: `ghc -M` through generate_target_metadata.
def oneshot_run_metadata(
        actions: AnalysisActions,
        *,
        arg: MetadataParams,
        ghc_args: cmd_args,
        buck2_args: cmd_args,
        buck_args_file: cmd_args,
        ghc_args_file: cmd_args,
        output: OutputArtifact) -> None:
    haskell_toolchain = arg.unit.unit.haskell_toolchain

    md_args = cmd_args()

    md_args.add("--ghc", haskell_toolchain.compiler)
    if not haskell_toolchain.dep_json:
        md_args.add("--ghc-pkg", haskell_toolchain.packager)

    md_args.add(cmd_args(ghc_args, format = "--ghc-arg={}"))

    md_args.add(cmd_args(arg.sources, format = "--source={}"))

    md_args.add("--source-prefix", arg.strip_prefix)

    md_args.add("--output", output)

    md_args.add(buck2_args)
    md_args.add("--unit-buck-args", buck_args_file)

    md_args.add("--unit-args", ghc_args_file)

    # We won't need to look at the ghc argsfile later, but the user might!
    md_args.add("--use-ghc-args-file-at", actions.declare_output("ghc-args").as_output())

    if arg.per_module_flags_json:
        md_args.add("--per-module-flags", arg.per_module_flags_json)

    md_args_outer = cmd_args(arg.md_gen)
    md_args_outer.add(at_argfile(
        actions = actions,
        name = "dynamic_target_metadata_args",
        args = md_args,
        allow_args = True,
    ))

    actions.run(
        md_args_outer,
        category = "haskell_metadata",
        identifier = arg.suffix if arg.suffix else None,
        allow_cache_upload = arg.allow_cache_upload,
    )

# What one-shot mode adds to a unit's arguments: RTS options, which cannot be
# in an argsfile, and `-c`.
def oneshot_unit_args(
        arg: DynamicDoCompileOptions,
        oneshot_wrapper_args: cmd_args,
        oneshot_args_for_file: cmd_args) -> None:
    # Some rules pass in RTS (e.g. `+RTS ... -RTS`) options for GHC, which can't
    # be parsed when inside an argsfile.
    add_rts_flags(oneshot_wrapper_args, arg.haskell_toolchain.ghc_rts_flags)
    add_rts_flags(oneshot_wrapper_args, arg.ghc_rts_flags)

    oneshot_args_for_file.add("-c")

# The package environment of a unit's modules in one-shot mode: the package
# DBs of its dependencies, local and from the toolchain. Gives the arguments
# that load it, and the toolchain package DB extended with transitive libraries.
def oneshot_package_env_args(
        actions: AnalysisActions,
        *,
        arg: DynamicDoCompileOptions,
        incremental: bool,
        toolchain_package_db: dict[str, HaskellToolchainPackageDbTSet]) -> (cmd_args, dict[str, HaskellToolchainPackageDbTSet]):
    # Add -package-db and -package/-expose-package flags for each Haskell
    # library dependency.

    libs = actions.tset(HaskellLibraryInfoTSet, children = arg.direct_deps_info)

    direct_toolchain_libs = [
        dep[HaskellToolchainLibrary].name
        for dep in arg.deps
        if HaskellToolchainLibrary in dep
    ]
    transitive_toolchain_libs = transitive_toolchain_libraries(libs)
    toolchain_package_db = augment_toolchain_package_db(
        actions,
        toolchain_package_db,
        [dep[HaskellToolchainLibrary] for dep in arg.deps if HaskellToolchainLibrary in dep] +
        transitive_toolchain_libs,
    )
    toolchain_libs = direct_toolchain_libs + [p.name for p in transitive_toolchain_libs] + arg.plugin_params.plugin_toolchain_deps

    toolchain_package_db_tset = actions.tset(
        HaskellToolchainPackageDbTSet,
        children = [toolchain_package_db[name] for name in toolchain_libs if name in toolchain_package_db],
    )

    if incremental:
        if has_bytecode(toolchain_codegen(arg.haskell_toolchain)):
            packagedb_args = cmd_args(libs.project_as_args("empty_package_db"))
        else:
            # Without bytecode, GHC runs a splice by linking the libraries it
            # uses (in node, for JavaScript), so they are registered with
            # their libraries, and the libraries are inputs.
            packagedb_args = cmd_args(
                libs.project_as_args("package_db"),
                hidden = libs.project_as_args("libs"),
            )
    else:
        all_link_group_ids = [l.id for lg in arg.link_group_libs for l in lg.libraries]
        packagedb_args = cmd_args()
        for d in list(libs.traverse()):
            if d.name in all_link_group_ids:
                packagedb_args.add(cmd_args(d.empty_db))
            else:
                packagedb_args.add(cmd_args(d.db))
    for lg in arg.link_group_libs:
        packagedb_args.add(cmd_args(lg.db))

    packagedb_args.add(toolchain_package_db_tset.project_as_args("toolchain_package_db"))

    package_env_file = make_package_env(
        actions = actions,
        haskell_toolchain = arg.haskell_toolchain,
        label = arg.label,
        link_style = arg.link_style,
        enable_profiling = arg.enable_profiling,
        allow_worker = arg.allow_worker,
        worker = arg.worker,
        packagedb_args = packagedb_args,
    )
    # GHC loads interfaces of a wired-in unit, such as ghc-internal's
    # GHC.Internal.Tuple, for a module that imports none of them, so
    # each module has all of them as inputs.
    wired_in_interfaces = [
        interface
        for d in libs.traverse()
        if d.wired_in
        for interface in d.interfaces.get(arg.enable_profiling, [])
    ]
    package_env_args = cmd_args(
        package_env_file,
        prepend = "-package-env",
        hidden = [packagedb_args, wired_in_interfaces],
    )
    return (package_env_args, toolchain_package_db)

# The target's package flags, for the non-incremental build.
def oneshot_target_deps_args(
        target_deps_args: cmd_args,
        toolchain_deps_by_name: dict[str, None],
        direct_deps_by_name: dict[str, DirectDep]) -> None:
    for pkg in toolchain_deps_by_name:
        target_deps_args.add(cmd_args(pkg, prepend = "-package"))

    for pkg in direct_deps_by_name:
        target_deps_args.add(cmd_args(pkg, prepend = "-package"))

# A module's compile arguments in one-shot mode, added to `compile_args_for_file`
# and `wrapper_args_for_file`. Gives the dep files.
def oneshot_compile_module_args(
        actions: AnalysisActions,
        *,
        common_args: CommonCompileModuleArgs,
        codegen: str,
        is_worker_execute: bool,
        link_style: LinkStyle,
        link_args: ArgLike,
        enable_th: bool,
        enable_profiling: bool,
        label: Label,
        module_name: str,
        module: HaskellModule,
        md_file: Artifact,
        outputs: ArtifactOutputMap,
        artifact_suffix: str,
        categorized_package_deps: IndexedPackageDeps,
        dependency_modules: CompiledModuleTSet,
        src_envs: None | dict[str, ArgLike],
        abi_tag: ArtifactTag,
        packagedb_tag: ArtifactTag,
        compile_args_for_file: cmd_args,
        wrapper_args_for_file: cmd_args) -> dict[str, ArtifactTag]:
    compile_args_for_file.add(common_args.oneshot_args_for_file)
    compile_args_for_file.add(compile_oneshot_args(
        actions,
        common_args = common_args,
        codegen = codegen,
        is_worker_execute = is_worker_execute,
        link_style = link_style,
        link_args = link_args,
        enable_th = enable_th,
        module = module,
        md_file = md_file,
        outputs = outputs,
        artifact_suffix = artifact_suffix,
        package_deps = categorized_package_deps.package_deps,
        packagedb_tag = packagedb_tag,
    ))

    wrapper_args_for_file.add(wrapper_oneshot_args(
        actions,
        codegen = codegen,
        link_style = link_style,
        enable_profiling = enable_profiling,
        label = label,
        module_name = module_name,
        dependency_modules = dependency_modules,
        src_envs = src_envs,
        packagedb_tag = packagedb_tag,
    ))

    dep_files = {
        "abi": abi_tag,
        "packagedb": packagedb_tag,
    }
    return dep_files

# A module's arguments in one-shot mode go to `ghc_wrapper` in argsfiles.
def oneshot_module_argsfiles(
        actions: AnalysisActions,
        category_prefix: str,
        module_name: str,
        compile_args_for_file: cmd_args,
        wrapper_args_for_file: cmd_args,
        compile_cmd_args: cmd_args) -> None:
    wrapper_args_for_file.add(cmd_args(argfile(
        actions = actions,
        name = "{}_{}_ghc.argsfile".format(category_prefix, module_name),
        args = compile_args_for_file,
        allow_args = True,
    ), prepend = "--ghc-argsfile"))
    compile_cmd_args.add(at_argfile(
        actions = actions,
        name = "{}_{}.argsfile".format(category_prefix, module_name),
        args = wrapper_args_for_file,
        allow_args = True,
    ))
