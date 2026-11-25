-- The few canvas calls the bouncing-balls page needs, through GHC's
-- JavaScript FFI: a 2D context, filled shapes, pointer clicks, the
-- animation frame loop, and a pixel read back for the test.
module Canvas
  ( Canvas,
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

import GHC.JS.Foreign.Callback (Callback, asyncCallback1, asyncCallback2)
import GHC.JS.Prim (JSVal, toJSString)
import Dom (queryHas, setTitle)

newtype Canvas = Canvas JSVal

newtype Context = Context JSVal

foreign import javascript unsafe "((id) => document.getElementById(id))"
  js_getById :: JSVal -> IO JSVal

foreign import javascript unsafe "((c) => c.getContext('2d'))"
  js_context2d :: JSVal -> IO JSVal

foreign import javascript unsafe "((c) => c.width)"
  js_width :: JSVal -> IO Double

foreign import javascript unsafe "((c) => c.height)"
  js_height :: JSVal -> IO Double

foreign import javascript unsafe "((g, style, x, y, w, h) => { g.fillStyle = style; g.fillRect(x, y, w, h); })"
  js_fillRect :: JSVal -> JSVal -> Double -> Double -> Double -> Double -> IO ()

foreign import javascript unsafe "((g, style, x, y, r) => { g.fillStyle = style; g.beginPath(); g.arc(x, y, r, 0, 2 * Math.PI); g.fill(); })"
  js_fillCircle :: JSVal -> JSVal -> Double -> Double -> Double -> IO ()

-- The click's position in the canvas's own pixels, whatever its CSS size.
foreign import javascript unsafe "((c, cb) => { c.addEventListener('pointerdown', (e) => { const b = c.getBoundingClientRect(); cb(((e.clientX - b.left) * c.width) / b.width, ((e.clientY - b.top) * c.height) / b.height); }); })"
  js_onPointerDown :: JSVal -> Callback (JSVal -> JSVal -> IO ()) -> IO ()

-- Calls back on every animation frame with the time in milliseconds.
foreign import javascript unsafe "((cb) => { const loop = (t) => { cb(t); window.requestAnimationFrame(loop); }; window.requestAnimationFrame(loop); })"
  js_everyFrame :: Callback (JSVal -> IO ()) -> IO ()

-- Calls back every @ms@ milliseconds of the page's clock, with the time:
-- headless Chromium's virtual time drives timers, not animation frames.
foreign import javascript unsafe "((ms, cb) => { const loop = () => { cb(performance.now()); setTimeout(loop, ms); }; setTimeout(loop, ms); })"
  js_everyTick :: Double -> Callback (JSVal -> IO ()) -> IO ()

-- The page's clock, in milliseconds since navigation started.
foreign import javascript unsafe "(() => performance.now())"
  js_now :: IO Double

-- A number from the page's address, or 0.
foreign import javascript unsafe "(k => Number(new URLSearchParams(location.search).get(k)) || 0)"
  js_queryInt :: JSVal -> IO Int

foreign import javascript unsafe "((x) => x)"
  js_toDouble :: JSVal -> Double

-- How many pixels of the canvas differ from its top-left corner's colour.
foreign import javascript unsafe "((g, w, h) => { const d = g.getImageData(0, 0, w, h).data; let n = 0; for (let i = 0; i < d.length; i += 4) { if (d[i] !== d[0] || d[i + 1] !== d[1] || d[i + 2] !== d[2]) n++; } return n; })"
  js_paintedPixels :: JSVal -> Double -> Double -> IO Int

foreign import javascript unsafe "((id, s) => { document.getElementById(id).textContent = s; })"
  js_setTextById :: JSVal -> JSVal -> IO ()

canvasById :: String -> IO Canvas
canvasById i = Canvas <$> js_getById (toJSString i)

context2d :: Canvas -> IO Context
context2d (Canvas c) = Context <$> js_context2d c

-- | The canvas's width and height, in its own pixels.
size :: Canvas -> IO (Double, Double)
size (Canvas c) = (,) <$> js_width c <*> js_height c

fillRect :: Context -> String -> Double -> Double -> Double -> Double -> IO ()
fillRect (Context g) style = js_fillRect g (toJSString style)

fillCircle :: Context -> String -> Double -> Double -> Double -> IO ()
fillCircle (Context g) style = js_fillCircle g (toJSString style)

-- | Run an action with the position of every click or touch on the canvas.
onPointerDown :: Canvas -> (Double -> Double -> IO ()) -> IO ()
onPointerDown (Canvas c) act =
  asyncCallback2 (\x y -> act (js_toDouble x) (js_toDouble y)) >>= js_onPointerDown c

-- | Run an action on every animation frame, with the time in milliseconds.
everyFrame :: (Double -> IO ()) -> IO ()
everyFrame act = asyncCallback1 (act . js_toDouble) >>= js_everyFrame

-- | Run an action every @ms@ milliseconds, with the time in milliseconds:
-- 'everyFrame' for a browser that does not draw, such as a headless test.
everyTick :: Double -> (Double -> IO ()) -> IO ()
everyTick ms act = asyncCallback1 (act . js_toDouble) >>= js_everyTick ms

-- | The page's clock: milliseconds since navigation started.
now :: IO Double
now = js_now

-- | A number in the page's address, such as @?bench=200@, or 0.
queryInt :: String -> IO Int
queryInt k = js_queryInt (toJSString k)

paintedPixels :: Canvas -> Context -> IO Int
paintedPixels canvas (Context g) = do
  (w, h) <- size canvas
  js_paintedPixels g w h

setTextById :: String -> String -> IO ()
setTextById i s = js_setTextById (toJSString i) (toJSString s)
