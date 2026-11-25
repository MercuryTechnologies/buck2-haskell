"""Tests for the deliberately narrow stock-GHC flag translation."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from haskell_wasm import compiler
from haskell_wasm.compiler import compiler_args


class CompilerArgsTest(unittest.TestCase):
    def test_filters_only_the_known_mercury_flag(self) -> None:
        self.assertEqual(
            compiler_args(
                [
                    "-fpackage-db-byte-code",
                    "-dynamic-too",
                    "-fobject-determinism",
                    "Main.hs",
                ]
            ),
            ["-dynamic-too", "-fobject-determinism", "Main.hs"],
        )

    def test_response_files_preserve_quoting_and_argument_order(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            response = Path(directory) / "args"
            response.write_text('-fpackage-db-byte-code\n-o\n"a path/output.wasm"\n')
            self.assertEqual(
                compiler_args(["Main.hs", f"@{response}", "-O2"]),
                ["Main.hs", "-o", "a path/output.wasm", "-O2"],
            )

    def test_unknown_flags_are_not_silently_dropped(self) -> None:
        self.assertEqual(compiler_args(["-unknown-ghc-flag"]), ["-unknown-ghc-flag"])

    def test_abi_hash_output_matches_mercury_format(self) -> None:
        abi = "0123456789abcdef0123456789abcdef"
        self.assertEqual(
            compiler.abi_hash_output(
                f"interface Foo\n  ABI hash: {abi}\n  export-list hash: {'0' * 32}\n"
            ),
            abi + "\n\n",
        )

    def test_missing_malformed_or_ambiguous_abi_hash_fails(self) -> None:
        for text in ["", "ABI hash: not-a-hash", ("ABI hash: " + "0" * 32 + "\n") * 2]:
            with (
                self.subTest(text=text),
                self.assertRaisesRegex(ValueError, "exactly one ABI hash"),
            ):
                compiler.abi_hash_output(text)

    def test_unsupported_modes_fail_before_invoking_ghc(self) -> None:
        for flag in [
            "--interactive",
            "-dynamic",
            "-shared",
            "-prof",
            "-fplugin=Plugin",
        ]:
            with self.subTest(flag=flag):
                result = subprocess.run(
                    [sys.executable, compiler.__file__, "--ghc", "/must/not/run", flag],
                    capture_output=True,
                    text=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("stock-GHC/wasm", result.stderr)


class CompilerIntegrationTest(unittest.TestCase):
    def compile_fixture(self, ghc: str, directory: Path) -> Path:
        source = directory / "Main.hs"
        source.write_text(
            'module Main where\nmain :: IO ()\nmain = putStrLn "Puhoy there!"\n'
        )
        interface = directory / "Main.hi"
        subprocess.run(
            [
                ghc,
                "-c",
                str(source),
                "-o",
                str(directory / "Main.o"),
                "-ohi",
                str(interface),
            ],
            check=True,
            capture_output=True,
        )
        return interface

    def wrapper(self, ghc: str, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, compiler.__file__, "--ghc", ghc, *args],
            capture_output=True,
        )

    @unittest.skipUnless(
        os.environ.get("NATIVE_GHC"), "set NATIVE_GHC to compare Mercury output"
    )
    def test_matches_native_abi_output_byte_for_byte(self) -> None:
        ghc = str(Path(os.environ["NATIVE_GHC"]).resolve())
        with tempfile.TemporaryDirectory() as directory:
            interface = self.compile_fixture(ghc, Path(directory))
            expected = subprocess.check_output(
                [ghc, "-v0", "-package-env=-", "--show-iface-abi-hash", str(interface)]
            )
            result = self.wrapper(
                ghc, "-v0", "-package-env=-", "--show-iface-abi-hash", str(interface)
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, expected)

    @unittest.skipUnless(
        os.environ.get("WASM_GHC"), "set WASM_GHC to run compiler tests"
    )
    def test_wasm_abi_hash_and_extensionless_link_output(self) -> None:
        ghc = str(Path(os.environ["WASM_GHC"]).resolve())
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            interface = self.compile_fixture(ghc, root)
            result = self.wrapper(
                ghc, "-v0", "-package-env=-", "--show-iface-abi-hash", str(interface)
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertRegex(result.stdout, rb"^[0-9a-f]{32}\n\n$")
            output = root / "puhoy"
            result = self.wrapper(ghc, str(root / "Main.o"), "-o", str(output))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(output.read_bytes()[:4], b"\x00asm")
            self.assertFalse((root / "puhoy.wasm").exists())
            missing = self.wrapper(
                ghc, "--show-iface-abi-hash", str(root / "missing.hi")
            )
            self.assertNotEqual(missing.returncode, 0)
            self.assertEqual(missing.stdout, b"")


if __name__ == "__main__":
    unittest.main()
