-- Balls bouncing in a box under gravity: plain Haskell, no browser.
module Balls
  ( Ball (..),
    World (..),
    world,
    addBall,
    step,
    colour,
  )
where

import Data.List (foldl')

data Ball = Ball
  { x, y, vx, vy, radius :: Double,
    -- | the ball's hue, in degrees
    hue :: Double
  }

data World = World
  { width, height :: Double,
    balls :: [Ball],
    -- | how many balls have been added, which picks the next one's colour
    -- and direction
    added :: Int
  }

world :: Double -> Double -> World
world w h = World {width = w, height = h, balls = [], added = 0}

-- | A ball at a point, thrown sideways and up, its colour and direction
-- taken from how many came before it.
addBall :: Double -> Double -> World -> World
addBall px py w =
  w {balls = b : balls w, added = n + 1}
  where
    n = added w
    k = fromIntegral n
    b =
      Ball
        { x = px,
          y = py,
          vx = 120 * cos (k * 2.399),
          vy = -220 - 40 * fromIntegral (n `mod` 3),
          radius = 10 + fromIntegral ((n * 7) `mod` 12),
          hue = fromIntegral ((n * 47) `mod` 360)
        }

gravity, restitution :: Double
gravity = 600
restitution = 0.85

-- | Advance every ball by @dt@ seconds, bouncing it off the walls.
step :: Double -> World -> World
step dt w = w {balls = map move (balls w)}
  where
    move b = foldl' (\b' f -> f b') b [fly, walls]
    fly b = b {x = x b + vx b * dt, y = y b + vy b * dt, vy = vy b + gravity * dt}
    walls b =
      let r = radius b
          (x', vx')
            | x b < r = (r, abs (vx b) * restitution)
            | x b > width w - r = (width w - r, -(abs (vx b)) * restitution)
            | otherwise = (x b, vx b)
          (y', vy')
            | y b > height w - r = (height w - r, -(abs (vy b)) * restitution)
            | y b < r = (r, abs (vy b))
            | otherwise = (y b, vy b)
       in b {x = x', vx = vx', y = y', vy = vy'}

-- | The ball's colour, as CSS.
colour :: Ball -> String
colour b = "hsl(" <> show (round (hue b) :: Int) <> ", 75%, 55%)"
