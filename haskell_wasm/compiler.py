"""Stock-GHC/wasm compatibility shim; never used by the native toolchain."""

import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

# buck2-haskell assumes Mercury's patched GHC even when no TH is requested.
MERCURY_ONLY_FLAGS = frozenset({"-fpackage-db-byte-code"})


def compiler_args(args: list[str]) -> list[str]:
    expanded = []
    for arg in args:
        if arg.startswith("@"):
            expanded.extend(compiler_args(shlex.split(Path(arg[1:]).read_text())))
        elif arg not in MERCURY_ONLY_FLAGS:
            expanded.append(arg)
    return expanded


def abi_hash_output(iface: str) -> str:
    hashes = re.findall(r"^\s*ABI hash: ([0-9a-f]{32})\s*$", iface, re.MULTILINE)
    if len(hashes) != 1:
        raise ValueError(
            "stock-GHC/wasm: expected exactly one ABI hash in --show-iface output"
        )
    # Mercury GHC's --show-iface-abi-hash prints a trailing blank line.
    return hashes[0] + "\n\n"


def main() -> None:
    if len(sys.argv) < 3 or sys.argv[1] != "--ghc":
        sys.exit("usage: compiler --ghc PATH [GHC arguments]")
    args = compiler_args(sys.argv[3:])
    if "--show-iface-abi-hash" in args:
        result = subprocess.run(
            [
                sys.argv[2],
                "-no-user-package-db",
                *[
                    "--show-iface" if arg == "--show-iface-abi-hash" else arg
                    for arg in args
                ],
            ],
            stdout=subprocess.PIPE,
            text=True,
        )
        if result.returncode:
            sys.exit(result.returncode)
        try:
            sys.stdout.write(abi_hash_output(result.stdout))
        except ValueError as error:
            sys.exit(str(error))
        return
    if any(arg in {"--interactive", "-dynamic", "-shared", "-prof"} for arg in args):
        sys.exit("stock-GHC/wasm supports only static, non-profiling builds; no GHCi")
    if any(
        arg.startswith(("-fplugin", "-fplugin-opt", "-fplugin-library")) for arg in args
    ):
        sys.exit("stock-GHC/wasm does not support compiler plugins")
    # The wasm driver appends .wasm, but buck2-haskell declares the target name
    # verbatim as its executable output. Preserve that output contract.
    if "-o" in args and not {"-c", "-no-link", "-M", "-E", "-S", "-C"}.intersection(
        args
    ):
        index = len(args) - 1 - args[::-1].index("-o")
        output = Path(args[index + 1])
        if not str(output).endswith(".wasm"):
            wasm = Path(str(output) + ".wasm")
            args[index + 1] = str(wasm)
            result = subprocess.run([sys.argv[2], "-no-user-package-db", *args])
            if result.returncode:
                sys.exit(result.returncode)
            wasm.replace(output)
            return
    os.execv(sys.argv[2], [sys.argv[2], "-no-user-package-db", *args])


if __name__ == "__main__":
    main()
