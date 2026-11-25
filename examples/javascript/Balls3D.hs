-- Balls bouncing in an open box under gravity, in three dimensions: plain
-- Haskell, no browser. The floor and the walls give back all the speed
-- they take, so the balls keep bouncing.
module Balls3D
  ( Ball (..),
    World (..),
    world,
    addBall,
    step,
  )
where

data Ball = Ball
  { x, y, z, vx, vy, vz, radius :: Double,
    -- | the ball's hue, in degrees
    hue :: Double
  }

data World = World
  { -- | the box: x and z from @-half@ to @half@, y up from the floor at 0
    half :: Double,
    balls :: [Ball],
    -- | how many balls have been added, which picks the next one's place,
    -- size, colour and direction
    added :: Int
  }

world :: Double -> World
world h = World {half = h, balls = [], added = 0}

-- | A ball dropped in from above, thrown sideways.
addBall :: World -> World
addBall w = w {balls = b : balls w, added = n + 1}
  where
    n = added w
    k = fromIntegral n
    r = 0.45 + fromIntegral ((n * 7) `mod` 12) / 20
    spread = (half w - r) * (0.2 + 0.75 * fromIntegral ((n * 37) `mod` 60) / 60)
    b =
      Ball
        { x = spread * cos (k * 2.399),
          y = 7 + fromIntegral (n `mod` 5),
          z = spread * sin (k * 2.399),
          vx = 5 * cos (k * 1.7),
          vy = 2 * fromIntegral (n `mod` 3),
          vz = 5 * sin (k * 1.3),
          radius = r,
          hue = fromIntegral ((n * 47) `mod` 360)
        }

gravity :: Double
gravity = 20

-- | Advance every ball by @dt@ seconds, bouncing it off the floor and the
-- walls.
step :: Double -> World -> World
step dt w = w {balls = map (bounce . fly) (balls w)}
  where
    fly b = b {x = x b + vx b * dt, y = y b + vy b * dt, z = z b + vz b * dt, vy = vy b - gravity * dt}
    bounce b =
      let r = radius b
          wall p v
            | p < -(half w) + r = (-(half w) + r, abs v)
            | p > half w - r = (half w - r, -(abs v))
            | otherwise = (p, v)
          (x', vx') = wall (x b) (vx b)
          (z', vz') = wall (z b) (vz b)
          (y', vy')
            | y b < r = (r, abs (vy b))
            | otherwise = (y b, vy b)
       in b {x = x', vx = vx', y = y', vy = vy', z = z', vz = vz'}
