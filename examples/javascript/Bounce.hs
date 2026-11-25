{-# LANGUAGE CPP #-}

-- Bouncing balls on a canvas: click to add one. Each frame steps the
-- physics in "Balls" and draws the balls over a fading background, which
-- leaves short trails. With `?selftest` in its address, the page adds five
-- balls itself, runs 60 frames on a timer (a headless browser does not
-- draw animation frames), and reports what it drew. With `?bench=N`, it
-- adds N balls and times 300 frames on a timer, as fast as they run, at a
-- fixed step: the physics and the drawing apart, and when the first frame
-- came. `bench.mjs` runs it in a browser.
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

  bench <- queryInt "bench"
  forM_ [0 .. bench - 1] $ \i ->
    add (w * fromIntegral (i `mod` 37 + 1) / 38) (h * fromIntegral (i `mod` 11 + 1) / 24)
  -- milliseconds spent stepping and drawing, over the timed frames
  spent <- newIORef (0 :: Double, 0 :: Double)

  (if bench > 0 then everyTick 0 else if selftest then everyTick 16 else everyFrame) $ \t -> do
    previous <- readIORef lastTime
    writeIORef lastTime (Just t)
    -- at most a 30th of a second per frame, so a slow tab does not jump; a
    -- benchmark steps a 60th, whatever the clock says
    let dt
          | bench > 0 = 1 / 60
          | otherwise = maybe 0 (\p -> min (1 / 30) ((t - p) / 1000)) previous
    t0 <- now
    s <- atomicModifyIORef' state (\s -> let s' = step dt s in (s', s'))
    -- the step is lazy: force every ball's position before the clock reads
    t1 <- sum [x b + y b + vx b + vy b | b <- balls s] `seq` now
    fillRect g "rgba(16, 19, 26, 0.25)" 0 0 w h
    forM_ (balls s) $ \b -> fillCircle g (colour b) (x b) (y b) (radius b)
    t2 <- now
    modifyIORef' frames (+ 1)
    n <- readIORef frames
    when (bench > 0 && n == 1) $ setTextById "bench-first" (show t0)
    -- 20 frames to warm up, then 300 timed
    when (bench > 0 && n > 20) $ modifyIORef' spent (\(a, b) -> (a + t1 - t0, b + t2 - t1))
    when (bench > 0 && n == 320) $ do
      (stepping, drawing) <- readIORef spent
      setTextById "bench-step" (show (stepping / 300))
      setTextById "bench-draw" (show (drawing / 300))
      setTitle "bench done"
    when (selftest && n == 60) $ do
      painted <- paintedPixels canvas g
      setTextById "painted" (show painted)
      setTitle "selftest done"

#if defined(wasm32_HOST_ARCH)
-- A wasm page's module is a reactor: its loader calls this export once the
-- module is instantiated.
foreign export javascript "hs_start" main :: IO ()
#endif
