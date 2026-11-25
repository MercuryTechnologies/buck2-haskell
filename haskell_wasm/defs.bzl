"""Opt-in stock-GHC/wasm compatibility for boot-package-only Haskell binaries."""

load("@prelude//cfg/modifier:name.bzl", "cfg_name")
load(
    "@buck2-haskell//:toolchain.bzl",
    "DynamicHaskellToolchainPackageDbInfo",
    "HaskellPlatformInfo",
    "HaskellToolchainInfo",
    "HaskellToolchainPackagesInfo",
)

def wasm_binary_attrs(kwargs):
    """Override only the wasm configuration, preserving native rule defaults."""
    overrides = {
        "incremental": (True, True),
        "link_style": ("static", None),
        "_worker": (None, "toolchains//:persistent_worker"),
    }
    for key, (wasm, default) in overrides.items():
        kwargs[key] = select({
            "prelude//cpu:wasm32": wasm,
            "DEFAULT": kwargs.get(key, default),
        })
    return kwargs

# buildifier: disable=unused-variable
def _boot_packages_impl(
        # starlark-lint-disable unused-argument
        actions: AnalysisActions) -> list[Provider]:  # @unused
    # Missing entries resolve through this compiler's global package DB. Never
    # mix in the native Nix/Hackage package set.
    return [DynamicHaskellToolchainPackageDbInfo(toolchain_packages = {})]

_boot_packages = dynamic_actions(impl = _boot_packages_impl, attrs = {})

def _wasm_haskell_toolchain_impl(ctx):
    ghc = ctx.attrs.compiler[RunInfo]
    ghc_dir = ctx.actions.declare_output("ghc_dir")
    ctx.actions.run(
        cmd_args("bash", "-ec", '$1 --print-libdir > "$2"', "--", ghc, ghc_dir.as_output()),
        category = "ghc_dir_info",
        local_only = True,
        allow_cache_upload = False,
    )
    return [
        DefaultInfo(),
        HaskellPlatformInfo(name = "wasm32-wasi"),
        HaskellToolchainInfo(
            compiler = ghc,
            linker = ghc,
            packager = ctx.attrs.packager[RunInfo],
            haddock = ctx.attrs.haddock[RunInfo],
            ghc_dir = ghc_dir,
            compiler_major_version = ctx.attrs.compiler_major_version,
            compiler_flags = ["-fwrite-ide-info"],
            linker_flags = [],
            packages = HaskellToolchainPackagesInfo(dynamic = ctx.actions.dynamic_output_new(_boot_packages())),
            use_worker = False,
            codegen = "wasm",
            # A stock GHC: see the capabilities in toolchain.bzl.
            dep_json = False,
            show_iface_abi_hash = False,
            package_db_byte_code = False,
        ),
    ]

wasm_haskell_toolchain = rule(
    impl = _wasm_haskell_toolchain_impl,
    attrs = {
        "compiler": attrs.exec_dep(default = "toolchains//:ghc_wasm"),
        # The bindist's `--numeric-version`, which the rules put in library names.
        "compiler_major_version": attrs.string(),
        "packager": attrs.exec_dep(default = "toolchains//:ghc_wasm[wasm32-wasi-ghc-pkg]"),
        "haddock": attrs.exec_dep(default = "toolchains//:ghc_wasm[wasm32-wasi-haddock]"),
    },
    is_toolchain_rule = True,
)

def _wasm_binary_impl(ctx):
    binary = ctx.attrs.binary[DefaultInfo].default_outputs[0]
    wasm = ctx.actions.copy_file(ctx.attrs.out, binary)
    return [
        DefaultInfo(default_output = wasm),
        RunInfo(args = cmd_args(ctx.attrs._wasmtime[RunInfo], wasm)),
    ]

wasm_binary = rule(
    impl = _wasm_binary_impl,
    attrs = {
        "binary": attrs.transition_dep(cfg = "@buck2-haskell//haskell_wasm:transition_to_wasm32"),
        "out": attrs.string(),
        "_wasmtime": attrs.exec_dep(default = "toolchains//:wasmtime"),
    },
)

def _transition_to_wasm32_impl(ctx: AnalysisContext) -> list[Provider]:
    cpu = ctx.attrs.cpu_wasm32[ConstraintValueInfo]
    os = ctx.attrs.os_none[ConstraintValueInfo]

    def impl(platform: PlatformInfo) -> PlatformInfo:
        constraints = dict(platform.configuration.constraints)
        constraints[cpu.setting.label] = cpu
        constraints[os.setting.label] = os
        cfg = ConfigurationInfo(constraints = constraints, values = platform.configuration.values)
        return PlatformInfo(label = cfg_name(cfg), configuration = cfg)

    return [DefaultInfo(), TransitionInfo(impl = impl)]

# The wasm32 CPU and no OS, keeping every other constraint of the platform.
transition_to_wasm32 = rule(
    impl = _transition_to_wasm32_impl,
    attrs = {
        "cpu_wasm32": attrs.default_only(attrs.dep(default = "prelude//cpu/constraints:wasm32")),
        "os_none": attrs.default_only(attrs.dep(default = "prelude//os/constraints:none")),
    },
    is_configuration_rule = True,
)
