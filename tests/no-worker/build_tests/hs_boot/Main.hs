module Main (main) where

import A (Tree (..), size)
import B (Forest (..))

main :: IO ()
main = do
  let tree = Node 1 (Forest [Node 2 (Forest []), Node 3 (Forest [])])
  if size tree == 3
    then putStrLn "ok"
    else error ("size: " ++ show (size tree))
