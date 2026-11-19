module Main (main) where

import Answer (answer)
import System.Exit (exitFailure)

main :: IO ()
main = if answer == 42 then putStrLn "ok" else exitFailure
