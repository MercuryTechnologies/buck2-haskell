module Main (main) where

import System.Exit (exitFailure)
import Triple (triple)

main :: IO ()
main = if triple 14 == 42 then putStrLn "ok" else exitFailure
