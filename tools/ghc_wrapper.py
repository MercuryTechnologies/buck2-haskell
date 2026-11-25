#!/usr/bin/env python3

"""Wrapper script to call ghc.

It accepts a dep file where all used inputs are written to. For any passed ABI
hash file, the corresponding interface is marked as unused, so these can change
without triggering compilation actions.

"""

import argparse
import os
import re
from pathlib import Path
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, add_help=False, fromfile_prefix_chars="@"
    )
    parser.add_argument(
        "--buck2-dep",
        required=False,
        help="Path to the dep file.",
    )
    parser.add_argument(
        "--buck2-packagedb-dep",
        required=False,
        help="Path to the dep file.",
    )
    parser.add_argument(
        "--buck2-package-db",
        required=False,
        nargs="*",
        default=[],
        help="Path to a package db that is used during the module compilation",
    )
    parser.add_argument(
        "--ghc", required=True, type=str, help="Path to the Haskell compiler GHC."
    )
    parser.add_argument(
        "--ghc-dir", type=str, help="Worker option"
    )
    parser.add_argument(
        "--ghc-argsfile",
        required=False,
        type=str,
        help="File path containing arguments for GHC.")
    parser.add_argument(
        "--abi-out",
        required=False, # True,
        type=Path,
        help="Output path of the abi file to create.",
    )
    parser.add_argument(
        "--abi-hash-from-show-iface",
        action="store_true",
        help="Read the ABI hash from --show-iface, for a GHC without --show-iface-abi-hash.",
    )
    parser.add_argument(
        "--bin-path",
        type=Path,
        action="append",
        default=[],
        help="Add given path to PATH.",
    )
    parser.add_argument(
        "--bin-exe",
        type=Path,
        action="append",
        default=[],
        help="Add given exe (more specific than bin-path)",
    )
    parser.add_argument(
        "--extra-env-key",
        type=str,
        action="append",
        default=[],
        help="Extra environment variable name",
    )
    parser.add_argument(
        "--extra-env-value",
        type=str,
        action="append",
        default=[],
        help="Extra environment variable value",
    )

    args, ghc_args = parser.parse_known_args()

    cmd = [args.ghc] + ghc_args + (["@" + args.ghc_argsfile] if args.ghc_argsfile else [])

    aux_paths = [str(binpath) for binpath in args.bin_path if binpath.is_dir()] + [str(os.path.dirname(binexepath)) for binexepath in args.bin_exe]
    env = os.environ.copy()
    path = env.get("PATH", "")
    env["PATH"] = os.pathsep.join([path] + aux_paths)

    extra_env_keys = [str(k) for k in args.extra_env_key]
    extra_env_values = [str(v) for v in args.extra_env_value]
    assert len(extra_env_keys) == len(extra_env_values), "number of --extra-env-key and --extra-env-value flags must match"
    n_extra_env = len(extra_env_keys)
    if n_extra_env > 0:
        for i in range(0, n_extra_env):
            k = extra_env_keys[i]
            v = extra_env_values[i]
            env[k] = v

    # Note, Buck2 swallows stdout on successful builds.
    # Redirect to stderr to avoid this.
    returncode = subprocess.call(cmd, env=env, stdout=sys.stderr.buffer)
    if returncode != 0:
        return returncode

    recompute_abi_hash(args.ghc, args.abi_out, args.abi_hash_from_show_iface)

    if args.buck2_dep:
        # write an empty dep file, to signal that all tagged files are unused
        try:
            with open(args.buck2_dep, "w") as f:
                f.write("\n")

        except Exception as e:
            # remove incomplete dep file
            os.remove(args.buck2_dep)
            raise e

    if args.buck2_packagedb_dep:
        # write an empty dep file, to signal that all tagged files are unused
        try:
            with open(args.buck2_packagedb_dep, "w") as f:
                for db in args.buck2_package_db:
                    f.write(db + "\n")
                if not args.buck2_package_db:
                    f.write("\n")

        except Exception as e:
            # remove incomplete dep file
            os.remove(args.buck2_packagedb_dep)
            raise e

    return 0


def recompute_abi_hash(ghc, abi_out, from_show_iface=False):
    """Call ghc on the hi file and write the ABI hash to abi_out.

    A stock GHC has no `--show-iface-abi-hash`: with `from_show_iface`, the
    hash is the `ABI hash:` line of `--show-iface`.
    """
    if abi_out:
        hi_file = abi_out.with_suffix("")

        if from_show_iface:
            cmd = [ghc, "-v0", "-package-env=-", "--show-iface", hi_file]
            hash = abi_hash_from_show_iface(subprocess.check_output(cmd, text=True))
        else:
            cmd = [ghc, "-v0", "-package-env=-", "--show-iface-abi-hash", hi_file]
            hash = subprocess.check_output(cmd, text=True).split(maxsplit=1)[0]

        abi_out.write_text(hash)


def abi_hash_from_show_iface(iface: str) -> str:
    """The one `ABI hash:` of `--show-iface` output."""
    hashes = re.findall(r"^\s*ABI hash: ([0-9a-f]{32})\s*$", iface, re.MULTILINE)
    if len(hashes) != 1:
        raise ValueError("expected exactly one ABI hash in --show-iface output")
    return hashes[0]


if __name__ == "__main__":
    sys.exit(main())
