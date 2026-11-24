{-# LANGUAGE TemplateHaskell #-}

-- A counter page: a button, the count, and a list with a line per click.
-- With `?selftest` in its address, the page clicks the button three times
-- itself and says so in its title, for the headless test.
module Main (main) where

import Control.Monad (forM_, replicateM_, when)
import Counter qualified
import Data.IORef (atomicModifyIORef', newIORef)
import Dom
import Gen (greeting)

main :: IO ()
main = do
  heading <- getById "heading"
  setText heading $(greeting "the browser")

  button <- getById "inc"
  label <- getById "count"
  list <- getById "items"
  state <- newIORef Counter.empty
  onClick button $ do
    c <- atomicModifyIORef' state (\c -> let c' = Counter.click c in (c', c'))
    setText label (show (Counter.count c))
    forM_ (Counter.lastItem c) $ \line -> do
      li <- createElement "li"
      setText li line
      appendChild list li

  selftest <- queryHas "selftest"
  when selftest $ do
    replicateM_ 3 (click button)
    setTitle "selftest done"
