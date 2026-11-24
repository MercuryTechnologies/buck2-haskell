-- The few DOM calls the page needs, through GHC's JavaScript FFI.
module Dom
  ( Element,
    getById,
    createElement,
    setText,
    appendChild,
    onClick,
    click,
    setTitle,
    queryHas,
  )
where

import GHC.JS.Foreign.Callback (Callback, asyncCallback1)
import GHC.JS.Prim (JSVal, toJSString)

newtype Element = Element JSVal

foreign import javascript unsafe "((id) => document.getElementById(id))"
  js_getById :: JSVal -> IO JSVal

foreign import javascript unsafe "((tag) => document.createElement(tag))"
  js_createElement :: JSVal -> IO JSVal

foreign import javascript unsafe "((el, s) => { el.textContent = s; })"
  js_setText :: JSVal -> JSVal -> IO ()

foreign import javascript unsafe "((p, c) => { p.appendChild(c); })"
  js_appendChild :: JSVal -> JSVal -> IO ()

foreign import javascript unsafe "((el, cb) => { el.addEventListener('click', cb); })"
  js_onClick :: JSVal -> Callback (JSVal -> IO ()) -> IO ()

foreign import javascript unsafe "((el) => { el.click(); })"
  js_click :: JSVal -> IO ()

foreign import javascript unsafe "((s) => { document.title = s; })"
  js_setTitle :: JSVal -> IO ()

foreign import javascript unsafe "((k) => new URLSearchParams(window.location.search).has(k) ? 1 : 0)"
  js_queryHas :: JSVal -> IO Int

getById :: String -> IO Element
getById i = Element <$> js_getById (toJSString i)

createElement :: String -> IO Element
createElement tag = Element <$> js_createElement (toJSString tag)

setText :: Element -> String -> IO ()
setText (Element el) s = js_setText el (toJSString s)

appendChild :: Element -> Element -> IO ()
appendChild (Element p) (Element c) = js_appendChild p c

-- | Run an action on every click on the element.
onClick :: Element -> IO () -> IO ()
onClick (Element el) act = asyncCallback1 (const act) >>= js_onClick el

click :: Element -> IO ()
click (Element el) = js_click el

setTitle :: String -> IO ()
setTitle = js_setTitle . toJSString

-- | Whether the page's address has this query parameter.
queryHas :: String -> IO Bool
queryHas k = (/= 0) <$> js_queryHas (toJSString k)
