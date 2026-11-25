-- Bouncing balls in 3D, drawn with WebGL 2 from GHC's wasm backend. The
-- physics is "Balls3D"; the camera orbits the box by itself, and the
-- mouse turns it (drag), zooms (wheel) and throws in balls (click).
--
-- Each frame packs every ball into five floats (centre, radius, hue) in a
-- buffer of the module's own memory, which WebGL reads in place, and draws
-- all of them in one instanced call: a square facing the camera per ball,
-- in which the fragment shader casts a ray at the sphere, lights the point
-- it hits and writes that point's depth. Under each ball a soft shadow,
-- wider and fainter the higher the ball; around them a floor with a grid
-- that fades into the distance, and the box's edges. `?selftest` and
-- `?bench=N` work as on the canvas page.
module Main (main) where

import Balls3D
import CanvasWasm
  ( Canvas (..),
    canvasById,
    everyFrame,
    everyTick,
    now,
    queryHas,
    queryInt,
    setTextById,
    setTitle,
    size,
  )
import Control.Monad (forM_, when)
import Data.IORef (atomicModifyIORef', modifyIORef', newIORef, readIORef, writeIORef)
import Foreign.Marshal.Alloc (mallocBytes, reallocBytes)
import Foreign.Ptr (Ptr, plusPtr)
import Foreign.Storable (pokeElemOff)
import GHC.Wasm.Prim (JSVal)
import WebGL

-- * Shaders

-- The floor, its grid and the box's edges: flat colours, faded out from a
-- radius around the box's centre.
flatVertex, flatFragment :: String
flatVertex =
  unlines
    [ "#version 300 es",
      "in vec3 pos;",
      "uniform mat4 viewProj;",
      "out vec3 world;",
      "void main() { world = pos; gl_Position = viewProj * vec4(pos, 1.0); }"
    ]
flatFragment =
  unlines
    [ "#version 300 es",
      "precision mediump float;",
      "uniform vec4 shade;",
      "uniform vec4 reach;",
      "in vec3 world;",
      "out vec4 colour;",
      "void main() {",
      "  float f = 1.0 - smoothstep(reach.x, reach.y, length(world.xz));",
      "  colour = vec4(shade.rgb, shade.a * f);",
      "}"
    ]

-- A ball's square, centred on the ball and facing the camera, half again
-- as wide as the ball so that its edge is inside the square from any side.
ballVertex, ballFragment :: String
ballVertex =
  unlines
    [ "#version 300 es",
      "in vec2 corner;",
      "in vec4 ball;",
      "in float hue;",
      "uniform mat4 view;",
      "uniform mat4 proj;",
      "out vec3 posV;",
      "out vec3 centreV;",
      "out float rad;",
      "out float vHue;",
      "void main() {",
      "  vec4 c = view * vec4(ball.xyz, 1.0);",
      "  centreV = c.xyz;",
      "  rad = ball.w;",
      "  vHue = hue;",
      "  posV = c.xyz + vec3(corner * ball.w * 1.5, 0.0);",
      "  gl_Position = proj * vec4(posV, 1.0);",
      "}"
    ]
-- In view space, the camera is at the origin: a ray through the fragment
-- hits the sphere or misses it. The colour is the canvas page's,
-- hsl(hue, 75%, 55%), lit from above with a highlight and a rim.
ballFragment =
  unlines
    [ "#version 300 es",
      "precision highp float;",
      "in vec3 posV;",
      "in vec3 centreV;",
      "in float rad;",
      "in float vHue;",
      "uniform mat4 view;",
      "uniform mat4 proj;",
      "out vec4 colour;",
      "vec3 hsl(float h, float s, float l) {",
      "  vec3 k = mod(vec3(0.0, 8.0, 4.0) + h / 30.0, 12.0);",
      "  return l - s * min(l, 1.0 - l) * clamp(min(k - 3.0, 9.0 - k), -1.0, 1.0);",
      "}",
      "void main() {",
      "  vec3 d = normalize(posV);",
      "  float b = dot(d, centreV);",
      "  float h = b * b - dot(centreV, centreV) + rad * rad;",
      "  if (h < 0.0) discard;",
      "  vec3 hit = d * (b - sqrt(h));",
      "  vec3 n = (hit - centreV) / rad;",
      "  vec3 l = normalize(mat3(view) * vec3(0.35, 1.0, 0.25));",
      "  vec3 base = hsl(vHue, 0.75, 0.55);",
      "  float diffuse = max(dot(n, l), 0.0);",
      "  float shine = pow(max(dot(reflect(-l, n), -d), 0.0), 40.0);",
      "  float rim = pow(1.0 - max(dot(n, -d), 0.0), 3.0);",
      "  colour = vec4(base * (0.22 + 0.78 * diffuse) + 0.45 * shine + 0.25 * rim * base, 1.0);",
      "  vec4 clip = proj * vec4(hit, 1.0);",
      "  gl_FragDepth = clip.z / clip.w * 0.5 + 0.5;",
      "}"
    ]

-- A ball's shadow: a soft disc on the floor under it.
shadowVertex, shadowFragment :: String
shadowVertex =
  unlines
    [ "#version 300 es",
      "in vec2 corner;",
      "in vec4 ball;",
      "uniform mat4 viewProj;",
      "out vec2 local;",
      "out float strength;",
      "void main() {",
      "  local = corner;",
      "  float s = ball.w * (1.0 + ball.y * 0.08);",
      "  strength = clamp(1.2 - ball.y * 0.08, 0.15, 0.8);",
      "  vec3 p = vec3(ball.x + corner.x * s, 0.005, ball.z + corner.y * s);",
      "  gl_Position = viewProj * vec4(p, 1.0);",
      "}"
    ]
shadowFragment =
  unlines
    [ "#version 300 es",
      "precision mediump float;",
      "in vec2 local;",
      "in float strength;",
      "out vec4 colour;",
      "void main() {",
      "  float a = (1.0 - smoothstep(0.3, 1.0, length(local))) * strength * 0.6;",
      "  if (a <= 0.0) discard;",
      "  colour = vec4(0.0, 0.0, 0.0, a);",
      "}"
    ]

-- * The scene

boxHalf, boxHeight, gridReach :: Double
boxHalf = 10
boxHeight = 10
gridReach = 26

background :: (Double, Double, Double)
background = (16 / 255, 19 / 255, 26 / 255)

-- | The floor's strip, the grid's lines and the box's edges, as points of
-- three floats, with where each part starts and how many points it has.
scene :: ([Double], (Int, Int), (Int, Int), (Int, Int))
scene = (concat (floorPts ++ grid ++ box), (0, 4), (4, length grid), (4 + length grid, length box))
  where
    g = gridReach
    floorPts = [[-g, -0.01, -g], [g, -0.01, -g], [-g, -0.01, g], [g, -0.01, g]]
    ticks = [-g, -g + 2 .. g]
    grid = concat [[[t, 0, -g], [t, 0, g], [-g, 0, t], [g, 0, t]] | t <- ticks]
    h = boxHalf
    corners = [(-h, -h), (h, -h), (h, h), (-h, h)]
    edges = zip corners (drop 1 (cycle corners))
    box =
      concat
        [ [[ax, y, az], [bx, y, bz]]
        | ((ax, az), (bx, bz)) <- edges,
          y <- [0.02, boxHeight]
        ]
        ++ concat [[[cx, 0, cz], [cx, boxHeight, cz]] | (cx, cz) <- corners]

-- * Matrices, column by column, as WebGL reads them

type M4 = [Double]

perspective :: Double -> Double -> Double -> Double -> M4
perspective fovy aspect near far =
  [f / aspect, 0, 0, 0, 0, f, 0, 0, 0, 0, (far + near) / (near - far), -1, 0, 0, 2 * far * near / (near - far), 0]
  where
    f = 1 / tan (fovy / 2)

type V3 = (Double, Double, Double)

lookAt :: V3 -> V3 -> M4
lookAt eye target =
  [sx, ux, -fx, 0, sy, uy, -fy, 0, sz, uz, -fz, 0, -dot s eye, -dot u eye, dot f eye, 1]
  where
    f@(fx, fy, fz) = normal (sub target eye)
    s@(sx, sy, sz) = normal (cross f (0, 1, 0))
    u@(ux, uy, uz) = cross s f
    sub (a, b, c) (d, e, g) = (a - d, b - e, c - g)
    dot (a, b, c) (d, e, g) = a * d + b * e + c * g
    cross (a, b, c) (d, e, g) = (b * g - c * e, c * d - a * g, a * e - b * d)
    normal v@(a, b, c) = let l = sqrt (dot v v) in (a / l, b / l, c / l)

mul :: M4 -> M4 -> M4
mul a b = [sum [a !! (k * 4 + i) * b !! (j * 4 + k) | k <- [0 .. 3]] | j <- [0 .. 3], i <- [0 .. 3]]

-- | The camera orbits the box's middle: its angle around, its height as an
-- angle, its distance, and the frames since the mouse last turned it.
data Camera = Camera {yaw, pitch, distance :: Double, idle :: Int}

eyeOf :: Camera -> V3
eyeOf c = (d * cos p * sin (yaw c), 3 + d * sin p, d * cos p * cos (yaw c))
  where
    d = distance c
    p = pitch c

-- * Mouse

foreign import javascript "wrapper"
  js_callback0 :: IO () -> IO JSVal

foreign import javascript "wrapper"
  js_callback1 :: (Double -> IO ()) -> IO JSVal

foreign import javascript "wrapper"
  js_callback2 :: (Double -> Double -> IO ()) -> IO JSVal

-- A drag reports each move; a press and release that hardly moved is a
-- click; the wheel reports its turn.
foreign import javascript unsafe
  "let down = null, moved = 0;\
  \ $1.addEventListener('pointerdown', (e) => {\
  \   down = [e.clientX, e.clientY]; moved = 0; $1.setPointerCapture(e.pointerId); });\
  \ $1.addEventListener('pointermove', (e) => {\
  \   if (!down) return;\
  \   const dx = e.clientX - down[0], dy = e.clientY - down[1];\
  \   down = [e.clientX, e.clientY]; moved += Math.abs(dx) + Math.abs(dy); $2(dx, dy); });\
  \ $1.addEventListener('pointerup', () => { if (down && moved < 5) $3(); down = null; });\
  \ $1.addEventListener('wheel', (e) => { e.preventDefault(); $4(e.deltaY); }, {passive: false});"
  js_controls :: JSVal -> JSVal -> JSVal -> JSVal -> IO ()

-- * The page

-- | A buffer of floats that grows to fit, in memory WebGL can read.
data Floats = Floats {ptr :: Ptr Float, capacity :: Int}

ensure :: Int -> Floats -> IO Floats
ensure n fs
  | n <= capacity fs = pure fs
  | otherwise = do
      let c = max n (2 * capacity fs)
      p <- reallocBytes (ptr fs) (4 * c)
      pure (Floats p c)

pokes :: Ptr Float -> Int -> [Double] -> IO ()
pokes p at vs = forM_ (zip [at ..] vs) $ \(i, v) -> pokeElemOff p i (realToFrac v)

main :: IO ()
main = do
  canvas@(Canvas c) <- canvasById "scene"
  (w, h) <- size canvas
  gl <- webgl2 c
  flat <- program gl flatVertex flatFragment
  ballProgram <- program gl ballVertex ballFragment
  shadow <- program gl shadowVertex shadowFragment

  let (points, floorPart, gridPart, boxPart) = scene
  scenery <- newBuffer gl
  sp <- mallocBytes (4 * length points)
  pokes sp 0 points
  bufferFloats gl scenery sp (length points)
  sceneArray <- newVertexArray gl
  bindVertexArray gl sceneArray
  posAt <- attrib gl flat "pos"
  floatAttrib gl scenery posAt 3 0 0 0

  -- a square from (-1, -1) to (1, 1) for each ball, and its five floats
  quad <- newBuffer gl
  q <- mallocBytes (4 * 8)
  pokes q 0 [-1, -1, 1, -1, -1, 1, 1, 1]
  bufferFloats gl quad q 8
  ballData <- newBuffer gl
  let instanced prog = do
        va <- newVertexArray gl
        bindVertexArray gl va
        cornerAt <- attrib gl prog "corner"
        floatAttrib gl quad cornerAt 2 0 0 0
        ballAt <- attrib gl prog "ball"
        floatAttrib gl ballData ballAt 4 1 5 0
        hueAt <- attrib gl prog "hue"
        when (hueAt >= 0) $ floatAttrib gl ballData hueAt 1 1 5 4
        pure va
  ballArray <- instanced ballProgram
  shadowArray <- instanced shadow

  depthTest gl
  blendAlpha gl

  -- view, projection, and their product, 16 floats each
  matrices <- mallocBytes (4 * 48) :: IO (Ptr Float)
  let viewAt = matrices
      projAt = matrices `plusPtr` (4 * 16)
      viewProjAt = matrices `plusPtr` (4 * 32)
      proj = perspective (pi / 4) (w / h) 0.5 200
  pokes matrices 16 proj

  camera <- newIORef Camera {yaw = 0.6, pitch = 0.45, distance = 34, idle = 1000}
  buffer <- newIORef =<< (Floats <$> mallocBytes (4 * 5 * 64) <*> pure (5 * 64))
  state <- newIORef (world boxHalf)
  frames <- newIORef (0 :: Int)
  lastTime <- newIORef Nothing

  let add = do
        n <- atomicModifyIORef' state (\s -> let s' = addBall s in (s', length (balls s')))
        setTextById "count" (show n)
      turn dx dy = modifyIORef' camera $ \cam ->
        cam
          { yaw = yaw cam - dx * 0.008,
            pitch = max 0.08 (min 1.45 (pitch cam + dy * 0.006)),
            idle = 0
          }
      zoom dy = modifyIORef' camera $ \cam ->
        cam {distance = max 12 (min 80 (distance cam * exp (dy * 0.001)))}
  onTurn <- js_callback2 turn
  onClick <- js_callback0 add
  onWheel <- js_callback1 zoom
  js_controls c onTurn onClick onWheel

  selftest <- queryHas "selftest"
  bench <- queryInt "bench"
  let start
        | selftest = 5
        | bench > 0 = bench
        | otherwise = 40
  forM_ [1 .. start] $ \_ -> add
  spent <- newIORef (0 :: Double, 0 :: Double)

  (if bench > 0 then everyTick 0 else if selftest then everyTick 16 else everyFrame) $ \t -> do
    previous <- readIORef lastTime
    writeIORef lastTime (Just t)
    let dt
          | bench > 0 = 1 / 60
          | otherwise = maybe 0 (\p -> min (1 / 30) ((t - p) / 1000)) previous
    t0 <- now
    s <- atomicModifyIORef' state (\s -> let s' = step dt s in (s', s'))
    t1 <- sum [x b + y b + z b + vx b + vy b + vz b | b <- balls s] `seq` now

    -- the camera drifts around the box until the mouse has turned it, and
    -- again two seconds after
    cam <- atomicModifyIORef' camera $ \cam ->
      let cam'
            | idle cam > 120 = cam {yaw = yaw cam + 0.12 * dt}
            | otherwise = cam
          cam'' = cam' {idle = idle cam' + 1}
       in (cam'', cam'')
    let view = lookAt (eyeOf cam) (0, 3, 0)
    pokes matrices 0 view
    pokes matrices 32 (mul proj view)

    -- pack the balls, five floats each
    let n = length (balls s)
    fs <- readIORef buffer >>= ensure (5 * n)
    writeIORef buffer fs
    forM_ (zip [0, 5 ..] (balls s)) $ \(i, b) ->
      pokes (ptr fs) i [x b, y b, z b, radius b, hue b]
    bufferFloats gl ballData (ptr fs) (5 * n)

    clear gl background
    drawScenery gl flat sceneArray viewProjAt floorPart gridPart
    -- shadows over the floor, without hiding one another
    useProgram gl shadow
    uniformMatrix gl shadow "viewProj" viewProjAt
    bindVertexArray gl shadowArray
    depthWrite gl False
    drawStripInstanced gl 4 n
    depthWrite gl True
    useProgram gl ballProgram
    uniformMatrix gl ballProgram "view" viewAt
    uniformMatrix gl ballProgram "proj" projAt
    bindVertexArray gl ballArray
    drawStripInstanced gl 4 n
    -- the box's edges last, so the balls inside hide the far ones
    useProgram gl flat
    bindVertexArray gl sceneArray
    uniform gl flat "shade" (0.45, 0.55, 0.7, 0.9)
    uniform gl flat "reach" (1000, 1001, 0, 0)
    uncurry (drawLines gl) boxPart
    t2 <- now

    modifyIORef' frames (+ 1)
    k <- readIORef frames
    when (bench > 0 && k == 1) $ setTextById "bench-first" (show t0)
    when (bench > 0 && k > 20) $ modifyIORef' spent (\(a, b) -> (a + t1 - t0, b + t2 - t1))
    when (bench > 0 && k == 320) $ do
      (stepping, drawing) <- readIORef spent
      setTextById "bench-step" (show (stepping / 300))
      setTextById "bench-draw" (show (drawing / 300))
      setTitle "bench done"
    when (selftest && k == 60) $ do
      painted <- colourfulPixels gl
      setTextById "painted" (show painted)
      setTitle "selftest done"

-- | The floor, then its grid over it, both fading out towards the edge.
drawScenery :: GL -> Program -> VertexArray -> Ptr Float -> (Int, Int) -> (Int, Int) -> IO ()
drawScenery gl flat sceneArray viewProjAt floorPart gridPart = do
  useProgram gl flat
  uniformMatrix gl flat "viewProj" viewProjAt
  bindVertexArray gl sceneArray
  uniform gl flat "reach" (gridReach * 0.45, gridReach, 0, 0)
  uniform gl flat "shade" (26 / 255, 31 / 255, 42 / 255, 1)
  uncurry (drawStrip gl) floorPart
  uniform gl flat "shade" (0.32, 0.37, 0.47, 0.55)
  uncurry (drawLines gl) gridPart

-- The loader calls this export once the module is instantiated.
foreign export javascript "hs_start" main :: IO ()
