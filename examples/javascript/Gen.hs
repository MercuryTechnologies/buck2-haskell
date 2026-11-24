{-# LANGUAGE TemplateHaskell #-}
-- Used at splice level only: the greeting is built while compiling Main.
module Gen (greeting) where

import Language.Haskell.TH (Exp, Q, litE, stringL)

greeting :: String -> Q Exp
greeting who = litE (stringL ("Hello, " <> who <> ", from a splice"))
