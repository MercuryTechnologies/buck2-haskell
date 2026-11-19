module Triple (triple) where

import Foreign.C.Types (CInt (..))

foreign import ccall unsafe "triple" triple :: CInt -> CInt
