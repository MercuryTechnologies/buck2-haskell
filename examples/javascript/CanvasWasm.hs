-- The canvas calls of the bouncing-balls page for GHC's wasm backend: the
-- same functions as Canvas, for the JavaScript backend, through the wasm
-- backend's JavaScript FFI, where a snippet names its arguments $1, $2, ...
-- and a Haskell callback is made with a "wrapper" import.
module CanvasWasm
  ( Canvas (..),
    Context,
    canvasById,
    context2d,
    size,
    fillRect,
    fillCircle,
    onPointerDown,
    everyFrame,
    everyTick,
    paintedPixels,
    setTextById,
    queryHas,
    setTitle,
    now,
    queryInt,
  )
where

import GHC.Wasm.Prim (JSString (..), JSVal, toJSString)

newtype Canvas = Canvas JSVal

newtype Context = Context JSVal

foreign import javascript unsafe "document.getElementById($1)"
  js_getById :: JSVal -> IO JSVal

foreign import javascript unsafe "$1.getContext('2d')"
  js_context2d :: JSVal -> IO JSVal

foreign import javascript unsafe "$1.width"
  js_width :: JSVal -> IO Double

foreign import javascript unsafe "$1.height"
  js_height :: JSVal -> IO Double

foreign import javascript unsafe "$1.fillStyle = $2; $1.fillRect($3, $4, $5, $6);"
  js_fillRect :: JSVal -> JSVal -> Double -> Double -> Double -> Double -> IO ()

foreign import javascript unsafe "$1.fillStyle = $2; $1.beginPath(); $1.arc($3, $4, $5, 0, 2 * Math.PI); $1.fill();"
  js_fillCircle :: JSVal -> JSVal -> Double -> Double -> Double -> IO ()

-- A JavaScript function that calls the Haskell action.
foreign import javascript "wrapper"
  js_callback2 :: (Double -> Double -> IO ()) -> IO JSVal

foreign import javascript "wrapper"
  js_callback1 :: (Double -> IO ()) -> IO JSVal

-- The click's position in the canvas's own pixels, whatever its CSS size.
foreign import javascript unsafe "$1.addEventListener('pointerdown', (e) => { const b = $1.getBoundingClientRect(); $2(((e.clientX - b.left) * $1.width) / b.width, ((e.clientY - b.top) * $1.height) / b.height); });"
  js_onPointerDown :: JSVal -> JSVal -> IO ()

foreign import javascript unsafe "const loop = (t) => { $1(t); window.requestAnimationFrame(loop); }; window.requestAnimationFrame(loop);"
  js_everyFrame :: JSVal -> IO ()

foreign import javascript unsafe "const loop = () => { $2(performance.now()); setTimeout(loop, $1); }; setTimeout(loop, $1);"
  js_everyTick :: Double -> JSVal -> IO ()

foreign import javascript unsafe "const d = $1.getImageData(0, 0, $2, $3).data; let n = 0; for (let i = 0; i < d.length; i += 4) { if (d[i] !== d[0] || d[i + 1] !== d[1] || d[i + 2] !== d[2]) n++; } return n;"
  js_paintedPixels :: JSVal -> Double -> Double -> IO Int

foreign import javascript unsafe "document.getElementById($1).textContent = $2;"
  js_setTextById :: JSVal -> JSVal -> IO ()

foreign import javascript unsafe "new URLSearchParams(window.location.search).has($1) ? 1 : 0"
  js_queryHas :: JSVal -> IO Int

foreign import javascript unsafe "performance.now()"
  js_now :: IO Double

foreign import javascript unsafe "Number(new URLSearchParams(location.search).get($1)) || 0"
  js_queryInt :: JSVal -> IO Int

foreign import javascript unsafe "document.title = $1;"
  js_setTitle :: JSVal -> IO ()

canvasById :: String -> IO Canvas
canvasById i = Canvas <$> js_getById (jsStr i)

context2d :: Canvas -> IO Context
context2d (Canvas c) = Context <$> js_context2d c

size :: Canvas -> IO (Double, Double)
size (Canvas c) = (,) <$> js_width c <*> js_height c

fillRect :: Context -> String -> Double -> Double -> Double -> Double -> IO ()
fillRect (Context g) style = js_fillRect g (jsStr style)

fillCircle :: Context -> String -> Double -> Double -> Double -> IO ()
fillCircle (Context g) style = js_fillCircle g (jsStr style)

onPointerDown :: Canvas -> (Double -> Double -> IO ()) -> IO ()
onPointerDown (Canvas c) act = js_callback2 act >>= js_onPointerDown c

everyFrame :: (Double -> IO ()) -> IO ()
everyFrame act = js_callback1 act >>= js_everyFrame

everyTick :: Double -> (Double -> IO ()) -> IO ()
everyTick ms act = js_callback1 act >>= js_everyTick ms

paintedPixels :: Canvas -> Context -> IO Int
paintedPixels canvas (Context g) = do
  (w, h) <- size canvas
  js_paintedPixels g w h

setTextById :: String -> String -> IO ()
setTextById i s = js_setTextById (jsStr i) (jsStr s)

queryHas :: String -> IO Bool
queryHas k = (/= 0) <$> js_queryHas (jsStr k)

-- | The page's clock: milliseconds since navigation started.
now :: IO Double
now = js_now

-- | A number in the page's address, such as @?bench=200@, or 0.
queryInt :: String -> IO Int
queryInt k = js_queryInt (jsStr k)

setTitle :: String -> IO ()
setTitle = js_setTitle . jsStr

-- A Haskell string as a JavaScript one. GHC 9.10's wasm FFI takes JSVal, not
-- JSString, as an argument type.
jsStr :: String -> JSVal
jsStr str = case toJSString str of JSString v -> v
