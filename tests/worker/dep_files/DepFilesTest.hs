-- | Dep-files of the worker: a module is recompiled exactly when an input it keys on changes.
--
-- The test edits the sources of :lib, builds it in an isolation directory of its own, and checks which modules
-- @buck2 log what-ran@ reports as compiled, and which files their dep-files key on (@buck2 audit dep-files@). It runs
-- from the project root, and restores the sources at the end.
module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Monad (void)
import Data.List (isInfixOf, isSuffixOf)
import qualified Data.Set as Set
import Harness.Buck
import Harness.Check (forbid, passTest, require, withUtf8)
import Harness.Files (appendToFile, editFile, replaceLine, saveFile, withRestored)

pkg :: FilePath
pkg = "buck2-haskell/tests/worker/dep_files"

target :: String
target = "buck2-haskell//tests/worker/dep_files:lib"

isolation :: IsolationDir
isolation = IsolationDir "dep_files"

-- | Build :lib with the worker. With watchman, a build right after an edit can miss it, so wait first.
build :: IO ()
build = do
  threadDelay 2000000
  void (buck2Ok isolation ["build", "--no-remote-cache", "-c", "ghc-worker.enable=true", target])

-- | The modules the last build compiled. Ask right after the build: any buck2 command in between becomes the last.
compiled :: IO (Set.Set String)
compiled = compiledShared <$> whatRan isolation

-- | Where a dep-file path must or must not match.
data Match = EndsWith String | Contains String

matches :: Match -> FilePath -> Bool
matches (EndsWith s) = isSuffixOf s
matches (Contains s) = isInfixOf s

describe :: Match -> String
describe (EndsWith s) = s ++ " at the end"
describe (Contains s) = s

-- | The dep-files of a module's compile action.
named :: String -> IO [DepFile]
named m = auditDepFiles isolation ["-c", "ghc-worker.enable=true"] target "haskell_compile_shared" m

-- | The module's dep-files must include a path that matches.
expect :: String -> Match -> String -> IO ()
expect m match reason = do
  deps <- named m
  require
    (any (matches match . depPath) deps)
    (m ++ " should key on " ++ describe match ++ " (" ++ reason ++ ")\n" ++ showDeps deps)

-- | The module's dep-files must not include a path that matches.
reject :: String -> Match -> String -> IO ()
reject m match reason = do
  deps <- named m
  forbid
    (any (matches match . depPath) deps)
    (m ++ " should not key on " ++ describe match ++ " (" ++ reason ++ ")\n" ++ showDeps deps)

showDeps :: [DepFile] -> String
showDeps deps = unlines [depTag d ++ "\t" ++ depPath d | d <- deps]

main :: IO ()
main = withUtf8 $ do
  let dep = pkg ++ "/Dep.hs"
      base = pkg ++ "/Base.hs"
      orphanBase = pkg ++ "/Orphan/Base.hs"
      finstInst = pkg ++ "/Finst/Inst.hs"
  withRestored [dep, base, orphanBase, finstInst] $ do
    restoreDep <- saveFile dep
    restoreBase <- saveFile base

    void (buck2Ok isolation ["kill"])

    build
    expect "User" (EndsWith "/Dep.dyn_hi.hash") "User depends on Dep's ABI"
    reject "User" (EndsWith "/Dep.dyn_hi") "User does not depend on Dep's dyn_hi"
    reject "User" (Contains "/Base.") "User does not depend on transitive Base"
    expect "Dep" (EndsWith "/Base.dyn_hi.hash") "Dep depends on Base's ABI"
    reject "Dep" (EndsWith "/Base.dyn_hi") "Dep does not depend on Base's dyn_hi"
    expect "THUser" (EndsWith "/Dep.dyn_hi") "THUser depends on Dep's dyn_hi"
    -- The transitive use of Base by THUser's splice is recorded: changes to Base's `hello` do not show in Dep's
    -- interface.
    expect "THUser" (EndsWith "/Base.dyn_hi") "THUser depends on Base's dyn_hi"

    appendToFile dep "\n-- comment, changing the interface but not the ABI\n"
    build
    comment <- compiled
    forbid (Set.member "User" comment) "User was recompiled even though there was no ABI change"
    require (Set.member "THUser" comment) "THUser was not recompiled, splice output could be stale"

    restoreDep
    build

    -- The same, for an indirect use.
    appendToFile base "\n-- a comment changes the interface but not the ABI\n"
    build
    indirect <- compiled
    forbid (Set.member "User" indirect) "User was recompiled even though there was no ABI change"
    forbid (Set.member "Dep" indirect) "Dep was recompiled even though there was no ABI change"
    require (Set.member "THUser" indirect) "THUser was not recompiled, splice output could be stale"

    restoreBase
    build

    editFile dep (replaceLine "module Dep (answer, greeting) where" "module Dep (answer, greeting, extra) where")
    appendToFile dep "\nextra :: Int\nextra = 1\n"
    build
    after <- compiled
    require (Set.member "User" after) "User was not recompiled after changing Dep's ABI."
    require (Set.member "THUser" after) "THUser was not recompiled after changing Dep's ABI."

    restoreDep
    build

    appendToFile orphanBase "\ninstance C Int where\n  c n = n\n"
    build
    orphans <- compiled
    require (Set.member "Orphan.Dep" orphans) "Orphan.Dep was not recompiled after adding an orphan instance to Orphan.Base."
    require (Set.member "Orphan.User" orphans) "Orphan.User was not recompiled after adding an orphan instance below Orphan.Dep."

    editFile finstInst (replaceLine "type instance F T = Int" "type instance F T = Integer")
    build
    finst <- compiled
    require (Set.member "Finst.Inst" finst) "Finst.Inst was not recompiled."
    require (Set.member "Finst.User" finst) "Finst.Dep's ABI does not change but we should still recompile Finst.User."

  passTest target
