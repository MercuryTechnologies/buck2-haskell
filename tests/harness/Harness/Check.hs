-- | Checks that report as the shell tests did: a @FAIL:@ line and a non-zero exit, or @PASS@ at the end.
module Harness.Check (
  failTest,
  require,
  forbid,
  passTest,
  withUtf8,
) where

import Control.Monad (unless, when)
import GHC.IO.Encoding (setLocaleEncoding, utf8)
import System.Exit (exitFailure)
import System.IO (hSetEncoding, stderr, stdout)

-- | Stop the test with a @FAIL:@ line.
failTest :: String -> IO a
failTest msg = do
  putStrLn ("FAIL: " ++ msg)
  exitFailure

-- | Stop the test with a @FAIL:@ line unless the condition holds.
require :: Bool -> String -> IO ()
require ok msg = unless ok (failTest msg)

-- | Stop the test with a @FAIL:@ line if the condition holds.
forbid :: Bool -> String -> IO ()
forbid bad msg = when bad (failTest msg)

-- | Run a test with UTF-8 for its output and for the pipes of the commands it runs. A test may run without a UTF-8
-- locale, where printing or reading a character outside ASCII would fail.
withUtf8 :: IO a -> IO a
withUtf8 test = do
  setLocaleEncoding utf8
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8
  test

-- | Report that the whole test passed.
passTest :: String -> IO ()
passTest name = putStrLn ("PASS " ++ name)
