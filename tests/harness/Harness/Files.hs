-- | Editing source files during a test, and putting them back.
module Harness.Files (
  withRestored,
  saveFile,
  editFile,
  appendToFile,
  replaceLine,
) where

import Control.Exception (finally)

-- | Run an action, and afterwards restore the files to their contents before it, whether the action succeeds, fails or
-- is interrupted.
withRestored :: [FilePath] -> IO a -> IO a
withRestored files action = do
  saved <- mapM readStrict files
  action `finally` mapM_ (uncurry writeFile) (zip files saved)

-- | Read a file now, and return an action that writes it back as it is now, for a test that restores a file
-- between its steps.
saveFile :: FilePath -> IO (IO ())
saveFile file = do
  s <- readStrict file
  pure (writeFile file s)

-- | Rewrite a file's contents.
editFile :: FilePath -> (String -> String) -> IO ()
editFile file f = do
  s <- readStrict file
  writeFile file (f s)

-- | Append text to a file.
appendToFile :: FilePath -> String -> IO ()
appendToFile = appendFile

-- | Replace each line that is exactly the first string with the second.
replaceLine :: String -> String -> String -> String
replaceLine old new = unlines . map (\l -> if l == old then new else l) . lines

-- | Read a whole file before returning, so that it can be written right after.
readStrict :: FilePath -> IO String
readStrict file = do
  s <- readFile file
  length s `seq` pure s
