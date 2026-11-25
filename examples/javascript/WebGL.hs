-- A few WebGL 2 calls for GHC's wasm backend, through its JavaScript FFI:
-- enough to compile shaders, fill buffers and set matrices straight from
-- the module's memory, and draw lines and instanced triangle strips with a
-- depth buffer.
module WebGL
  ( GL,
    Program,
    Buffer,
    VertexArray,
    webgl2,
    program,
    useProgram,
    uniform,
    uniformMatrix,
    attrib,
    newBuffer,
    bufferFloats,
    newVertexArray,
    bindVertexArray,
    floatAttrib,
    clear,
    blendAlpha,
    depthTest,
    depthWrite,
    drawLines,
    drawStrip,
    drawStripInstanced,
    colourfulPixels,
  )
where

import Foreign.Ptr (Ptr)
import GHC.Wasm.Prim (JSString (..), JSVal, toJSString)

newtype GL = GL JSVal

newtype Program = Program JSVal

newtype Buffer = Buffer JSVal

newtype VertexArray = VertexArray JSVal

-- Opaque (so blending stays inside the canvas), and kept after a frame is
-- shown, for readPixels.
foreign import javascript unsafe
  "$1.getContext('webgl2', {alpha: false, preserveDrawingBuffer: true, antialias: true})"
  js_webgl2 :: JSVal -> IO JSVal

-- Compiles and links, and throws the compiler's log if either fails.
foreign import javascript unsafe
  "const gl = $1;\
  \ const shader = (type, src) => {\
  \   const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s);\
  \   if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));\
  \   return s; };\
  \ const p = gl.createProgram();\
  \ gl.attachShader(p, shader(gl.VERTEX_SHADER, $2));\
  \ gl.attachShader(p, shader(gl.FRAGMENT_SHADER, $3));\
  \ gl.linkProgram(p);\
  \ if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));\
  \ return p;"
  js_program :: JSVal -> JSVal -> JSVal -> IO JSVal

foreign import javascript unsafe "$1.useProgram($2)"
  js_useProgram :: JSVal -> JSVal -> IO ()

foreign import javascript unsafe "$1.uniform4f($1.getUniformLocation($2, $3), $4, $5, $6, $7)"
  js_uniform4 :: JSVal -> JSVal -> JSVal -> Double -> Double -> Double -> Double -> IO ()

-- Matrices, like buffers, are read where they lie in the module's memory:
-- a view of `__exports.memory` at the pointer, with no copy on the Haskell
-- side.
foreign import javascript unsafe
  "const m = new Float32Array(__exports.memory.buffer, $4, 16);\
  \ $1.uniformMatrix4fv($1.getUniformLocation($2, $3), false, m);"
  js_uniformMatrix :: JSVal -> JSVal -> JSVal -> Ptr Float -> IO ()

foreign import javascript unsafe "$1.getAttribLocation($2, $3)"
  js_attrib :: JSVal -> JSVal -> JSVal -> IO Int

foreign import javascript unsafe "$1.createBuffer()"
  js_createBuffer :: JSVal -> IO JSVal

foreign import javascript unsafe
  "$1.bindBuffer($1.ARRAY_BUFFER, $2);\
  \ const floats = new Float32Array(__exports.memory.buffer, $3, $4);\
  \ $1.bufferData($1.ARRAY_BUFFER, floats, $1.DYNAMIC_DRAW);"
  js_bufferFloats :: JSVal -> JSVal -> Ptr Float -> Int -> IO ()

foreign import javascript unsafe "$1.createVertexArray()"
  js_createVertexArray :: JSVal -> IO JSVal

foreign import javascript unsafe "$1.bindVertexArray($2)"
  js_bindVertexArray :: JSVal -> JSVal -> IO ()

foreign import javascript unsafe
  "$1.bindBuffer($1.ARRAY_BUFFER, $2);\
  \ $1.enableVertexAttribArray($3);\
  \ $1.vertexAttribPointer($3, $4, $1.FLOAT, false, 4 * $6, 4 * $7);\
  \ $1.vertexAttribDivisor($3, $5);"
  js_floatAttrib :: JSVal -> JSVal -> Int -> Int -> Int -> Int -> Int -> IO ()

foreign import javascript unsafe
  "$1.clearColor($2, $3, $4, 1); $1.clear($1.COLOR_BUFFER_BIT | $1.DEPTH_BUFFER_BIT);"
  js_clear :: JSVal -> Double -> Double -> Double -> IO ()

foreign import javascript unsafe
  "$1.enable($1.BLEND); $1.blendFunc($1.SRC_ALPHA, $1.ONE_MINUS_SRC_ALPHA);"
  js_blendAlpha :: JSVal -> IO ()

foreign import javascript unsafe "$1.enable($1.DEPTH_TEST)"
  js_depthTest :: JSVal -> IO ()

foreign import javascript unsafe "$1.depthMask($2 !== 0)"
  js_depthMask :: JSVal -> Int -> IO ()

foreign import javascript unsafe "$1.drawArrays($1.LINES, $2, $3)"
  js_drawLines :: JSVal -> Int -> Int -> IO ()

foreign import javascript unsafe "$1.drawArrays($1.TRIANGLE_STRIP, $2, $3)"
  js_drawStrip :: JSVal -> Int -> Int -> IO ()

foreign import javascript unsafe "$1.drawArraysInstanced($1.TRIANGLE_STRIP, 0, $2, $3)"
  js_drawStripInstanced :: JSVal -> Int -> Int -> IO ()

-- Pixels of a strong colour: the spread of their red, green and blue is
-- over 60 of 255, which the balls have and the greys around them do not.
foreign import javascript unsafe
  "const w = $1.drawingBufferWidth, h = $1.drawingBufferHeight;\
  \ const d = new Uint8Array(w * h * 4);\
  \ $1.readPixels(0, 0, w, h, $1.RGBA, $1.UNSIGNED_BYTE, d);\
  \ let n = 0;\
  \ for (let i = 0; i < d.length; i += 4) {\
  \   const hi = Math.max(d[i], d[i + 1], d[i + 2]), lo = Math.min(d[i], d[i + 1], d[i + 2]);\
  \   if (hi - lo > 60) n++; }\
  \ return n;"
  js_colourfulPixels :: JSVal -> IO Int

-- | The WebGL 2 context of a canvas.
webgl2 :: JSVal -> IO GL
webgl2 canvas = GL <$> js_webgl2 canvas

-- | A program from the sources of its vertex and fragment shaders.
program :: GL -> String -> String -> IO Program
program (GL gl) vs fs = Program <$> js_program gl (jsStr vs) (jsStr fs)

useProgram :: GL -> Program -> IO ()
useProgram (GL gl) (Program p) = js_useProgram gl p

-- | Sets a vec4 uniform of the program in use.
uniform :: GL -> Program -> String -> (Double, Double, Double, Double) -> IO ()
uniform (GL gl) (Program p) name (a, b, c, d) = js_uniform4 gl p (jsStr name) a b c d

-- | Sets a mat4 uniform of the program in use from 16 floats in memory,
-- column by column.
uniformMatrix :: GL -> Program -> String -> Ptr Float -> IO ()
uniformMatrix (GL gl) (Program p) name = js_uniformMatrix gl p (jsStr name)

attrib :: GL -> Program -> String -> IO Int
attrib (GL gl) (Program p) name = js_attrib gl p (jsStr name)

newBuffer :: GL -> IO Buffer
newBuffer (GL gl) = Buffer <$> js_createBuffer gl

-- | Fills a buffer with @n@ floats from memory.
bufferFloats :: GL -> Buffer -> Ptr Float -> Int -> IO ()
bufferFloats (GL gl) (Buffer b) = js_bufferFloats gl b

newVertexArray :: GL -> IO VertexArray
newVertexArray (GL gl) = VertexArray <$> js_createVertexArray gl

bindVertexArray :: GL -> VertexArray -> IO ()
bindVertexArray (GL gl) (VertexArray v) = js_bindVertexArray gl v

-- | An attribute of @size@ floats from a buffer, which moves on once a
-- vertex (divisor 0) or once an instance (divisor 1). The stride and the
-- offset count floats.
floatAttrib :: GL -> Buffer -> Int -> Int -> Int -> Int -> Int -> IO ()
floatAttrib (GL gl) (Buffer b) = js_floatAttrib gl b

-- | Clears the depth, and the colour to one with components from 0 to 1.
clear :: GL -> (Double, Double, Double) -> IO ()
clear (GL gl) (r, g, b) = js_clear gl r g b

blendAlpha :: GL -> IO ()
blendAlpha (GL gl) = js_blendAlpha gl

depthTest :: GL -> IO ()
depthTest (GL gl) = js_depthTest gl

depthWrite :: GL -> Bool -> IO ()
depthWrite (GL gl) on = js_depthMask gl (if on then 1 else 0)

-- | Lines from @n@ vertices, starting at the @first@.
drawLines :: GL -> Int -> Int -> IO ()
drawLines (GL gl) = js_drawLines gl

-- | A triangle strip of @n@ vertices, starting at the @first@.
drawStrip :: GL -> Int -> Int -> IO ()
drawStrip (GL gl) = js_drawStrip gl

-- | A triangle strip of @n@ vertices, @k@ times.
drawStripInstanced :: GL -> Int -> Int -> IO ()
drawStripInstanced (GL gl) = js_drawStripInstanced gl

colourfulPixels :: GL -> IO Int
colourfulPixels (GL gl) = js_colourfulPixels gl

jsStr :: String -> JSVal
jsStr str = case toJSString str of JSString v -> v
