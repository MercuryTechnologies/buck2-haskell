module B (Forest (..), forestSize) where

import {-# SOURCE #-} A (Tree, size)

newtype Forest = Forest [Tree]

forestSize :: Forest -> Int
forestSize (Forest trees) = sum (map size trees)
