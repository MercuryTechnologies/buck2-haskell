module Main (main) where

import Greeting (greeting)
import System.Exit (exitFailure)

main :: IO ()
main = if greeting == "hello" then putStrLn "ok" else exitFailure
