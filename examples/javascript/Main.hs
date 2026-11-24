{-# LANGUAGE TemplateHaskell #-}
module Main (main) where

import Gen (greeting)
import Js (jsSum)

main :: IO ()
main = do
  putStrLn $(greeting "JavaScript")
  print (jsSum 40 2)
