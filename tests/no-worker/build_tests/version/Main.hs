{-# LANGUAGE CPP #-}
module Main (main) where

import Versioned (answer)

#if !MIN_VERSION_versioned_lib(2,3,4) || MIN_VERSION_versioned_lib(2,3,5)
#error "versioned-lib is not at version 2.3.4"
#endif

main :: IO ()
main = print answer
