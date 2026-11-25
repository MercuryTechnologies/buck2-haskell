"""Stock-GHC replacement for buck2-haskell's generate_target_metadata hook.

Mercury's patched GHC emits `-dep-json`; stock GHC 9.14 does not. This hook
derives the same metadata schema from what stock GHC does provide:

* `ghc -M -include-pkg-deps` makefile dependencies, scanned with controlled
  `-odir`/`-hidir` so object paths name real modules and home-module
  interfaces are distinguishable from package interfaces.
* `ghc-pkg dump --global` for the compiler's global package DB, which maps
  package interface paths back to the (possibly reexporting) packages the
  target requested.
Scope is a proof of concept: boot packages from the global DB only, no
first-party library dependencies or Template Haskell. Explicit TH/QuasiQuotes
flags and pragmas are rejected on a best-effort basis, without changing
language or warning settings. Import dependencies always come from GHC.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

HASKELL_EXTENSIONS = (".hs", ".lhs", ".hsc", ".chs", ".x", ".y")
HASKELL_BOOT_EXTENSIONS = (".hs-boot", ".lhs-boot")


class MetadataError(Exception):
    pass


@dataclass
class Package:
    name: str
    unit_id: str
    exposed: bool
    import_dirs: list[str]
    # Module names this package's own interfaces provide.
    modules: set[str] = field(default_factory=set)
    # Exposed name -> (defining unit id, defining module).
    exposed_modules: dict[str, tuple[str, str]] = field(default_factory=dict)


def main(argv: list[str] | None = None) -> None:
    args = parse_args(argv)
    try:
        metadata = obtain_target_metadata(args)
    except MetadataError as e:
        sys.exit(f"error: stock-GHC metadata: {e}")
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(metadata, f, sort_keys=True)


def parse_args(argv: list[str] | None) -> argparse.Namespace:
    # `@file` arguments contain one argument per line, as written by the rules.
    parser = argparse.ArgumentParser(description=__doc__, fromfile_prefix_chars="@")
    parser.add_argument("--ghc", required=True, type=Path)
    parser.add_argument("--ghc-pkg", required=True, type=Path)
    parser.add_argument("--ghc-arg", action="append", default=[])
    parser.add_argument("--source-prefix", required=True)
    parser.add_argument("--source", action="append", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--unit-args")
    parser.add_argument("--unit-buck-args")
    parser.add_argument("--use-ghc-args-file-at", required=True)
    parser.add_argument("--bin-exe", type=Path, action="append", default=[])
    parser.add_argument("--bin-path", type=Path, action="append", default=[])
    parser.add_argument("--per-module-flags")
    args = parser.parse_args(argv)
    if args.per_module_flags:
        parser.error("per-module plugin flags need a compiler with -dep-json")
    return args


def obtain_target_metadata(args: argparse.Namespace) -> dict:
    packages = read_global_packages(run_ghc_pkg(args.ghc_pkg))
    sources = [s for s in args.source if is_haskell_src(s) or is_haskell_boot(s)]
    reject_template_haskell(args.ghc_arg, sources)
    aux_paths = [str(p) for p in args.bin_path if p.is_dir()]
    aux_paths += [str(p.parent) for p in args.bin_exe]

    with tempfile.TemporaryDirectory() as scratch:
        odir = os.path.join(scratch, "o")
        hidir = os.path.join(scratch, "hi")
        makefile = os.path.join(scratch, "depends.make")
        ghc_args = (
            ["-M", "-include-pkg-deps", "-dep-makefile", makefile]
            + args.ghc_arg
            + ["-odir", odir, "-hidir", hidir]
            + sources
        )
        run_ghc(args.ghc, ghc_args, args.use_ghc_args_file_at, aux_paths)
        with open(makefile, encoding="utf-8") as f:
            deps = parse_makefile(f.read())

    metadata = translate_dependencies(
        deps,
        sources=sources,
        source_prefix=args.source_prefix,
        odir=odir,
        hidir=hidir,
        packages=packages,
        visible=visible_packages(args.ghc_arg, packages),
    )
    metadata.update(
        th_modules=[],
        build_plan=None,
        project_deps=None,
        toolchain_deps=None,
        cache=None,
        unit_args=args.unit_args,
        unit_buck_args=args.unit_buck_args,
        dep_units=None,
    )
    return metadata


def run_ghc_pkg(ghc_pkg: Path) -> str:
    cmd = [str(ghc_pkg), "dump", "--global", "--no-user-package-db", "--expand-pkgroot"]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise MetadataError(f"{' '.join(cmd)} failed:\n{res.stderr}")
    return res.stdout


def run_ghc(
    ghc: Path, ghc_args: list[str], args_file: str, aux_paths: list[str]
) -> None:
    """Run stock GHC's dependency scan without changing language semantics."""
    for arg in ghc_args:
        # The args file is read by GHC and by the compiler wrapper as
        # whitespace-separated words; keep both readings identical.
        if not arg or any(c.isspace() or c in "\"'\\" for c in arg):
            raise MetadataError(f"unsupported GHC argument for an args file: {arg!r}")
    with open(args_file, "w", encoding="utf-8") as f:
        f.writelines(arg + "\n" for arg in ghc_args)

    cmd = [str(ghc.absolute()), "@" + os.path.abspath(args_file)]
    env = dict(os.environ)
    env["PATH"] = os.pathsep.join([env.get("PATH", "")] + aux_paths)
    res = subprocess.run(cmd, env=env, capture_output=True, text=True)

    sys.stderr.write(res.stderr)
    sys.stderr.write(res.stdout)

    if res.returncode != 0:
        print(f"{cmd[0]} {cmd[1]}", file=sys.stderr)
        sys.exit(res.returncode)


def reject_template_haskell(ghc_args: list[str], sources: list[str]) -> None:
    # Deliberately not a Haskell/CPP parser: this may also reject inactive or
    # commented-out pragmas, and generated uses can still fail during compilation.
    extensions = {"TemplateHaskell", "TemplateHaskellQuotes", "QuasiQuotes"}
    flags = {"-X" + extension for extension in extensions}
    users = set()
    if flags.intersection(ghc_args):
        users.add("<command line>")
    for source in sources:
        for kind, body in re.findall(
            r"\{-#\s*(LANGUAGE|OPTIONS_GHC)\s+(.*?)#-\}",
            Path(source).read_text(),
            re.DOTALL,
        ):
            unsupported = extensions if kind == "LANGUAGE" else flags
            if unsupported.intersection(body.replace(",", " ").split()):
                users.add(source)
    if users:
        raise MetadataError(
            "Template Haskell/QuasiQuotes are unsupported by the stock-GHC/wasm toolchain; "
            f"enabled by: {', '.join(sorted(users))}"
        )


def parse_makefile(text: str) -> list[tuple[str, str]]:
    """Parse GHC's `-M` makefile into (target, dependency) pairs."""
    pairs = []
    for line in text.splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        words = split_make_words(line)
        if ":" not in words or words.count(":") != 1:
            raise MetadataError(f"unexpected makefile line: {line!r}")
        colon = words.index(":")
        targets, deps = words[:colon], words[colon + 1 :]
        if not targets or not deps:
            raise MetadataError(f"unexpected makefile line: {line!r}")
        pairs += [(t, d) for t in targets for d in deps]
    return pairs


def split_make_words(line: str) -> list[str]:
    # GHC escapes spaces in paths as `\ `.
    words, word, escaped = [], "", False
    for c in line:
        if escaped:
            word, escaped = word + c, False
        elif c == "\\":
            escaped = True
        elif c.isspace():
            if word:
                words.append(word)
            word = ""
        else:
            word += c
    if escaped:
        raise MetadataError(f"unexpected makefile line: {line!r}")
    return words + ([word] if word else [])


def translate_dependencies(
    deps: list[tuple[str, str]],
    *,
    sources: list[str],
    source_prefix: str,
    odir: str,
    hidir: str,
    packages: dict[str, Package],
    visible: list[Package],
) -> dict:
    source_by_path = {normalize(s): s for s in sources}
    module_sources: dict[str, str] = {}
    module_graph: dict[str, set[str]] = {}
    package_deps: dict[str, dict[str, set[str]]] = {}

    for target, dep in deps:
        modname = module_from_path(target, odir, "object")
        if modname is None:
            raise MetadataError(f"makefile target {target} is outside the scan's -odir")
        module_graph.setdefault(modname, set())
        dep_path = normalize(dep)
        if dep_path in source_by_path:
            source = source_by_path[dep_path]
            if is_haskell_boot(source) != modname.endswith("-boot"):
                raise MetadataError(f"{target} does not match source {source}")
            if module_sources.setdefault(modname, source) != source:
                raise MetadataError(f"module {modname} has several sources")
        elif (home := module_from_path(dep, hidir, "interface")) is not None:
            module_graph[modname].add(home)
        else:
            for pkg, exposed_name in resolve_package_interface(dep, packages, visible):
                package_deps.setdefault(modname, {}).setdefault(pkg, set()).add(
                    exposed_name
                )

    # GHC 9.10's `-M` writes no rule for a boot file itself (GHC 9.14 does):
    # a boot source it did not report is the `-boot` twin of the module built
    # from the same path without `-boot`, which depends on it, as GHC 9.14
    # says. The boot file's own imports go unreported with it, so it gets
    # none.
    for source in sources:
        if is_haskell_boot(source) and source not in module_sources.values():
            twin = source[: -len("-boot")]
            for modname, mod_source in list(module_sources.items()):
                if normalize(mod_source) == normalize(twin):
                    module_sources[modname + "-boot"] = source
                    module_graph.setdefault(modname + "-boot", set())
                    module_graph[modname].add(modname + "-boot")

    for modname, home_deps in module_graph.items():
        if modname not in module_sources:
            raise MetadataError(f"module {modname} has no source among --source")
        if missing := home_deps - module_sources.keys():
            raise MetadataError(
                f"module {modname} depends on unknown home modules {sorted(missing)}"
            )
    if missing := set(sources) - set(module_sources.values()):
        raise MetadataError(f"GHC reported no module for sources {sorted(missing)}")

    module_mapping = {}
    for modname, source in module_sources.items():
        stripped = (
            source[len(source_prefix) :] if source.startswith(source_prefix) else source
        )
        apparent = os.path.splitext(stripped.lstrip("/"))[0].replace("/", ".")
        apparent += "-boot" if modname.endswith("-boot") else ""
        if apparent != modname:
            module_mapping[apparent] = modname

    return {
        "exposed_modules": sorted(m for m in module_graph if not m.endswith("-boot")),
        "module_mapping": module_mapping,
        "module_graph": {m: sorted(d) for m, d in module_graph.items()},
        "package_deps": {
            m: {p: sorted(ms) for p, ms in by_pkg.items()}
            for m, by_pkg in package_deps.items()
        },
    }


def module_from_path(path: str, root: str, kind: str) -> str | None:
    """`<root>/A/B.o-boot` -> `A.B-boot`; None when `path` is not under `root`."""
    rel = os.path.relpath(normalize(path), normalize(root))
    if rel.startswith(os.pardir + os.sep) or rel == os.pardir:
        return None
    directory, base = os.path.split(rel)
    name, dot, suffix = base.partition(".")
    if not name or not dot:
        raise MetadataError(f"unexpected {kind} path {path}")
    modname = ".".join(directory.split(os.sep) + [name]) if directory else name
    return modname + "-boot" if suffix.endswith("-boot") else modname


def resolve_package_interface(
    path: str, packages: dict[str, Package], visible: list[Package]
) -> list[tuple[str, str]]:
    """Map a package `.hi` to the visible (package name, module name) pairs exposing it."""
    owner = None
    for pkg in packages.values():
        for import_dir in pkg.import_dirs:
            modname = module_from_path(path, import_dir, "package interface")
            if modname is not None and modname in pkg.modules:
                owner = (pkg.unit_id, modname)
                break
    if owner is None:
        raise MetadataError(
            f"dependency {path} is neither a --source, a home interface, nor an interface "
            "from the global package DB; only boot packages are supported (no first-party "
            "or other package DB dependencies)"
        )
    exposing = sorted(
        (pkg.name, exposed)
        for pkg in visible
        for exposed, origin in pkg.exposed_modules.items()
        if origin == owner
    )
    if not exposing:
        raise MetadataError(
            f"interface {path} ({owner[1]}) is not exposed by a requested package"
        )
    return exposing


def visible_packages(
    ghc_args: list[str], packages: dict[str, Package]
) -> list[Package]:
    """Global packages a module may import from, per GHC's package flags."""
    by_name = {p.name: p for p in packages.values()}
    hide_all = "-hide-all-packages" in ghc_args
    visible = {p.unit_id for p in packages.values() if p.exposed and not hide_all}
    for flag, value in zip(ghc_args, ghc_args[1:] + [""]):
        if flag in ("-package", "-expose-package") and value in by_name:
            visible.add(by_name[value].unit_id)
        elif flag == "-package-id" and value in packages:
            visible.add(value)
        elif flag == "-hide-package" and value in by_name:
            visible.discard(by_name[value].unit_id)
    return [packages[u] for u in sorted(visible)]


def read_global_packages(dump: str) -> dict[str, Package]:
    """Parse `ghc-pkg dump` output into packages keyed by unit id."""
    packages = {}
    for stanza in re.split(r"^---$", dump, flags=re.MULTILINE):
        fields = parse_stanza(stanza)
        if not fields:
            continue
        unit_id = fields["id"]
        pkg = Package(
            name=fields["name"],
            unit_id=unit_id,
            exposed=fields.get("exposed", "False") == "True",
            import_dirs=split_paths(fields.get("import-dirs", "")),
        )
        hidden = fields.get("hidden-modules", "").split()
        for exposed, origin in parse_modules(
            fields.get("exposed-modules", "")
        ) + parse_modules(fields.get("reexported-modules", "")):
            if origin is None:
                pkg.modules.add(exposed)
                origin = (unit_id, exposed)
            pkg.exposed_modules[exposed] = origin
        pkg.modules.update(hidden)
        packages[unit_id] = pkg
    return packages


def parse_stanza(stanza: str) -> dict[str, str]:
    fields: dict[str, str] = {}
    key = None
    for line in stanza.splitlines():
        if line[:1].isspace() and key is not None:
            fields[key] += "\n" + line.strip()
        elif line.strip():
            key, sep, value = line.partition(":")
            if not sep:
                raise MetadataError(f"unexpected ghc-pkg dump line: {line!r}")
            fields[key] = value.strip()
    return fields


def parse_modules(value: str) -> list[tuple[str, tuple[str, str] | None]]:
    """Parse `A B, C from unit:D` into [(A, None), (B, None), (C, (unit, D))]."""
    words = value.replace(",", " ").split()
    modules = []
    i = 0
    while i < len(words):
        if i + 2 < len(words) and words[i + 1] == "from":
            unit, sep, origin = words[i + 2].rpartition(":")
            if not sep:
                raise MetadataError(
                    f"unexpected reexport: {' '.join(words[i : i + 3])}"
                )
            modules.append((words[i], (unit, origin)))
            i += 3
        else:
            modules.append((words[i], None))
            i += 1
    return modules


def split_paths(value: str) -> list[str]:
    if '"' in value:
        raise MetadataError(f"quoted package paths are unsupported: {value}")
    return value.split()


def normalize(path: str) -> str:
    return os.path.normpath(os.path.abspath(path))


def is_haskell_src(path: str) -> bool:
    return os.path.splitext(path)[1] in HASKELL_EXTENSIONS


def is_haskell_boot(path: str) -> bool:
    return os.path.splitext(path)[1] in HASKELL_BOOT_EXTENSIONS


if __name__ == "__main__":
    main()
