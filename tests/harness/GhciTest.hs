-- | A GHCi target loads what it should: run it with @buck2 run@, and look for a line in its output.
--
-- Usage: GhciTest TARGET EXPECTED [--stdin TEXT] -- GHCI_ARGUMENTS...
--
-- GHCi gets GHCI_ARGUMENTS, and TEXT on its standard input. The test passes when a line of GHCi's output contains
-- EXPECTED. The GHC version comes from @GHC_VERSION_MODIFIER@, as a @--modifier@ of @buck2 run@.
--
-- The haskell_test targets of the GHCi tests share this source, exported from tests/harness, and differ in their
-- @args@.
module Main (main) where

import Data.List (isInfixOf)
import Harness.Buck (IsolationDir (..), buck2)
import Harness.Check (failTest, passTest, withUtf8)
import System.Environment (getArgs, lookupEnv)
import System.Exit (ExitCode (..))
import System.IO (hPutStr, stderr)

data Options = Options
  { target :: String
  , expected :: String
  , input :: String
  , ghciArgs :: [String]
  }

parseOptions :: [String] -> Either String Options
parseOptions (t : e : rest) = go rest (Options t e "" [])
  where
    go ("--stdin" : text : more) o = go more o {input = text}
    go ("--" : args) o = Right o {ghciArgs = args}
    go [] o = Right o
    go (x : _) _ = Left ("unexpected argument " ++ show x)
parseOptions _ = Left "usage: GhciTest TARGET EXPECTED [--stdin TEXT] -- GHCI_ARGUMENTS..."

main :: IO ()
main = withUtf8 $ do
  opts <- either failTest pure . parseOptions =<< getArgs
  modifier <- maybe (failTest "GHC_VERSION_MODIFIER not set") pure =<< lookupEnv "GHC_VERSION_MODIFIER"
  (code, out, err) <-
    buck2
      (IsolationDir "ghci_tests")
      (["run", "--modifier", modifier, "--no-remote-cache", target opts, "--"] ++ ghciArgs opts)
      (input opts)
  hPutStr stderr err
  case code of
    ExitFailure _ -> failTest (target opts ++ ": buck2 run failed with " ++ show code)
    ExitSuccess
      | any (expected opts `isInfixOf`) (lines out) -> passTest (target opts)
      | otherwise -> failTest (target opts ++ ": no line contains " ++ show (expected opts) ++ "\n" ++ out)
