-- | The parsers of "Harness.Buck", against rows recorded from buck2. A change of buck2's output format fails here first,
-- with the row that no longer parses.
module Main (main) where

import qualified Data.Set as Set
import Harness.Buck
import Harness.Check (passTest, require, withUtf8)
import Harness.Files (replaceLine)

whatRanRows :: String
whatRanRows =
  unlines
    [ "build\tbuck2-haskell//tests/worker/dep_files:lib (platforms//:default#82752cfb06627af6) (haskell_metadata shared)\tworker_init\tenv -C x -- buck-proxy"
    , "build\tbuck2-haskell//tests/worker/dep_files:lib (platforms//:default#82752cfb06627af6) (haskell_compile_shared Finst.Inst)\tworker\tenv -C x -- ghc"
    , "build\tbuck2-haskell//tests/worker/dep_files:lib (platforms//:default#82752cfb06627af6) (haskell_compile_shared User)\tlocal\tghc"
    , "build\tbuck2-haskell//tests/worker/dep_files:lib (platforms//:default#82752cfb06627af6) (haskell_compile_shared Dep)\tcache\tghc"
    , "a row without tabs"
    ]

depFileRows :: String
depFileRows =
  unlines
    [ "untagged\tbuck2-haskell/tests/worker/dep_files/User.hs"
    , "abi\tbuck-out/dep_files/art/buck2-haskell/82752cfb06627af6/tests/worker/dep_files/__lib__/mod-shared/Dep.dyn_hi.hash"
    ]

main :: IO ()
main = withUtf8 $ do
  let rans = parseWhatRan whatRanRows
  require (length rans == 4) ("what-ran: 4 rows expected, got " ++ show (length rans))
  require
    (take 1 rans == [Ran "build" "buck2-haskell//tests/worker/dep_files:lib" "haskell_metadata shared" "worker_init"])
    ("what-ran: first row parsed as " ++ show (take 1 rans))
  require
    (compiledShared rans == Set.fromList ["Finst.Inst", "User"])
    ("compiledShared: got " ++ show (Set.toList (compiledShared rans)) ++ ", a cache hit or worker_init must not count")
  let deps = parseDepFiles depFileRows
  require
    (map depTag deps == ["untagged", "abi"])
    ("dep-files: tags parsed as " ++ show (map depTag deps))
  require
    (map depPath (drop 1 deps) == ["buck-out/dep_files/art/buck2-haskell/82752cfb06627af6/tests/worker/dep_files/__lib__/mod-shared/Dep.dyn_hi.hash"])
    ("dep-files: paths parsed as " ++ show (map depPath deps))
  require
    (replaceLine "module Dep (answer) where" "module Dep (answer, extra) where" "module Dep (answer) where\nx = 1\n" == "module Dep (answer, extra) where\nx = 1\n")
    "replaceLine: the module line was not replaced"
  passTest "harness parsers"
