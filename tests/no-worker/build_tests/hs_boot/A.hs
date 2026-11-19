module A (Tree (..), size) where

import B (Forest (..), forestSize)
import C (Count)

data Tree = Node Int Forest

size :: Tree -> Count
size (Node _ forest) = 1 + forestSize forest
