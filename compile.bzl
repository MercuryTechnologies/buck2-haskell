# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under both the MIT license found in the
# LICENSE-MIT file in the root directory of this source tree and the Apache
# License, Version 2.0 found in the LICENSE-APACHE file in the root directory
# of this source tree.

load("@prelude//:paths.bzl", "paths")
load("@prelude//cxx:cxx_context.bzl", "get_cxx_toolchain_info")
load(
    "@prelude//cxx:preprocessor.bzl",
    "CPreprocessor",
    "CPreprocessorInfo",
    "CPreprocessorTSet",
    "cxx_inherited_preprocessor_infos",
)
load(
    "@prelude//linking:link_info.bzl",
    "LinkStyle",
    "MergedLinkInfo",
    "SharedLibLinkable",
    "get_link_args_for_strategy",
    "to_link_strategy",
    "unpack_link_args",
)
load("@prelude//utils:argfile.bzl", "argfile", "at_argfile")
load("@prelude//utils:arglike.bzl", "ArgLike")
load("@prelude//utils:graph_utils.bzl", "post_order_traversal")
load("@prelude//utils:strings.bzl", "strip_prefix")
load("@prelude//utils:utils.bzl", "dedupe_by_value")
load(
    ":codegen.bzl",
    "check_worker_codegen",
    "has_bytecode",
    "link_style_flags",
    "makes_dynamic_objects",
    "object_extensions",
    "toolchain_codegen",
)
load(
    ":compile_common.bzl",
    "ArtifactOutputMap",
    "bytecode_flags",
    "CommonCompileModuleArgs",
    "CompileResultInfo",
    "CompiledModuleInfo",
    "CompiledModuleTSet",
    "DepsByNameInfo",
    "DirectDep",
    "DynamicCompileResultInfo",
    "DynamicDoCompileOptions",
    "GraphInfo",
    "HaskellModule",
    "MetadataParams",
    "MetadataUnitParams",
    "ModGraphTSet",
    "ModulePackageDeps",
    "PackagesInfo",
    "UnitParams",
    "add_dynamic_too_if_required",
    "add_output_dirs",
    "categorize_package_deps",
)
load(
    ":compile_oneshot.bzl",
    "categorize_package_deps_oneshot",
    "oneshot_compile_module_args",
    "oneshot_module_argsfiles",
    "oneshot_package_env_args",
    "oneshot_run_metadata",
    "oneshot_target_deps_args",
    "oneshot_unit_args",
)
load(
    ":compile_worker.bzl",
    "add_worker_args",
    "worker_compile_module_args",
    "worker_key_inputs",
    "worker_metadata_ghc_args",
    "worker_metadata_plugin_flags",
    "worker_run_metadata",
)
load(
    ":ghc_plugin.bzl",
    "PluginFlags",
    "PluginParams",
    "pkg_flags_as_cmd_args",
    "plugin_flags_as_cmd_args",
    "plugin_params_per_module_as_cmd_args",
)
load(
    ":library_info.bzl",
    "ExtraLibraryInfo",
    "HaskellLibraryInfo",
    "HaskellLibraryInfoTSet",
    "HaskellLibraryProvider",
    "get_libname",
    "transitive_toolchain_libraries",
)
load(
    ":link_info.bzl",
    "GhcLinkableInfo",
    "HaskellLinkGroupProvider",
    "HaskellLinkInfo",
    "get_link_infos_from_extra_lib_info",
    "make_extra_libraries_tset",
    "traverse_extra_libraries",
)
load(
    ":toolchain.bzl",
    "DynamicHaskellToolchainPackageDbInfo",
    "HaskellToolchainInfo",
    "HaskellToolchainLibrary",
    "HaskellToolchainPackageDbTSet",
    "augment_toolchain_package_db",
)
load(
    ":util.bzl",
    "attr_deps",
    "attr_deps_haskell_lib_infos",
    "attr_deps_haskell_link_group_infos",
    "attr_deps_haskell_link_infos",
    "attr_deps_haskell_toolchain_libraries",
    "check_is_worker_execute",
    "decompose_main",
    "get_artifact_suffix",
    "is_haskell_boot",
    "is_haskell_src",
    "make_haskell_names_from_label",
    "md_dependencies",
    "md_module_mapping",
    "output_extensions",
    "src_to_module_name",
    "srcs_to_pairs",
)

def _strip_prefix(prefix: str, s: str) -> str:
    stripped = strip_prefix(prefix, s)

    return stripped if stripped != None else s

def _modules_by_name(
        ctx: AnalysisContext,
        *,
        sources: list[Artifact],
        is_worker_execute: bool,
        link_style: LinkStyle,
        enable_profiling: bool,
        suffix: str,
        module_prefix: str | None,
        is_haskell_binary: bool,
        src_main: Artifact | None,
        is_interp: bool) -> dict[str, HaskellModule]:
    modules = {}
    predefined_name_map = {}

    if is_haskell_binary and src_main:
        if ctx.attrs.main:
            (main_module, _main_function) = decompose_main(ctx.attrs.main)
        else:
            main_module = "Main"
        predefined_name_map[src_main.short_path] = main_module
        main_path = main_module.replace(".", "/")
    else:
        main_module = None
        main_path = None

    codegen = toolchain_codegen(ctx.attrs._haskell_toolchain[HaskellToolchainInfo])
    osuf, hisuf = object_extensions(codegen, link_style, enable_profiling)

    for src in sources:
        bootsuf = ""
        if is_haskell_boot(src.short_path):
            bootsuf = "-boot"
        elif not is_haskell_src(src.short_path):
            continue

        module_name = src_to_module_name(src.short_path, predefined_name_map) + bootsuf
        if module_name == main_module:
            interface_path = main_path + "." + hisuf
            object_path = main_path + "." + osuf
            hie_path = main_path + ".hie"
        else:
            if module_prefix:
                short_path_stripped = module_prefix.replace(".", "/") + "/" + src.short_path
                interface_path = paths.replace_extension(short_path_stripped, "." + hisuf + bootsuf)
                module_name = "{}.{}".format(module_prefix, module_name)
            else:
                s = src.short_path
                for prefix in ctx.attrs.strip_prefix:
                    s1 = strip_prefix(prefix, src.short_path)
                    if s1 != None:
                        module_name = _strip_prefix(".", _strip_prefix(prefix.replace("/", "."), module_name))
                        s = s1
                        break
                short_path_stripped = _strip_prefix("/", s)
                interface_path = paths.replace_extension(short_path_stripped, "." + hisuf + bootsuf)
            object_path = paths.replace_extension(short_path_stripped, "." + osuf + bootsuf)
            # GHC writes Foo.hie-boot for Foo.hs-boot, beside Foo.hie.
            hie_path = paths.replace_extension(short_path_stripped, ".hie" + bootsuf)

        interface = ctx.actions.declare_output("mod-" + suffix, interface_path)
        interfaces = [interface]

        if is_interp:
            objects = []
        else:
            object = ctx.actions.declare_output("mod-" + suffix, object_path)
            objects = [object]

        hie_file = ctx.actions.declare_output("mod-" + suffix, hie_path)
        hie_files = [hie_file]

        if ctx.attrs.incremental:
            hash = ctx.actions.declare_output("mod-" + suffix, interface_path + ".hash")
        else:
            hash = None

        if makes_dynamic_objects(codegen, link_style, is_worker_execute):
            dyn_osuf, dyn_hisuf = output_extensions(LinkStyle("shared"), enable_profiling)
            if module_name == main_module:
                extra_interface_path = main_path + "." + dyn_hisuf
                extra_object_path = main_path + "." + dyn_osuf
            else:
                extra_interface_path = paths.replace_extension(short_path_stripped, "." + dyn_hisuf + bootsuf)
                extra_object_path = paths.replace_extension(short_path_stripped, "." + dyn_osuf + bootsuf)
            extra_interface = ctx.actions.declare_output("mod-" + suffix, extra_interface_path)
            extra_interfaces = [extra_interface]
            extra_object = ctx.actions.declare_output("mod-" + suffix, extra_object_path)
            extra_objects = [extra_object]
        else:
            extra_interfaces = []
            extra_objects = []

        if ctx.attrs.incremental:
            if bootsuf == "":
                stub_dir = ctx.actions.declare_output("stub-" + suffix + "-" + module_name, dir = True)
            else:
                stub_dir = None
        else:
            stub_dir = None

        prefix_dir = "mod-" + suffix

        modules[module_name] = HaskellModule(
            name = module_name,
            source = src,
            interfaces = interfaces,
            extra_interfaces = extra_interfaces,
            hash = hash,
            objects = objects,
            extra_objects = extra_objects,
            hie_files = hie_files,
            stub_dir = stub_dir,
            prefix_dir = prefix_dir,
        )
    return modules

# Assemble GHC arguments that are specific to a given unit, but not to a module.
# Used for the metadata step as a basis for oneshot mode and as the full argument list for the make mode worker.
# The worker also stores these in the metadata JSON in order to restore the unit state from cache after restarting.
# In oneshot mode, the compile step also uses these arguments.
def unit_ghc_args(actions: AnalysisActions, arg: UnitParams) -> cmd_args:
    args = cmd_args(
        "-no-link",
        "-i",
        "-j",
        "-hide-all-packages",
        "-fwrite-ide-info",
        "-package-env=-",
    )
    args.add(arg.haskell_toolchain.compiler_flags)

    # Plugin flags come before compiler_flags so that user-provided flags
    # appear later on the GHC command line and can override earlier defaults.
    if arg.plugin_flags != None:
        args.add(arg.plugin_flags)

    args.add(arg.compiler_flags)

    args.add("-this-unit-id", arg.name)

    if arg.enable_profiling:
        args.add("-prof")

    codegen = toolchain_codegen(arg.haskell_toolchain)
    args.add(link_style_flags(codegen, arg.link_style))

    add_dynamic_too_if_required(codegen, arg.is_worker_execute, arg.link_style, args)

    if arg.haskell_toolchain.has_interpreter and has_bytecode(codegen):
        args.add(bytecode_flags(arg.haskell_toolchain))

    osuf, hisuf = object_extensions(codegen, arg.link_style, arg.enable_profiling)
    args.add("-osuf", osuf, "-hisuf", hisuf)

    if arg.main != None:
        args.add(["-main-is", arg.main])

    if arg.enable_haddock:
        args.add("-haddock")

    return args

def unit_buck2_args(actions: AnalysisActions, arg: UnitParams) -> cmd_args:
    args = cmd_args()
    args.add(cmd_args(
        arg.external_tool_paths,
        format = "--bin-exe={}",
    ))
    return args

def metadata_unit_args(
        actions: AnalysisActions,
        arg: MetadataUnitParams,
        packages_info: PackagesInfo,
        output: OutputArtifact) -> (cmd_args, cmd_args):
    # Configure all output directories to use e.g. `mod-shared` next to the metadata file (`output`).
    output_dir = cmd_args(
        [cmd_args(output, ignore_artifacts = True, parent = 1), "mod-" + arg.unit.artifact_suffix],
        delimiter = "/",
    )

    ghc_args = unit_ghc_args(actions, arg.unit)

    add_output_dirs(ghc_args, output_dir)

    package_flag = _package_flag(arg.unit.haskell_toolchain)
    ghc_args.add(cmd_args(arg.toolchain_libs, prepend = package_flag))

    if not arg.unit.is_worker_execute:
        ghc_args.add(cmd_args(packages_info.local_packagedb_args, prepend = "-package-db"))
        ghc_args.add(cmd_args(packages_info.exposed_package_args, hidden = packages_info.local_packagedb_args))
    else:
        # Real local package dbs are not inputs because the worker resolves local package flags against the db
        # built from --dep-units-static data.
        ghc_args.add(packages_info.exposed_package_args)

    ghc_args.add(cmd_args(packages_info.packagedb_args, prepend = "-package-db"))
    if has_bytecode(toolchain_codegen(arg.unit.haskell_toolchain)):
        ghc_args.add("-fprefer-byte-code")
    ghc_args.add(packages_info.extra_libs_args)

    buck2_args = unit_buck2_args(actions, arg.unit)

    return (ghc_args, buck2_args)

def _dynamic_target_metadata_impl(
        actions: AnalysisActions,
        output: OutputArtifact,
        arg: MetadataParams,
        pkg_deps: None | ResolvedDynamicValue) -> list[Provider]:
    munit = arg.unit
    unit = munit.unit

    haskell_toolchain = unit.haskell_toolchain

    is_worker_execute = arg.unit.unit.is_worker_execute

    # Add -package-db and -package/-expose-package flags for each Haskell
    # library dependency.

    packages_info = get_packages_info(
        actions,
        arg.label,
        munit.deps,
        munit.direct_extra_libs,
        arg.direct_deps_link_info,
        haskell_toolchain,
        arg.linker_info,
        arg.haskell_direct_deps_lib_infos,
        unit.link_style,
        specify_pkg_version = False,
        enable_profiling = unit.enable_profiling,
        use_empty_lib = True,
        for_deps = True,
        pkg_deps = pkg_deps,
        is_worker_execute = is_worker_execute,
        unit_direct_toolchain_libs = munit.toolchain_libs,
    )
    package_flag = _package_flag(haskell_toolchain)

    (ghc_args, buck2_args) = metadata_unit_args(actions, munit, packages_info, output)

    buck_args_file = argfile(
        actions = actions,
        name = "haskell_metadata_buck2_{}.args".format(unit.name),
        args = buck2_args,
        allow_args = True,
    )

    if is_worker_execute:
        makefile = worker_metadata_ghc_args(actions, unit.name, ghc_args, output, arg.sources)

    ghc_args_file = argfile(
        actions = actions,
        name = "haskell_metadata_ghc_{}.args".format(unit.name),
        args = ghc_args,
        allow_args = True,
    )

    if is_worker_execute:
        worker_run_metadata(
            actions,
            arg = arg,
            packages_info = packages_info,
            buck2_args = buck2_args,
            buck_args_file = buck_args_file,
            ghc_args_file = ghc_args_file,
            output = output,
            makefile = makefile,
        )
    else:
        oneshot_run_metadata(
            actions,
            arg = arg,
            ghc_args = ghc_args,
            buck2_args = buck2_args,
            buck_args_file = buck_args_file,
            ghc_args_file = ghc_args_file,
            output = output,
        )

    return []

_dynamic_target_metadata = dynamic_actions(
    impl = _dynamic_target_metadata_impl,
    attrs = {
        "output": dynattrs.output(),
        "arg": dynattrs.value(MetadataParams),
        "pkg_deps": dynattrs.option(dynattrs.dynamic_value()),
    },
)

def target_metadata(
        ctx: AnalysisContext,
        *,
        link_style: LinkStyle,
        enable_profiling: bool,
        enable_haddock: bool,
        main: None | str,
        is_binary: bool,
        sources: list[Artifact],
        worker: WorkerInfo | None) -> Artifact:
    prof_suffix = "-prof" if enable_profiling else ""
    link_suffix = "-" + link_style.value
    md_file = ctx.actions.declare_output(ctx.label.name + link_suffix + prof_suffix + ".md.json")
    md_gen = ctx.attrs._generate_target_metadata[RunInfo]
    if not ctx.attrs._haskell_toolchain[HaskellToolchainInfo].dep_json:
        # A stock GHC: the module graph from `ghc -M` and `ghc-pkg dump`.
        md_gen = ctx.attrs._generate_target_metadata_stock[RunInfo]

    libprefix = repr(ctx.label.path).replace("//", "_").replace("/", "_")

    if getattr(ctx.attrs, "use_same_package_name", None):  # haskell_library case
        (pkgname, libname) = make_haskell_names_from_label(ctx.label, ctx.attrs.use_same_package_name)
    else:  # haskell_binary case
        (pkgname, libname) = make_haskell_names_from_label(ctx.label, False)

    haskell_toolchain = ctx.attrs._haskell_toolchain[HaskellToolchainInfo]
    linker_info = get_cxx_toolchain_info(ctx).linker_info

    allow_worker = ctx.attrs.allow_worker
    is_worker_execute = check_is_worker_execute(worker, allow_worker, haskell_toolchain.use_worker)
    check_worker_codegen(toolchain_codegen(haskell_toolchain), is_worker_execute)

    toolchain_libs = [dep.name for dep in attr_deps_haskell_toolchain_libraries(ctx)]

    haskell_direct_deps_lib_infos = attr_deps_haskell_lib_infos(
        ctx,
        link_style,
        enable_profiling,
    )

    # The object and interface file paths are depending on the real module name
    # as inferred by GHC, not the source file path; currently this requires the
    # module name to correspond to the source file path as otherwise GHC will
    # not be able to find the created object or interface files in the search
    # path.
    #
    # (module X.Y.Z must be defined in a file at X/Y/Z.hs)

    # Plugin flags are passed to the worker's buildplan step so that DynFlags
    # stored in the HUG include plugin info for the compile step. In non-worker
    # mode the metadata step runs `ghc -M` which must NOT receive -fplugin flags
    # (GHC would attempt to load the plugin during makedepend, which fails).
    if is_worker_execute:
        (worker_plugin_flags, per_module_flags_json) = worker_metadata_plugin_flags(ctx, link_style, toolchain_libs, link_suffix, prof_suffix)
    else:
        worker_plugin_flags = None
        per_module_flags_json = None

    ctx.actions.dynamic_output_new(_dynamic_target_metadata(
        pkg_deps = haskell_toolchain.packages.dynamic if haskell_toolchain.packages else None,
        output = md_file.as_output(),
        arg = MetadataParams(
            unit = MetadataUnitParams(
                unit = UnitParams(
                    name = pkgname,
                    link_style = link_style,
                    enable_profiling = enable_profiling,
                    enable_haddock = enable_haddock,
                    main = main,
                    external_tool_paths = [tool[RunInfo] for tool in ctx.attrs.external_tools],
                    artifact_suffix = get_artifact_suffix(link_style, enable_profiling),
                    haskell_toolchain = haskell_toolchain,
                    compiler_flags = ctx.attrs.compiler_flags,
                    is_worker_execute = is_worker_execute,
                    plugin_flags = worker_plugin_flags,
                ),
                toolchain_libs = toolchain_libs,
                deps = attr_deps(ctx),
                direct_extra_libs = ctx.attrs.extra_libraries,
                is_binary = is_binary,
            ),
            direct_deps_link_info = attr_deps_haskell_link_infos(ctx),
            haskell_direct_deps_lib_infos = haskell_direct_deps_lib_infos,
            md_gen = md_gen,
            sources = sources,
            strip_prefix = str(ctx.label.path),
            suffix = link_style.value + ("+prof" if enable_profiling else ""),
            worker = worker,
            allow_worker = allow_worker,
            allow_cache_upload = ctx.attrs.allow_cache_upload,
            label = ctx.label,
            incremental = ctx.attrs.incremental,
            linker_info = linker_info,
            per_module_flags_json = per_module_flags_json,
        ),
    ))

    return md_file.with_associated_artifacts([src for src in sources if not src.is_source])

# List of a unit's modules for the persistent worker's metadata calculation.
def target_skeleton(ctx: AnalysisContext, sources: list[Artifact]) -> Artifact:
    # Mirrors the module naming of _modules_by_name.
    # Boot files are skipped because they are not importable from other units.
    modules = []
    for src in sources:
        if is_haskell_boot(src.short_path) or not is_haskell_src(src.short_path):
            continue

        module_name = src_to_module_name(src.short_path)
        if ctx.attrs.module_prefix:
            module_name = "{}.{}".format(ctx.attrs.module_prefix, module_name)
        else:
            for prefix in ctx.attrs.strip_prefix:
                if strip_prefix(prefix, src.short_path) != None:
                    module_name = _strip_prefix(".", _strip_prefix(prefix.replace("/", "."), module_name))
                    break

        modules.append(module_name)

    skeleton_file = ctx.actions.declare_output("skeleton.json")
    ctx.actions.write_json(skeleton_file, modules, pretty = True)
    return skeleton_file

def _package_flag(toolchain: HaskellToolchainInfo) -> str:
    if toolchain.support_expose_package:
        return "-expose-package"
    else:
        return "-package"

# Get list of extra library artifacts and dynamic value associated with them
def get_extra_lib_info(
        link_style: LinkStyle,
        extra_libraries: list[Dependency]) -> ExtraLibraryInfo:
    extra_libs = []
    extra_lib_dyns = []
    for lib in extra_libraries:
        x = lib[MergedLinkInfo]._infos[to_link_strategy(link_style)].value
        extra_libs.extend([l.lib for l in x.default.linkables])
    extra_lib_dyns = [
        lib[GhcLinkableInfo].extra_ghc_linker_flags_dynamic
        for lib in extra_libraries
    ]
    extra_lib_info = ExtraLibraryInfo(
        extra_libs = dedupe_by_value(extra_libs),
        extra_lib_dyns = dedupe_by_value(extra_lib_dyns),
        as_deps = list(extra_libraries),  # NOTE: Should hold a *copy* of extra_libraries
    )
    return extra_lib_info

def get_packages_info(
        actions: AnalysisActions,
        label: Label,
        deps: list[Dependency],
        direct_extra_libs: list[Dependency],  # extra library dependency of this package
        direct_deps_link_info: list[HaskellLinkInfo],
        haskell_toolchain: HaskellToolchainInfo,
        linker_info: typing.Any,
        haskell_direct_deps_lib_infos: list[HaskellLibraryInfo],
        link_style: LinkStyle,
        specify_pkg_version: bool,
        enable_profiling: bool,
        use_empty_lib: bool,
        pkg_deps: ResolvedDynamicValue | None,
        for_deps: bool,
        is_worker_execute: bool,
        unit_direct_toolchain_libs: list[str] = []) -> PackagesInfo:
    # Collect library dependencies. Note that these don't need to be in a
    # particular order.
    libs = actions.tset(
        HaskellLibraryInfoTSet,
        children = [
            lib.prof_info[link_style] if enable_profiling else lib.info[link_style]
            for lib in direct_deps_link_info
        ],
    )

    hidden_args = [l for lib in libs.traverse() for l in lib.libs]
    exposed_package_args = cmd_args()

    if for_deps:
        get_db = lambda l: l.deps_db
    elif use_empty_lib:
        get_db = lambda l: l.empty_db
    else:
        get_db = lambda l: l.db

    local_packagedb_args = cmd_args()
    packagedb_args = cmd_args()
    packagedb_set = {}

    for lib in libs.traverse():
        packagedb_set[get_db(lib)] = None
        if not for_deps:
            hidden_args = cmd_args(hidden = [
                lib.interfaces.values(),
                lib.stub_dirs,
                lib.libs,
            ])
            exposed_package_args.add(hidden_args)

    extra_libs_args = cmd_args()
    extra_libraries = make_extra_libraries_tset(
        actions,
        extra_libraries = direct_extra_libs,
        haskell_libraries = direct_deps_link_info,
    )
    extra_lib_info = get_extra_lib_info(
        link_style,
        traverse_extra_libraries(extra_libraries),
    )
    link_infos = get_link_infos_from_extra_lib_info(actions, label, linker_info, link_style, extra_lib_info)
    for link_info in link_infos:
        for linkable in link_info.linkables:
            if isinstance(linkable, SharedLibLinkable):
                extra_libs_args.add(cmd_args(linkable.lib, format = "-L{}", parent = 1))
                extra_libs_args.add(cmd_args(get_libname(linkable), format = "-l{}"))
            else:
                fail("Unimplemented linkable: {}".format(linkable))

    if pkg_deps:
        toolchain_package_db = pkg_deps.providers[DynamicHaskellToolchainPackageDbInfo].toolchain_packages
    else:
        toolchain_package_db = {}

    if unit_direct_toolchain_libs:
        direct_toolchain_libs = unit_direct_toolchain_libs
    else:
        direct_toolchain_libs = [
            dep[HaskellToolchainLibrary].name
            for dep in deps
            if HaskellToolchainLibrary in dep
        ]

    transitive_toolchain_libs = transitive_toolchain_libraries(libs)
    toolchain_package_db = augment_toolchain_package_db(
        actions,
        toolchain_package_db,
        [dep[HaskellToolchainLibrary] for dep in deps if HaskellToolchainLibrary in dep] +
        transitive_toolchain_libs,
    )

    toolchain_libs = direct_toolchain_libs + [p.name for p in transitive_toolchain_libs]

    toolchain_package_db_tset = actions.tset(
        HaskellToolchainPackageDbTSet,
        children = [toolchain_package_db[name] for name in toolchain_libs if name in toolchain_package_db],
    )

    # These we need to add for all the packages/dependencies, i.e.
    # direct and transitive (e.g. `fbcode-common-hs-util-hs-array`)
    local_packagedb_args.add(packagedb_set.keys())

    packagedb_args.add(toolchain_package_db_tset.project_as_args("toolchain_package_db"))

    local_package_flag = "-package-id" if is_worker_execute else "-package"

    # Expose only the packages we depend on directly
    for lib in haskell_direct_deps_lib_infos:
        pkg_name = lib.name
        if (specify_pkg_version):
            pkg_name += "-{}".format(lib.version)

        exposed_package_args.add(local_package_flag, pkg_name)

    return PackagesInfo(
        exposed_package_args = exposed_package_args,
        local_packagedb_args = local_packagedb_args,
        packagedb_args = packagedb_args,
        extra_libs_args = extra_libs_args,
        transitive_deps = libs,
    )

# Arguments interpreted by `ghc_wrapper` or the worker.
# Since the worker receives arguments in gRPC requests, there is no executable at the head of the list.
# The worker does not need to invoke GHC as a subprocess, so `--ghc` is not needed.
def _common_compile_wrapper_args(
        ghc_wrapper: RunInfo,
        haskell_toolchain: HaskellToolchainInfo,
        pkgname: str,
        is_worker_execute: bool,
        artifact_suffix: str = "") -> cmd_args:
    args = cmd_args()

    if is_worker_execute:
        # We use the artifact suffix to produce different workers for each
        # combination of link_style and enable_profiling. The worker does not
        # support mixing requests with variations of these parameters.
        add_worker_args(haskell_toolchain, args, artifact_suffix)
    else:
        args.add(ghc_wrapper)
        args.add("--ghc", haskell_toolchain.compiler)

    args.add("--ghc-dir", haskell_toolchain.ghc_dir)

    return args

def _add_virtual_module_deps(
        package_deps: dict[str, dict[str, list[str]]],
        direct_deps: list[HaskellLibraryInfo]) -> dict[str, dict[str, list[str]]]:
    """Adds to each module's packages the direct dependencies that have
    virtual modules.

    GHC names no package for an import of a virtual module, such as
    GHC.Prim of ghc-prim before 9.12, as it has no interface to find. Which
    module imports one is not known, so every module gets the package, as
    Cabal gives every module all the dependencies.
    """
    virtual = [lib.name for lib in direct_deps if lib.virtual_modules]
    if not virtual:
        return package_deps
    return {
        modname: packages | {dep: [] for dep in virtual if dep not in packages}
        for modname, packages in package_deps.items()
    }

def _add_reexporting_deps(
        package_deps: dict[str, dict[str, list[str]]],
        direct_deps: list[HaskellLibraryInfo]) -> dict[str, dict[str, list[str]]]:
    """Adds to each module's packages the direct dependencies that re-export
    a module it imports.

    GHC names an imported module by the package that defines it, so a
    module that imports GHC.Types from ghc-prim, which re-exports it from
    ghc-internal, has only ghc-internal among its packages. Without
    ghc-prim's package db and -package flag GHC cannot find the name.
    """
    reexporters = {
        lib.name: {orig: None for orig in lib.reexported_modules.values()}
        for lib in direct_deps
        if lib.reexported_modules
    }
    if not reexporters:
        return package_deps

    result = {}
    for modname, packages in package_deps.items():
        added = {}
        for dep, origs in reexporters.items():
            if dep in packages:
                continue
            for pkgname, modules in packages.items():
                if [m for m in modules if "{}:{}".format(pkgname, m) in origs]:
                    added[dep] = []
                    break
        result[modname] = packages | added if added else packages
    return result

# This function is from prelude//cxx/preprocessor.bzl only with ctx.actions -> actions
def cxx_merge_cpreprocessors_actions(actions: AnalysisActions, own: list[CPreprocessor], xs: list[CPreprocessorInfo]) -> CPreprocessorInfo:
    kwargs = {"children": [x.set for x in xs]}
    if own:
        kwargs["value"] = own
    return CPreprocessorInfo(
        set = actions.tset(CPreprocessorTSet, **kwargs),
    )

def _common_compile_module_args(
        actions: AnalysisActions,
        *,
        arg: DynamicDoCompileOptions,
        incremental: bool,
        direct_deps_by_name: dict[str, DirectDep],
        pkg_deps: ResolvedDynamicValue | None) -> CommonCompileModuleArgs:
    is_worker_execute = arg.is_worker_execute
    unit_params = UnitParams(
        name = arg.pkgname,
        link_style = arg.link_style,
        enable_profiling = arg.enable_profiling,
        enable_haddock = arg.enable_haddock,
        main = arg.main,
        external_tool_paths = arg.external_tool_paths,
        artifact_suffix = get_artifact_suffix(arg.link_style, arg.enable_profiling),
        haskell_toolchain = arg.haskell_toolchain,
        compiler_flags = arg.compiler_flags,
        is_worker_execute = is_worker_execute,
        plugin_flags = plugin_flags_as_cmd_args(arg.plugin_params.unit),
    )

    non_haskell_sources = [
        src
        for (path, src) in srcs_to_pairs(arg.sources)
        if not is_haskell_src(path) and not is_haskell_boot(path)
    ]

    # These arguments are used in both modes and can be passed in an argsfile.
    args_for_file = cmd_args([], hidden = non_haskell_sources)
    if is_worker_execute:
        # In worker mode, unit plugin interface files are not included in oneshot_args_for_file
        # (which is skipped in worker mode), so we include their hidden inputs here.
        args_for_file.add(cmd_args([], hidden = arg.plugin_params.unit.hidden))

    # These arguments are only for oneshot mode, as opposed to the worker's make mode.
    oneshot_args_for_file = unit_ghc_args(actions, unit_params)

    # Also oneshot-specific, but either consumed by `ghc_wrapper` or impossible to be passed as a response file, like
    # RTS options.
    oneshot_wrapper_args = unit_buck2_args(actions, unit_params)

    # These arguments are not intended for GHC, but for either `ghc_wrapper` or the worker.
    command = _common_compile_wrapper_args(arg.ghc_wrapper, arg.haskell_toolchain, arg.pkgname, is_worker_execute, get_artifact_suffix(arg.link_style, arg.enable_profiling))

    if not is_worker_execute:
        oneshot_unit_args(arg, oneshot_wrapper_args, oneshot_args_for_file)

    # Add args from preprocess-able inputs.
    inherited_pre = cxx_inherited_preprocessor_infos(arg.deps)
    pre = cxx_merge_cpreprocessors_actions(actions, [], inherited_pre)
    pre_args = pre.set.project_as_args("args")
    args_for_file.add(cmd_args(pre_args, format = "-optP={}"))

    if arg.haskell_toolchain.packages:
        toolchain_package_db = pkg_deps.providers[DynamicHaskellToolchainPackageDbInfo].toolchain_packages
    else:
        toolchain_package_db = {}

    if is_worker_execute:
        package_env_args = cmd_args()
    else:
        (package_env_args, toolchain_package_db) = oneshot_package_env_args(
            actions,
            arg = arg,
            incremental = incremental,
            toolchain_package_db = toolchain_package_db,
        )

    # target-level dependencies. needed for non-incremental build.
    target_deps_args = cmd_args()

    if not is_worker_execute:
        oneshot_target_deps_args(target_deps_args, arg.toolchain_deps_by_name, direct_deps_by_name)

    # This file is passed as hidden dependencies for make-mode persistent worker
    # since unit params are loaded only once per unit, so the params are not passed
    # explicitly for each module build, but still need to trigger rebuilds when changed.
    common_args_file = actions.declare_output("common_shared.args")
    actions.write(
        common_args_file.as_output(),
        cmd_args(args_for_file, oneshot_args_for_file, oneshot_wrapper_args),
        allow_args = True,
    )

    return CommonCompileModuleArgs(
        pkgname = arg.pkgname,
        command = command,
        args_for_file = args_for_file,
        oneshot_args_for_file = oneshot_args_for_file,
        oneshot_wrapper_args = oneshot_wrapper_args,
        common_args_file = common_args_file,
        package_env_args = package_env_args,
        target_deps_args = target_deps_args,
        toolchain_package_db = toolchain_package_db,
        is_interp = arg.is_interp,
    )

# Arguments for `ghc_wrapper` or the worker needed in both modes.
def _shared_wrapper_args(
        tagged_dep_file: TaggedCommandLine | TaggedValue,
        module: HaskellModule,
        outputs: ArtifactOutputMap) -> cmd_args:
    args = cmd_args()
    args.add("--buck2-dep", tagged_dep_file)
    args.add("--abi-out", outputs.outputs[module.hash])
    return args

def _compile_module(
        actions: AnalysisActions,
        *,
        common_args: CommonCompileModuleArgs,
        link_style: LinkStyle,
        link_args: ArgLike,
        enable_profiling: bool,
        enable_th: bool,
        haskell_toolchain: HaskellToolchainInfo,
        label: Label,
        module_name: str,
        module: HaskellModule,
        module_tsets: DynamicCompileResultInfo,
        md_file: Artifact,
        graph_info: GraphInfo,
        outputs: ArtifactOutputMap,  #dict[Artifact, OutputArtifact],
        artifact_suffix: str,
        deps_by_name: DepsByNameInfo,
        aux_deps: None | list[Artifact],
        src_envs: None | dict[str, ArgLike],
        worker: None | WorkerInfo,
        allow_worker: bool,
        allow_cache_upload: bool,
        module_package_deps: ModulePackageDeps | None = None,
        plugin_params: PluginParams) -> CompiledModuleTSet:
    is_worker_execute = check_is_worker_execute(worker, allow_worker, haskell_toolchain.use_worker)

    abi_tag = actions.artifact_tag()
    packagedb_tag = actions.artifact_tag()

    if is_worker_execute:
        categorized_package_deps = categorize_package_deps(
            module_name = module_name,
            module_package_deps = module_package_deps,
            deps_by_name = deps_by_name,
        )
    else:
        categorized_package_deps = categorize_package_deps_oneshot(
            module_name = module_name,
            graph_info = graph_info,
            deps_by_name = deps_by_name,
        )

    toolchain_deps = categorized_package_deps.toolchain_deps
    hidden_toolchain_deps = []
    for p in toolchain_deps:
        pkg = common_args.toolchain_package_db.get(p)
        if pkg and pkg.value.path != None:
            hidden_toolchain_deps.append(pkg.value.path)

    # Transitive module dependencies from other packages.
    cross_package_modules = actions.tset(
        CompiledModuleTSet,
        children = categorized_package_deps.exposed_package_modules,
    )

    # Transitive module dependencies from the same package.
    this_package_modules = [
        module_tsets.modules[dep_name]
        for dep_name in graph_info.graph[module_name]
    ]

    dependency_modules = actions.tset(
        CompiledModuleTSet,
        children = [cross_package_modules] + this_package_modules,
    )

    tagged_dep_file = abi_tag.tag_artifacts(
        actions.declare_output("dep-{}_{}".format(module_name, artifact_suffix)).as_output(),
    )

    abi_hash_inputs = dependency_modules.project_as_args("abi")

    # ----------------------------------------------------------------------------------------------------

    # These arguments for `ghc_wrapper`/the worker can be passed in a response file.
    wrapper_args_for_file = _shared_wrapper_args(tagged_dep_file, module, outputs)
    if not haskell_toolchain.show_iface_abi_hash:
        wrapper_args_for_file.add("--abi-hash-from-show-iface")

    # These compiler arguments can be passed in a response file.
    compile_args_for_file = cmd_args(common_args.args_for_file, hidden = aux_deps or [])

    compile_cmd_args = cmd_args()

    compile_cmd_args.add(common_args.oneshot_wrapper_args)

    # For the make worker, options related to local package dependencies need to be omitted entirely, since it uses the
    # unit env instead of package DBs to load them.
    if is_worker_execute:
        (abi_hash_inputs, dep_files) = worker_compile_module_args(
            actions,
            common_args = common_args,
            module_name = module_name,
            module = module,
            outputs = outputs,
            md_file = md_file,
            artifact_suffix = artifact_suffix,
            abi_tag = abi_tag,
            abi_hash_inputs = abi_hash_inputs,
            wrapper_args_for_file = wrapper_args_for_file,
        )
    else:
        dep_files = oneshot_compile_module_args(
            actions,
            common_args = common_args,
            codegen = toolchain_codegen(haskell_toolchain),
            is_worker_execute = is_worker_execute,
            link_style = link_style,
            link_args = link_args,
            enable_th = enable_th,
            enable_profiling = enable_profiling,
            label = label,
            module_name = module_name,
            module = module,
            md_file = md_file,
            outputs = outputs,
            artifact_suffix = artifact_suffix,
            categorized_package_deps = categorized_package_deps,
            dependency_modules = dependency_modules,
            src_envs = src_envs,
            abi_tag = abi_tag,
            packagedb_tag = packagedb_tag,
            compile_args_for_file = compile_args_for_file,
            wrapper_args_for_file = wrapper_args_for_file,
        )

    # Add per-module plugin flags (from per_module_plugins).
    # These are module-specific flags that we add after the unit-level compiler_flags
    # in common_args.oneshot_args_for_file. In practice, this order should not make
    # much difference to compilation.
    module_plugin_flags = plugin_params_per_module_as_cmd_args(plugin_params, module_name)
    compile_args_for_file.add(module_plugin_flags)

    # Add per-module plugin tool paths as --bin-exe= args so only the modules
    # that use per_module_plugins depend on the corresponding tool executables.
    module_plugin_tool_paths = plugin_params.per_module_tool_paths.get(module_name)
    if module_plugin_tool_paths:
        for tool_run_info in module_plugin_tool_paths:
            wrapper_args_for_file.add(cmd_args(tool_run_info, format = "--bin-exe={}"))

    category_prefix = "haskell_compile_" + artifact_suffix.replace("-", "_")

    if not is_worker_execute:
        oneshot_module_argsfiles(actions, category_prefix, module_name, compile_args_for_file, wrapper_args_for_file, compile_cmd_args)
    else:
        # TODO: Is there a reason we can't use argfiles when using the worker?
        compile_cmd_args.add(wrapper_args_for_file)
        compile_cmd_args.add(compile_args_for_file)

    worker_args = {}
    uses_worker = worker != None and is_worker_execute
    if uses_worker:
        worker_args["exe"] = WorkerRunInfo(worker = worker)

    # See NOTE [the worker in action keys].
    worker_inputs = worker_key_inputs(worker) if uses_worker else []

    actions.run(
        cmd_args(
            common_args.command,
            compile_cmd_args,
            hidden = [
                abi_tag.tag_artifacts(dependency_modules.project_as_args("interfaces")),
                abi_hash_inputs,
            ] + hidden_toolchain_deps + worker_inputs,
        ),
        category = "haskell_compile_" + artifact_suffix.replace("-", "_"),
        identifier = module_name,
        dep_files = dep_files,
        allow_cache_upload = allow_cache_upload,
        allow_dep_file_cache_upload = allow_cache_upload and haskell_toolchain.use_remote_dep_file_cache,
        # See NOTE [worker and remote execution].
        local_only = uses_worker,
        **worker_args
    )

    module_tset = actions.tset(
        CompiledModuleTSet,
        value = CompiledModuleInfo(
            package = common_args.pkgname,
            name = module.name,
            abi = module.hash,
            interfaces = module.interfaces + module.extra_interfaces,
            hie_files = module.hie_files,
            # See the comment on this field in the definition of CompiledModuleInfo
            objects = [o for o in module.objects if not o.extension.endswith("-boot")],
            db_deps = categorized_package_deps.exposed_package_dbs,
        ),
        children = [cross_package_modules] + this_package_modules,
    )

    return module_tset

def _get_module_from_map(mapped_modules: dict[str, HaskellModule], module_name: str) -> HaskellModule:
    module = mapped_modules.get(module_name)
    if module == None:
        mapped_module_names = list(mapped_modules.keys())
        if len(mapped_module_names) > 32:
            truncated_list = mapped_module_names[:32]
            available_names = "{} (and {} more)".format(truncated_list, len(mapped_module_names) - 32)
        else:
            available_names = str(mapped_module_names)
        fail("Can't compile module `{}` as it's not in the module map. Available module names are: {}".format(module_name, available_names))
    return module

# Compile incrementally and fill module_tsets accordingly.
def _compile_incr(
        actions: AnalysisActions,
        # Note: `module_tsets` is always empty in practice, but this must
        # correspond to `DynamicCompileResultInfo.modules`.
        module_tsets: DynamicCompileResultInfo,
        arg: DynamicDoCompileOptions,
        common_args: CommonCompileModuleArgs,
        graph_info: GraphInfo,
        mapped_modules: dict[str, HaskellModule],
        th_modules: list[str],
        package_deps: dict[str, dict[str, list[str]]],  # `dict[modname, dict[pkgname, list[modname]]`
        direct_deps_by_name: dict[str, DirectDep],
        outputs: ArtifactOutputMap) -> None:
    deps_by_name = DepsByNameInfo(
        direct = direct_deps_by_name,
        toolchain = arg.toolchain_deps_by_name,
    )

    for module_name in post_order_traversal(graph_info.graph):
        module = _get_module_from_map(mapped_modules, module_name)
        module_tsets.modules[module_name] = _compile_module(
            actions,
            aux_deps = arg.sources_deps.get(module.source),
            src_envs = arg.srcs_envs.get(module.source),
            common_args = common_args,
            link_style = arg.link_style,
            link_args = arg.link_args,
            enable_profiling = arg.enable_profiling,
            enable_th = module_name in th_modules,
            haskell_toolchain = arg.haskell_toolchain,
            label = arg.label,
            module_name = module_name,
            module = module,
            module_tsets = module_tsets,
            graph_info = graph_info,
            outputs = outputs,
            md_file = arg.md_file,
            artifact_suffix = arg.artifact_suffix,
            deps_by_name = deps_by_name,
            worker = arg.worker,
            allow_worker = arg.allow_worker,
            allow_cache_upload = arg.allow_cache_upload,
            module_package_deps = ModulePackageDeps(packages = package_deps.get(module_name, {})),
            plugin_params = arg.plugin_params,
        )

def compile_args_for_non_incr(
        actions: AnalysisActions,
        label: Label,
        haskell_toolchain: HaskellToolchainInfo,
        linker_info: typing.Any,
        md_file: Artifact,
        compiler_flags: list[typing.Any],  # Arguments.
        main: str | None,
        deps: list[Dependency],
        direct_extra_libs: list[Dependency],
        sources: list[typing.Any],  # Source.
        external_tool_paths: list[RunInfo],
        link_style: LinkStyle,
        is_worker_execute: bool,
        link_args: ArgLike,
        enable_profiling: bool,
        direct_deps_link_info: list[HaskellLinkInfo],
        haskell_direct_deps_lib_infos: list[HaskellLibraryInfo],
        package_env_args: cmd_args,
        target_deps_args: cmd_args,
        link_group_libs: list[HaskellLinkGroupProvider],
        pkgname = None,
        suffix: str = "",
        plugin_flags: PluginFlags | None = None) -> cmd_args:
    args = cmd_args()
    args.add(haskell_toolchain.compiler_flags)

    # Plugin flags come before compiler_flags so that user-provided flags
    # appear later on the GHC command line.
    if plugin_flags != None:
        args.add(plugin_flags_as_cmd_args(plugin_flags))

    # Some rules pass in RTS (e.g. `+RTS ... -RTS`) options for GHC, which can't
    # be parsed when inside an argsfile.
    args.add(compiler_flags)

    # `extra-libraries` or other linker flags.
    args.add(link_args)

    codegen = toolchain_codegen(haskell_toolchain)
    if haskell_toolchain.has_interpreter and has_bytecode(codegen):
        args.add(bytecode_flags(haskell_toolchain))
        args.add("-fprefer-byte-code")

        # -fpackage-db-byte-code only needed for mercury-ghc 9.10
        if haskell_toolchain.package_db_byte_code and haskell_toolchain.compiler_major_version.startswith("9.10."):
            args.add("-fpackage-db-byte-code")
    args.add("-j")

    args.add("-no-link", "-i")

    args.add(package_env_args)
    args.add(target_deps_args)

    if enable_profiling:
        args.add("-prof")

    args.add(link_style_flags(codegen, link_style))

    add_dynamic_too_if_required(codegen, is_worker_execute, link_style, args)

    osuf, hisuf = object_extensions(codegen, link_style, enable_profiling)
    args.add("-osuf", osuf, "-hisuf", hisuf)

    if main != None:
        args.add(["-main-is", main])

    artifact_suffix = get_artifact_suffix(link_style, enable_profiling, suffix)

    for dir in ["o", "hi", "hie"]:
        args.add(
            "-{}dir".format(dir),
            cmd_args([cmd_args(md_file, ignore_artifacts = True, parent = 1), "mod-" + artifact_suffix], delimiter = "/"),
        )

    # Add -package-db and -package/-expose-package flags for each Haskell
    # library dependency.
    packages_info = get_packages_info(
        actions,
        label,
        deps,
        direct_extra_libs,
        direct_deps_link_info,
        haskell_toolchain,
        linker_info,
        haskell_direct_deps_lib_infos,
        LinkStyle("shared"),
        specify_pkg_version = False,
        enable_profiling = enable_profiling,
        use_empty_lib = False,
        for_deps = False,
        pkg_deps = None,
        is_worker_execute = is_worker_execute,
    )

    args.add(packages_info.exposed_package_args)

    # handle link group

    for lg in link_group_libs:
        args.add(cmd_args(lg.db, prepend = "-package-db"))
        args.add(cmd_args(lg.pkgname, prepend = "-package", hidden = [lg.lib]))

    # Add args from preprocess-able inputs.
    inherited_pre = cxx_inherited_preprocessor_infos(deps)
    pre = cxx_merge_cpreprocessors_actions(actions, [], inherited_pre)
    pre_args = pre.set.project_as_args("args")
    args.add(cmd_args(pre_args, format = "-optP={}"))

    args.add(cmd_args(
        external_tool_paths,
        format = "--bin-exe={}",
    ))

    if pkgname:
        args.add(["-this-unit-id", pkgname])

    for (path, src) in srcs_to_pairs(sources):
        # hs-boot files aren't expected to be an argument to compiler but does need
        # to be included in the directory of the associated src file
        if is_haskell_src(path):
            args.add(src)
        else:
            args.add(hidden = src)

    producing_indices = "-fwrite-ide-info" in compiler_flags

    return args

def _make_module_tsets_non_incr(
        actions: AnalysisActions,
        module: HaskellModule,
        graph_info: GraphInfo,
        toolchain_deps_by_name: dict[str, None],
        direct_deps_by_name: dict[str, DirectDep],
        name: str,
        pkgname: str) -> CompiledModuleTSet:
    categorized_package_deps = categorize_package_deps_oneshot(
        module_name = name,
        graph_info = graph_info,
        deps_by_name = DepsByNameInfo(
            direct = direct_deps_by_name,
            toolchain = toolchain_deps_by_name,
        ),
    )

    # Transitive module dependencies from other packages.
    cross_package_modules = actions.tset(
        CompiledModuleTSet,
        children = categorized_package_deps.exposed_package_modules,
    )

    module_tsets = actions.tset(
        CompiledModuleTSet,
        value = CompiledModuleInfo(
            name = name,
            package = pkgname,
            abi = module.hash,
            interfaces = module.interfaces + module.extra_interfaces,
            hie_files = module.hie_files,
            objects = [o for o in module.objects if not o.extension.endswith("-boot")],
            db_deps = categorized_package_deps.exposed_package_dbs,
        ),
        children = [cross_package_modules],
    )
    return module_tsets

# Compile in one step all the context's sources
def _compile_non_incr(
        actions: AnalysisActions,
        # Note: `module_tsets` is always empty in practice, but this must
        # correspond to `DynamicCompileResultInfo.modules`.
        module_tsets: DynamicCompileResultInfo,
        arg: DynamicDoCompileOptions,
        common_args: CommonCompileModuleArgs,
        graph_info: GraphInfo,
        mapped_modules: dict[str, HaskellModule],
        th_modules: list[str],
        package_deps: dict[str, dict[str, list[str]]],  # `dict[modname, dict[pkgname, list[modname]]`
        direct_deps_by_name: dict[str, DirectDep],
        outputs: ArtifactOutputMap) -> None:
    haskell_toolchain = arg.haskell_toolchain
    link_style = arg.link_style
    enable_profiling = arg.enable_profiling

    args = cmd_args(hidden = outputs.outputs.values())
    args.add("--ghc", haskell_toolchain.compiler)
    args.add(
        compile_args_for_non_incr(
            actions,
            arg.label,
            haskell_toolchain = haskell_toolchain,
            linker_info = arg.linker_info,
            md_file = arg.md_file,
            compiler_flags = arg.compiler_flags,
            main = arg.main,
            deps = arg.deps,
            direct_extra_libs = arg.direct_extra_libs,
            sources = arg.sources,
            external_tool_paths = arg.external_tool_paths,
            link_style = link_style,
            is_worker_execute = False,  # non-incr build is always non-worker.
            link_args = arg.link_args,
            direct_deps_link_info = arg.direct_deps_link_info,
            haskell_direct_deps_lib_infos = arg.haskell_direct_deps_lib_infos,
            enable_profiling = enable_profiling,
            package_env_args = common_args.package_env_args,
            target_deps_args = common_args.target_deps_args,
            link_group_libs = arg.link_group_libs,
            pkgname = arg.pkgname,
            plugin_flags = arg.plugin_params.unit,
        ),
    )

    artifact_suffix = get_artifact_suffix(link_style, enable_profiling)

    for module_name in post_order_traversal(graph_info.graph):
        module = _get_module_from_map(mapped_modules, module_name)
        module_tsets.modules[module_name] = _make_module_tsets_non_incr(
            actions,
            module = module,
            graph_info = graph_info,
            toolchain_deps_by_name = arg.toolchain_deps_by_name,
            direct_deps_by_name = direct_deps_by_name,
            name = module_name,
            pkgname = arg.pkgname,
        )
        for deps in module_tsets.modules[module_name].children:
            args.add(cmd_args(hidden = deps.project_as_args("interfaces")))

    category = "haskell_compile_" + artifact_suffix.replace("-", "_")

    actions.run(
        cmd_args(
            arg.ghc_wrapper,
            at_argfile(
                actions = actions,
                name = "{}.argsfile".format(category),
                args = args,
                allow_args = True,
            ),
        ),
        category = category,
        # FIXME(jadel): determine whether this is safe to upload to cache
        allow_cache_upload = False,
        # We can't use no_outputs_cleanup because GHC's recompilation checking
        # is based on file timestamps, and Buck doesn't maintain timestamps when
        # artifacts may come from RE.
        # TODO: enable this for GHC 9.4 which tracks file changes using hashes
        # not timestamps.
        # no_outputs_cleanup = True,
    )

def _dynamic_do_compile_impl(
        actions: AnalysisActions,
        incremental: bool,
        md_file: ArtifactValue,
        arg: DynamicDoCompileOptions,
        pkg_deps: ResolvedDynamicValue | None,
        outputs_dict: dict[Artifact, OutputArtifact],
        direct_deps_by_name: dict[str, DirectDep]) -> list[Provider]:
    common_args = _common_compile_module_args(
        actions,
        arg = arg,
        incremental = incremental,
        direct_deps_by_name = direct_deps_by_name,
        pkg_deps = pkg_deps,
    )

    # See `./tools/generate_target_metadata.py` for schema information.
    md = md_file.read_json()
    th_modules = md["th_modules"]
    module_map = md_module_mapping(md)
    module_graph, package_deps = md_dependencies(md, arg.pkgname)
    package_deps = _add_reexporting_deps(package_deps, arg.haskell_direct_deps_lib_infos)
    package_deps = _add_virtual_module_deps(package_deps, arg.haskell_direct_deps_lib_infos)

    mapped_modules = {module_map.get(k, k): v for k, v in arg.modules.items()}

    # NOTE: This function needs to be defined as internal function since the
    # free variables, module_graph and package_deps, are shared captured state
    # in the recursive function closure. Due to the limitation of Starlark,
    # if they are passed around as arguments alternatively like normal functional
    # programming language, then the performance gets very bad.
    def _create_graph_set(module_name: str) -> ModGraphTSet:
        if graph_set.get(module_name):
            return graph_set.get(module_name)
        else:
            deps = module_graph.get(module_name, [])
            children = []
            mod_pkg_deps = package_deps.get(module_name, {})
            for pkg in mod_pkg_deps.keys():
                pkg_key = "_" + pkg
                if graph_set.get(pkg_key):
                    pkg_tset = graph_set.get(pkg_key)
                else:
                    pkg_tset = actions.tset(ModGraphTSet, value = (pkg_key, {}), children = [])
                    graph_set[pkg_key] = pkg_tset
                children.append(pkg_tset)

            if deps:  # not leaf
                for dep in deps:
                    dep_tset = _create_graph_set(dep)
                    children.append(dep_tset)
            tset = actions.tset(ModGraphTSet, value = (module_name, mod_pkg_deps), children = children)
            graph_set[module_name] = tset
            return tset

    is_worker_execute = check_is_worker_execute(arg.worker, arg.allow_worker, arg.haskell_toolchain.use_worker)
    graph_set = {}
    if not is_worker_execute:
        for m in module_graph.keys():
            xs = _create_graph_set(m)

    module_tsets = DynamicCompileResultInfo(modules = {})
    outputs = ArtifactOutputMap(outputs = outputs_dict)
    if incremental:
        _compile_incr(
            actions,
            module_tsets,
            arg,
            common_args,
            GraphInfo(
                graph = module_graph,
                graph_set = graph_set,
            ),
            mapped_modules,
            th_modules,
            package_deps,
            direct_deps_by_name,
            outputs,
        )
    else:
        _compile_non_incr(
            actions,
            module_tsets,
            arg,
            common_args,
            GraphInfo(
                graph = module_graph,
                graph_set = graph_set,
            ),
            mapped_modules,
            th_modules,
            package_deps,
            direct_deps_by_name,
            outputs,
        )

    return [module_tsets]

_dynamic_do_compile = dynamic_actions(
    impl = _dynamic_do_compile_impl,
    attrs = {
        "incremental": dynattrs.value(bool),
        "md_file": dynattrs.artifact_value(),
        "arg": dynattrs.value(DynamicDoCompileOptions),
        "pkg_deps": dynattrs.option(dynattrs.dynamic_value()),
        "outputs_dict": dynattrs.dict(Artifact, dynattrs.output()),
        "direct_deps_by_name": dynattrs.dict(str, dynattrs.tuple(dynattrs.value(Artifact), dynattrs.dynamic_value())),
    },
)

# Compile all the context's sources.
def compile(
        ctx: AnalysisContext,
        link_style: LinkStyle,
        enable_profiling: bool,
        enable_haddock: bool,
        md_file: Artifact,
        pkgname: str,
        worker: WorkerInfo | None,
        incremental: bool,
        is_haskell_binary: bool,
        src_main: Artifact | None,
        plugin_params: PluginParams,
        is_interp: bool = False,
        extra_srcs: list = []) -> CompileResultInfo:
    artifact_suffix = get_artifact_suffix(link_style, enable_profiling)

    haskell_toolchain = ctx.attrs._haskell_toolchain[HaskellToolchainInfo]
    linker_info = get_cxx_toolchain_info(ctx).linker_info

    is_worker_execute = check_is_worker_execute(worker, ctx.attrs.allow_worker, haskell_toolchain.use_worker)

    modules = _modules_by_name(
        ctx,
        sources = ctx.attrs.srcs + extra_srcs,
        is_worker_execute = is_worker_execute,
        link_style = link_style,
        enable_profiling = enable_profiling,
        suffix = artifact_suffix,
        module_prefix = ctx.attrs.module_prefix,
        is_haskell_binary = is_haskell_binary,
        src_main = src_main,
        is_interp = is_interp,
    )

    interfaces = [interface for module in modules.values() for interface in module.interfaces]
    extra_interfaces = [interface for module in modules.values() for interface in module.extra_interfaces]
    objects = [object for module in modules.values() for object in module.objects]
    extra_objects = [object for module in modules.values() for object in module.extra_objects]
    hie_files = [hie_file for module in modules.values() for hie_file in module.hie_files]
    stub_dirs = [
        module.stub_dir
        for module in modules.values()
        if module.stub_dir != None
    ]
    # Every module, hs-boot ones too: the compile action writes the hash
    # of each.
    abi_hashes = [
        module.hash
        for module in modules.values()
        if module.hash != None
    ]

    # Collect library dependencies. Note that these don't need to be in a
    # particular order.
    toolchain_deps_by_name = {
        lib.name: None
        for lib in attr_deps_haskell_toolchain_libraries(ctx)
    }
    direct_deps_info = [
        lib.prof_info[link_style] if enable_profiling else lib.info[link_style]
        for lib in attr_deps_haskell_link_infos(ctx)
    ]

    haskell_direct_deps_lib_infos = attr_deps_haskell_lib_infos(
        ctx,
        LinkStyle("shared"),
        enable_profiling = False,
    )

    transitive_extra_libraries = make_extra_libraries_tset(
        ctx.actions,
        extra_libraries = ctx.attrs.extra_libraries,
        haskell_libraries = attr_deps_haskell_link_infos(ctx),
    )
    link_args = unpack_link_args(
        get_link_args_for_strategy(
            ctx.actions,
            ctx.label,
            get_cxx_toolchain_info(ctx).linker_info,
            [
                lib[MergedLinkInfo]
                for lib in traverse_extra_libraries(transitive_extra_libraries)
                if MergedLinkInfo in lib
            ],
            to_link_strategy(link_style),
            prefer_stripped = True,
            transformation_spec_context = None,
        ),
    )

    is_worker_execute = check_is_worker_execute(worker, ctx.attrs.allow_worker, haskell_toolchain.use_worker)

    dyn_module_tsets = ctx.actions.dynamic_output_new(_dynamic_do_compile(
        incremental = incremental,
        md_file = md_file,
        pkg_deps = haskell_toolchain.packages.dynamic if haskell_toolchain.packages else None,
        outputs_dict = {
            o: o.as_output()
            for o in interfaces + extra_interfaces + objects + extra_objects + hie_files + stub_dirs + abi_hashes
        },
        direct_deps_by_name = {
            info.value.name: (info.value.empty_db, info.value.dynamic[enable_profiling])
            for info in direct_deps_info
        },
        arg = DynamicDoCompileOptions(
            artifact_suffix = artifact_suffix,
            compiler_flags = ctx.attrs.compiler_flags,
            ghc_rts_flags = ctx.attrs.ghc_rts_flags,
            deps = attr_deps(ctx),
            direct_extra_libs = ctx.attrs.extra_libraries,
            direct_deps_info = direct_deps_info,
            # though this is redundant. for now let's pass them.
            direct_deps_link_info = attr_deps_haskell_link_infos(ctx),
            haskell_direct_deps_lib_infos = haskell_direct_deps_lib_infos,
            enable_haddock = enable_haddock,
            enable_profiling = enable_profiling,
            external_tool_paths = [tool[RunInfo] for tool in ctx.attrs.external_tools] + plugin_params.global_tool_paths,
            ghc_wrapper = ctx.attrs._ghc_wrapper[RunInfo],
            haskell_toolchain = haskell_toolchain,
            linker_info = linker_info,
            label = ctx.label,
            link_style = link_style,
            link_args = link_args,
            main = getattr(ctx.attrs, "main", None),
            md_file = md_file,
            modules = modules,
            pkgname = pkgname,
            sources = ctx.attrs.srcs,
            sources_deps = ctx.attrs.srcs_deps,
            srcs_envs = ctx.attrs.srcs_envs,
            toolchain_deps_by_name = toolchain_deps_by_name,
            worker = worker,
            allow_worker = ctx.attrs.allow_worker,
            is_worker_execute = is_worker_execute,
            allow_cache_upload = ctx.attrs.allow_cache_upload,
            link_group_libs = attr_deps_haskell_link_group_infos(ctx, link_style),
            is_interp = is_interp,
            plugin_params = plugin_params,
        ),
    ))

    stubs_dir = ctx.actions.declare_output("stubs-" + artifact_suffix, dir = True)

    # collect the stubs from all modules into the stubs_dir
    stub_copy_cmd = cmd_args([
        "bash",
        "-euc",
        """\
        mkdir -p \"$0\"
        cat $1 | while read stub; do
          find \"$stub\" -mindepth 1 -maxdepth 1 -exec cp -r -t \"$0\" '{}' ';'
        done
        """,
    ])
    stub_copy_cmd.add(stubs_dir.as_output())
    stub_copy_cmd.add(argfile(
        actions = ctx.actions,
        name = "haskell_stubs_" + artifact_suffix + ".argsfile",
        args = stub_dirs,
        allow_args = True,
    ))

    ctx.actions.run(
        stub_copy_cmd,
        category = "haskell_stubs",
        identifier = artifact_suffix,
        local_only = True,
        # FIXME(jadel): determine whether this is safe to upload to cache
        allow_cache_upload = False,
    )

    return CompileResultInfo(
        objects = objects,
        extra_objects = extra_objects,
        interfaces = interfaces,
        extra_interfaces = extra_interfaces,
        hashes = abi_hashes,
        stubs = stubs_dir,
        hie = hie_files,
        producing_indices = False,
        module_tsets = dyn_module_tsets,
    )
