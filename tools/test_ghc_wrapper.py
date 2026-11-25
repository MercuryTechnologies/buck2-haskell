"""Tests of ghc_wrapper's ABI hash for a stock GHC."""

import unittest

from tools.ghc_wrapper import abi_hash_from_show_iface

HASH = "0123456789abcdef0123456789abcdef"


class AbiHashFromShowIfaceTest(unittest.TestCase):
    def test_reads_the_abi_hash_line(self) -> None:
        iface = f"interface main:A 9103\n  interface hash: ffff\n  ABI hash: {HASH}\n  export-list hash: eeee\n"
        self.assertEqual(abi_hash_from_show_iface(iface), HASH)

    def test_missing_malformed_or_ambiguous_abi_hash_fails(self) -> None:
        for iface in [
            "interface main:A 9103\n",
            "  ABI hash: 0123\n",
            f"  ABI hash: {HASH}\n  ABI hash: {HASH}\n",
        ]:
            with self.assertRaises(ValueError):
                abi_hash_from_show_iface(iface)


if __name__ == "__main__":
    unittest.main()
