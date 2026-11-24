-- The page's state: how many clicks, and a line for each, kept in a map
-- from the click's number.
module Counter (Counter, empty, click, count, lastItem) where

import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map

data Counter = Counter
  { total :: Int,
    items :: Map Int String
  }

empty :: Counter
empty = Counter 0 Map.empty

click :: Counter -> Counter
click c = let n = total c + 1 in Counter n (Map.insert n ("click " <> show n) (items c))

count :: Counter -> Int
count = total

lastItem :: Counter -> Maybe String
lastItem = fmap snd . Map.lookupMax . items
