-- | Running buck2 from a test, and reading what it reports.
--
-- A test runs buck2 from the project root, in an isolation directory of its own, as the shell tests did. Every
-- command's output is read to the end before it is looked at: 'readProcessWithExitCode' waits for both streams, so no
-- reader stops early and leaves buck2 with a broken pipe.
module Harness.Buck (
  IsolationDir (..),
  buck2,
  buck2Ok,
  Ran (..),
  parseWhatRan,
  whatRan,
  compiledShared,
  DepFile (..),
  parseDepFiles,
  auditDepFiles,
) where

import Data.List (isPrefixOf, isSuffixOf)
import Data.Set (Set)
import qualified Data.Set as Set
import System.Exit (ExitCode (..), exitWith)
import System.IO (hPutStr, hPutStrLn, stderr)
import System.Process (readProcessWithExitCode)

-- | The value of buck2's @--isolation-dir@.
newtype IsolationDir = IsolationDir String

-- | Run buck2 with the given arguments and standard input, and return its exit code, standard output and standard
-- error, each read to the end.
buck2 :: IsolationDir -> [String] -> String -> IO (ExitCode, String, String)
buck2 (IsolationDir dir) args input =
  readProcessWithExitCode "buck2" (["--isolation-dir", dir] ++ args) input

-- | Run buck2, pass its standard error through, and return its standard output. If buck2 fails, stop the test with its
-- exit code, as a shell test under @set -e@ would.
buck2Ok :: IsolationDir -> [String] -> IO String
buck2Ok dir args = do
  (code, out, err) <- buck2 dir args ""
  hPutStr stderr err
  case code of
    ExitSuccess -> pure out
    ExitFailure _ -> do
      hPutStrLn stderr ("buck2 " ++ unwords args ++ " failed")
      exitWith code

-- | A row of @buck2 log what-ran@: what kind of command it was, the target, the action in parentheses after the
-- target, and where it ran (@worker@, @local@, @worker_init@ and so on).
data Ran = Ran
  { ranKind :: String
  , ranTarget :: String
  , ranAction :: String
  , ranExecutor :: String
  }
  deriving (Eq, Show)

-- | Parse the tab-separated output of @buck2 log what-ran@. Rows with fewer than three fields are skipped.
--
-- The second field reads @TARGET (CONFIGURATION) (ACTION)@: the target is what comes before the first space, the
-- action what is inside the last parentheses.
parseWhatRan :: String -> [Ran]
parseWhatRan out =
  [ Ran {ranKind = kind, ranTarget = takeWhile (/= ' ') named, ranAction = lastParenthesized named, ranExecutor = executor}
  | line <- lines out
  , kind : named : executor : _ <- [splitTabs line]
  ]

-- | The actions of the last buck2 command in the isolation directory, as reported by @buck2 log what-ran@.
--
-- Call it right after the command whose actions are wanted: any buck2 command in between, even an audit, becomes the
-- last one.
whatRan :: IsolationDir -> IO [Ran]
whatRan dir = parseWhatRan <$> buck2Ok dir ["log", "what-ran"]

-- | The modules that @haskell_compile_shared@ actions compiled, on the worker or locally.
compiledShared :: [Ran] -> Set String
compiledShared rans =
  Set.fromList
    [ drop (length prefix) (ranAction r)
    | r <- rans
    , prefix `isPrefixOf` ranAction r
    , ranExecutor r `elem` ["worker", "local"]
    ]
  where
    prefix = "haskell_compile_shared "

-- | A row of @buck2 audit dep-files@: its tag (@untagged@, @abi@ and so on) and a path.
data DepFile = DepFile
  { depTag :: String
  , depPath :: FilePath
  }
  deriving (Eq, Show)

-- | Parse the tab-separated output of @buck2 audit dep-files@. Rows without a tab are skipped.
parseDepFiles :: String -> [DepFile]
parseDepFiles out = [DepFile tag path | line <- lines out, [tag, path] <- [splitTabs line]]

-- | The dep-files of one action of a target: @buck2 audit dep-files TARGET CATEGORY IDENTIFIER@, with extra buck2
-- arguments before them.
auditDepFiles :: IsolationDir -> [String] -> String -> String -> String -> IO [DepFile]
auditDepFiles dir extra target category identifier =
  parseDepFiles <$> buck2Ok dir (["audit", "dep-files"] ++ extra ++ [target, category, identifier])

splitTabs :: String -> [String]
splitTabs s = case break (== '\t') s of
  (field, []) -> [field]
  (field, _ : rest) -> field : splitTabs rest

-- | The text inside the last pair of parentheses, or "" when there is none.
lastParenthesized :: String -> String
lastParenthesized s
  | ")" `isSuffixOf` s = reverse (takeWhile (/= '(') (drop 1 (reverse s)))
  | otherwise = ""
