{-# LANGUAGE CPP #-}

-- Bouncing balls on a canvas: click to add one. Each frame steps the
-- physics in "Balls" and draws the balls over a fading background, which
-- leaves short trails. With `?selftest` in its address, the page adds five
-- balls itself, runs 60 frames on a timer (a headless browser does not
-- draw animation frames), and reports what it drew.
module Main (main) where

import Balls
#if defined(wasm32_HOST_ARCH)
import CanvasWasm
#else
import Canvas
#endif
import Control.Monad (forM_, when)
import Data.IORef (atomicModifyIORef', modifyIORef', newIORef, readIORef, writeIORef)

main :: IO ()
main = do
  canvas <- canvasById "scene"
  g <- context2d canvas
  (w, h) <- size canvas
  fillRect g "#10131a" 0 0 w h
  state <- newIORef (world w h)
  frames <- newIORef (0 :: Int)
  lastTime <- newIORef Nothing

  let add px py = do
        n <- atomicModifyIORef' state (\s -> let s' = addBall px py s in (s', length (balls s')))
        setTextById "count" (show n)
  onPointerDown canvas add

  selftest <- queryHas "selftest"
  when selftest $
    forM_ [1 .. 5 :: Int] $ \i -> add (fromIntegral i * w / 6) (h / 3)

  (if selftest then everyTick 16 else everyFrame) $ \t -> do
    previous <- readIORef lastTime
    writeIORef lastTime (Just t)
    -- at most a 30th of a second per frame, so a slow tab does not jump
    let dt = maybe 0 (\p -> min (1 / 30) ((t - p) / 1000)) previous
    s <- atomicModifyIORef' state (\s -> let s' = step dt s in (s', s'))
    fillRect g "rgba(16, 19, 26, 0.25)" 0 0 w h
    forM_ (balls s) $ \b -> fillCircle g (colour b) (x b) (y b) (radius b)
    modifyIORef' frames (+ 1)
    n <- readIORef frames
    when (selftest && n == 60) $ do
      painted <- paintedPixels canvas g
      setTextById "painted" (show painted)
      setTitle "selftest done"

#if defined(wasm32_HOST_ARCH)
-- A wasm page's module is a reactor: its loader calls this export once the
-- module is instantiated.
foreign export javascript "hs_start" main :: IO ()
#endif
