-- | Plugin targets that must not build fail with the message that says why.
--
-- Each case builds a target that is expected to fail, in an isolation directory of its own, and looks for a message in
-- the whole output of the build. The test fails if a target builds, or fails without its message, and reports every
-- case before it exits.
module Main (main) where

import Data.List (isInfixOf)
import Harness.Buck (IsolationDir (..), buck2)
import Harness.Check (withUtf8)
import System.Exit (ExitCode (..), exitFailure)

-- | A target that must fail to build, and a message its failure must contain.
data Case = Case
  { target :: String
  , expected :: String
  }

cases :: [Case]
cases =
  [ -- ghc_plugin deps must be haskell_library targets, which provide HaskellLibraryProvider.
    Case "buck2-haskell//expected_failures:err_bad_deps" "HaskellLibraryProvider"
  , -- per_module_plugins need incremental builds.
    Case "buck2-haskell//expected_failures:err_per_module_plugins_non_incremental" "Per-module plugins require incremental"
  , -- ghc-pkg needs a letter in each component of a package name.
    Case "buck2-haskell//expected_failures:err_package_name_V1_2" "ghc-pkg does not accept this library's package name"
  ]

-- | Build the target, and say whether it failed as expected.
run :: Case -> IO Bool
run c = do
  (code, out, err) <- buck2 (IsolationDir "test_expected_failures") ["build", "--no-remote-cache", target c] ""
  let output = out ++ err
      label = drop 2 (dropWhile (/= '/') (target c))
  case code of
    ExitSuccess -> do
      putStrLn ("FAIL: " ++ label ++ " — expected build failure but build succeeded")
      pure False
    ExitFailure _
      | expected c `isInfixOf` output -> do
          putStrLn ("PASS: " ++ label ++ " — failed with expected message")
          pure True
      | otherwise -> do
          putStrLn ("FAIL: " ++ label ++ " — failed but expected message not found")
          putStrLn ("  Expected substring: " ++ expected c)
          putStrLn "  Actual output (last 20 lines):"
          mapM_ (putStrLn . ("    " ++)) (lastN 20 (lines output))
          pure False
  where
    lastN n xs = drop (length xs - n) xs

main :: IO ()
main = withUtf8 $ do
  putStrLn "=== Testing expected plugin failures ==="
  putStrLn ""
  results <- mapM run cases
  let passed = length (filter id results)
      failed = length results - passed
  putStrLn ""
  putStrLn ("=== Results: " ++ show passed ++ " passed, " ++ show failed ++ " failed ===")
  if failed > 0 then exitFailure else pure ()
