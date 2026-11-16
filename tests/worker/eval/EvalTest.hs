-- | Evaluated by the worker as bytecode, without linking a test binary.
module EvalTest (run, counts) where

import Lib (add)

checks :: [Bool]
checks = [add 2 3 == 5, add (-1) 1 == 0]

-- | Throws if a check fails, which fails the evaluation.
run :: IO ()
run
  | and checks = pure ()
  | otherwise = ioError (userError "a check failed")

-- | @(total, failed)@, read by @count_failures@.
counts :: IO (Int, Int)
counts = pure (length checks, length (filter not checks))
