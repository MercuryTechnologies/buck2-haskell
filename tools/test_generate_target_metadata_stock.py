"""Tests for the stock-GHC metadata hook.

Compiler integration tests run when WASM_GHC and WASM_GHC_PKG name the
stock wasm32-wasi-ghc and its matching ghc-pkg.
"""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest

from tools import generate_target_metadata_stock as metadata
from tools.generate_target_metadata_stock import MetadataError

DUMP = """\
name: ghc-internal
id: ghc-internal-1-x
exposed: False
exposed-modules:
    GHC.Internal.Types GHC.Internal.Base
import-dirs: /lib/ghc-internal
---
name: ghc-prim
id: ghc-prim-1-y
exposed: True
exposed-modules:
    GHC.Prim.Local, GHC.Types from ghc-internal-1-x:GHC.Internal.Types,
    GHC.Base from ghc-internal-1-x:GHC.Internal.Base
hidden-modules: Dummy
import-dirs: /lib/ghc-prim
---
name: base
id: base-1-z
exposed: True
description:
    Includes "Prelude".

exposed-modules:
    Data.List Prelude
reexported-modules: GHC.Base from ghc-internal-1-x:GHC.Internal.Base
import-dirs: /lib/../lib/base
"""


def translate(
    deps, sources, packages=None, ghc_args=("-hide-all-packages", "-package", "base")
):
    packages = packages or metadata.read_global_packages(DUMP)
    return metadata.translate_dependencies(
        deps,
        sources=sources,
        source_prefix="pkg",
        odir="/scan/o",
        hidir="/scan/hi",
        packages=packages,
        visible=metadata.visible_packages(list(ghc_args), packages),
    )


class PackageDbTest(unittest.TestCase):
    def test_reads_own_and_reexported_modules(self) -> None:
        packages = metadata.read_global_packages(DUMP)
        prim = packages["ghc-prim-1-y"]
        self.assertEqual(prim.modules, {"GHC.Prim.Local", "Dummy"})
        self.assertEqual(
            prim.exposed_modules["GHC.Types"],
            ("ghc-internal-1-x", "GHC.Internal.Types"),
        )
        self.assertEqual(
            packages["base-1-z"].exposed_modules["GHC.Base"],
            ("ghc-internal-1-x", "GHC.Internal.Base"),
        )
        self.assertEqual(packages["base-1-z"].import_dirs, ["/lib/../lib/base"])

    def test_visible_packages_follow_package_flags(self) -> None:
        packages = metadata.read_global_packages(DUMP)

        def names(args: list[str]) -> list[str]:
            return [p.name for p in metadata.visible_packages(args, packages)]

        self.assertEqual(names(["-hide-all-packages", "-package", "base"]), ["base"])
        self.assertEqual(
            names(["-hide-all-packages", "-package-id", "ghc-prim-1-y"]), ["ghc-prim"]
        )
        self.assertEqual(names(["-hide-package", "base"]), ["ghc-prim"])
        self.assertEqual(names([]), ["base", "ghc-prim"])


class TranslateTest(unittest.TestCase):
    def test_modules_boot_files_mapping_and_package_deps(self) -> None:
        deps = [
            ("/scan/o/Main.o", "pkg/app/Run.hs"),
            ("/scan/o/Main.o", "/scan/hi/Foo/A.hi"),
            ("/scan/o/Main.o", "/lib/base/Prelude.hi"),
            ("/scan/o/Foo/A.o", "pkg/Foo/A.hs"),
            ("/scan/o/Foo/A.o", "/scan/hi/Foo/B.hi-boot"),
            ("/scan/o/Foo/A.o", "/lib/ghc-internal/GHC/Internal/Base.hi"),
            ("/scan/o/Foo/B.o-boot", "pkg/Foo/B.hs-boot"),
            ("/scan/o/Foo/B.o", "pkg/Foo/B.hs"),
            ("/scan/o/Foo/B.o", "/scan/hi/Foo/B.hi-boot"),
            ("/scan/o/Foo/B.o", "/scan/hi/Foo/A.hi"),
        ]
        sources = [
            "pkg/app/Run.hs",
            "pkg/Foo/A.hs",
            "pkg/Foo/B.hs",
            "pkg/Foo/B.hs-boot",
        ]
        result = translate(deps, sources)
        self.assertEqual(result["exposed_modules"], ["Foo.A", "Foo.B", "Main"])
        self.assertEqual(result["module_mapping"], {"app.Run": "Main"})
        self.assertEqual(
            result["module_graph"],
            {
                "Main": ["Foo.A"],
                "Foo.A": ["Foo.B-boot"],
                "Foo.B-boot": [],
                "Foo.B": ["Foo.A", "Foo.B-boot"],
            },
        )
        self.assertEqual(
            result["package_deps"],
            {"Main": {"base": ["Prelude"]}, "Foo.A": {"base": ["GHC.Base"]}},
        )

    def test_reexport_reports_every_requested_exposing_package(self) -> None:
        deps = [
            ("/scan/o/A.o", "pkg/A.hs"),
            ("/scan/o/A.o", "/lib/ghc-internal/GHC/Internal/Base.hi"),
        ]
        result = translate(
            deps,
            ["pkg/A.hs"],
            ghc_args=["-hide-all-packages", "-package", "base", "-package", "ghc-prim"],
        )
        self.assertEqual(
            result["package_deps"],
            {"A": {"base": ["GHC.Base"], "ghc-prim": ["GHC.Base"]}},
        )

    def test_failures(self) -> None:
        a = ("/scan/o/A.o", "pkg/A.hs")
        cases = {
            "unknown interface": ([a, ("/scan/o/A.o", "/other/db/X.hi")], ["pkg/A.hs"]),
            "hidden module": (
                [a, ("/scan/o/A.o", "/lib/ghc-prim/Dummy.hi")],
                ["pkg/A.hs"],
            ),
            "not requested": (
                [a, ("/scan/o/A.o", "/lib/ghc-prim/GHC/Prim/Local.hi")],
                ["pkg/A.hs"],
            ),
            "unknown home module": (
                [a, ("/scan/o/A.o", "/scan/hi/B.hi")],
                ["pkg/A.hs"],
            ),
            "source not scanned": ([a], ["pkg/A.hs", "pkg/B.hs"]),
            "target outside odir": ([("/elsewhere/A.o", "pkg/A.hs")], ["pkg/A.hs"]),
            "boot mismatch": ([("/scan/o/A.o", "pkg/A.hs-boot")], ["pkg/A.hs-boot"]),
            "several sources": (
                [a, ("/scan/o/A.o", "pkg/B.hs")],
                ["pkg/A.hs", "pkg/B.hs"],
            ),
        }
        for name, (deps, sources) in cases.items():
            with self.subTest(name), self.assertRaises(MetadataError):
                translate(deps, sources)

    def test_makefile_parsing(self) -> None:
        text = "# DO NOT DELETE\nA.o : A.hs\nB\\ C.o : B\\ C.hs\n\n# end\n"
        self.assertEqual(
            metadata.parse_makefile(text), [("A.o", "A.hs"), ("B C.o", "B C.hs")]
        )
        with self.assertRaises(MetadataError):
            metadata.parse_makefile("A.o A.hs\n")


GHC = (
    str(Path(os.environ["WASM_GHC"]).resolve()) if os.environ.get("WASM_GHC") else None
)
GHC_PKG = (
    str(Path(os.environ["WASM_GHC_PKG"]).resolve())
    if os.environ.get("WASM_GHC_PKG")
    else None
)


@unittest.skipUnless(
    GHC and GHC_PKG, "set WASM_GHC and WASM_GHC_PKG to run compiler tests"
)
class CompilerIntegrationTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, path: str, text: str) -> str:
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(textwrap.dedent(text))
        return path

    def run_metadata(
        self, sources: list[str], packages=("base",), extra_args=()
    ) -> subprocess.CompletedProcess:
        # Mirrors the unit arguments buck2-haskell passes for a static binary.
        ghc_args = [
            "-no-link",
            "-i",
            "-j",
            "-hide-all-packages",
            "-fwrite-ide-info",
            "-package-env=-",
            "-Werror",
            "-this-unit-id",
            "pkg",
            "-dynamic-too",
            "-fbyte-code-and-object-code",
            "-osuf",
            "o",
            "-hisuf",
            "hi",
            "-odir",
            "out/mod",
            "-hidir",
            "out/mod",
        ]
        for pkg in packages:
            ghc_args += ["-package", pkg]
        ghc_args += ["-fprefer-byte-code", *extra_args]
        lines = [
            "--ghc",
            GHC,
            "--ghc-pkg",
            GHC_PKG,
            "--source-prefix",
            "pkg",
            "--output",
            "md.json",
            "--use-ghc-args-file-at",
            "ghc-args",
            "--unit-args",
            "unit.args",
        ]
        lines += [f"--ghc-arg={arg}" for arg in ghc_args] + [
            f"--source={s}" for s in sources
        ]
        (self.root / "md.args").write_text("\n".join(lines) + "\n")
        return subprocess.run(
            [sys.executable, metadata.__file__, "@md.args"],
            cwd=self.root,
            capture_output=True,
            text=True,
        )

    def metadata_for(self, *args, **kwargs) -> dict:
        res = self.run_metadata(*args, **kwargs)
        self.assertEqual(res.returncode, 0, res.stderr)
        return json.loads((self.root / "md.json").read_text())

    def test_multiple_modules_boot_files_and_boot_packages(self) -> None:
        sources = [
            self.write(
                "pkg/app/Run.hs",
                """\
                module Main (main) where
                import Foo.A (a)
                main :: IO ()
                main = print a
                """,
            ),
            self.write(
                "pkg/Foo/A.hs",
                """\
                {-# LANGUAGE CPP #-}
                module Foo.A (a) where
                import {-# SOURCE #-} Foo.B (b)
                import qualified Data.Map as Map
                #if 1
                import Data.List (sort)
                #endif
                a :: Int
                a = b + Map.size (Map.fromList [(1 :: Int, ())]) + length (sort "ba")
                """,
            ),
            self.write(
                "pkg/Foo/B.hs",
                """\
                {-# LANGUAGE GeneralizedNewtypeDeriving, DerivingVia, Unsafe #-}
                {-# OPTIONS_GHC -Werror #-}
                module Foo.B (b) where
                import Foo.A ()
                import GHC.Types (Int)
                b :: Int
                b = 1
                """,
            ),
            self.write("pkg/Foo/B.hs-boot", "module Foo.B where\nb :: Int\n"),
            "pkg/include/ignored.h",
        ]
        md = self.metadata_for(sources, packages=("base", "containers", "ghc-prim"))
        self.assertEqual(md["exposed_modules"], ["Foo.A", "Foo.B", "Main"])
        self.assertEqual(md["th_modules"], [])
        self.assertEqual(md["module_mapping"], {"app.Run": "Main"})
        self.assertEqual(
            md["module_graph"],
            {
                "Main": ["Foo.A"],
                "Foo.A": ["Foo.B-boot"],
                "Foo.B": ["Foo.A", "Foo.B-boot"],
                "Foo.B-boot": [],
            },
        )
        self.assertEqual(md["package_deps"]["Main"], {"base": ["Prelude"]})
        self.assertEqual(
            md["package_deps"]["Foo.A"],
            {"base": ["Data.List", "Prelude"], "containers": ["Data.Map"]},
        )
        # GHC.Types is defined in ghc-internal and reexported by ghc-prim.
        self.assertEqual(
            md["package_deps"]["Foo.B"],
            {"base": ["Prelude"], "ghc-prim": ["GHC.Types"]},
        )
        self.assertEqual(md["unit_args"], "unit.args")
        self.assertNotIn("-XSafe", (self.root / "ghc-args").read_text().split())
        self.assertNotIn("-Wwarn", (self.root / "ghc-args").read_text().split())

    def test_rejects_template_haskell(self) -> None:
        plain = self.write("pkg/Plain.hs", "module Plain where\n")
        cases = {
            "LANGUAGE": "{-# LANGUAGE TemplateHaskell #-}\nmodule T where\n",
            "OPTIONS_GHC": "{-# OPTIONS_GHC -XTemplateHaskell #-}\nmodule T where\n",
            "CPP": "{-# LANGUAGE CPP #-}\n#if 1\n{-# LANGUAGE TemplateHaskell #-}\n#endif\nmodule T where\n",
            "QuasiQuotes": "{-# LANGUAGE QuasiQuotes #-}\nmodule T where\n",
            "TemplateHaskellQuotes": "{-# LANGUAGE TemplateHaskellQuotes #-}\nmodule T where\n",
        }
        for name, text in cases.items():
            with self.subTest(name):
                res = self.run_metadata([plain, self.write("pkg/T.hs", text)])
                self.assertNotEqual(res.returncode, 0)
                self.assertIn(
                    "Template Haskell/QuasiQuotes are unsupported", res.stderr
                )
                self.assertIn("enabled by: pkg/T.hs", res.stderr)
        with self.subTest("command line"):
            res = self.run_metadata([plain], extra_args=["-XTemplateHaskell"])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("enabled by: <command line>", res.stderr)

    def test_rejects_package_db_dependencies(self) -> None:
        self.write("ext/imp/Ext/Mod.hi", "")
        (self.root / "ext/ext.conf").write_text(
            "name: extpkg\nversion: 1.0\nid: extpkg-1.0\nkey: extpkg-1.0\nexposed: True\n"
            f"exposed-modules: Ext.Mod\nimport-dirs: {self.root}/ext/imp\n"
        )
        for cmd in (
            ["init", "ext/db"],
            ["register", "--package-db", "ext/db", "--force", "ext/ext.conf"],
        ):
            subprocess.run(
                [GHC_PKG, *cmd], cwd=self.root, check=True, capture_output=True
            )
        source = self.write("pkg/U.hs", "module U where\nimport Ext.Mod ()\n")
        res = self.run_metadata(
            [source], packages=("base", "extpkg"), extra_args=["-package-db", "ext/db"]
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("ext/imp/Ext/Mod.hi is neither a --source", res.stderr)
        self.assertFalse((self.root / "md.json").exists())

    def test_ghc_errors_fail(self) -> None:
        source = self.write("pkg/U.hs", "module U where\nimport Does.Not.Exist ()\n")
        res = self.run_metadata([source])
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("Does.Not.Exist", res.stderr)


if __name__ == "__main__":
    unittest.main()
