-- A call to JavaScript through GHC's JavaScript FFI.
module Js (jsSum) where

foreign import javascript "((x, y) => x + y)" js_sum :: Int -> Int -> Int

jsSum :: Int -> Int -> Int
jsSum = js_sum
