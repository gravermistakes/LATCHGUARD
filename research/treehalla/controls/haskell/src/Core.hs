-- Latchguard authorization core, Haskell experimental implementation (H0).
-- Mirrors latchguard-core v0.2.0: strict policy parsing, exact literal
-- authorization, bounded regular-file reads and installation-root resolution.
module Core
  ( Policy
  , scopePrefix
  , unavailableMessage
  , noticeHead
  , noticeTail
  , maxPolicyBytes
  , supportedCommand
  , parsePolicy
  , permits
  , notice
  , scopeMessage
  , installRoot
  , loadPolicyForExe
  , executablePath
  ) where

import Control.Exception (IOException, SomeException, finally, onException, try)
import qualified Data.ByteString as BS
import Data.List (intercalate)
import qualified Json
import System.FilePath ((</>), takeDirectory, takeFileName)
import System.IO (hClose, hSetBinaryMode)
import System.Posix.Files
  ( getFdStatus
  , getFileStatus
  , isRegularFile
  , readSymbolicLink
  )
import System.Posix.IO
  ( OpenFileFlags (..)
  , OpenMode (ReadOnly)
  , closeFd
  , defaultFileFlags
  , fdToHandle
  , openFd
  )
import Utf8 (utf8Decode, utf8Encode)

scopePrefix :: String
scopePrefix = "LATCHGUARD: outside authorized scope."

unavailableMessage :: String
unavailableMessage =
  "LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized."

maxEntries :: Int
maxEntries = 64

maxEntryLen :: Int
maxEntryLen = 128

maxPolicyBytes :: Int
maxPolicyBytes = 65536

noticeHead :: String
noticeHead = "Latchguard restricts executable tool calls. Authorized:"

noticeTail :: String
noticeTail = " Ask the operator for expanded scope."

maxQuotedEntries :: Int
maxQuotedEntries = 8

type Policy = [String]

-- | True only for the four supported literal command forms.
supportedCommand :: String -> Bool
supportedCommand command = case command of
  "pwd" -> True
  "git status" -> True
  "git status --short" -> True
  ('p' : 'r' : 'i' : 'n' : 't' : 'f' : ' ' : token) ->
    not (null token) && all tokenByte token
  _ -> False
  where
    tokenByte c =
      (c >= '0' && c <= '9')
        || (c >= 'A' && c <= 'Z')
        || (c >= 'a' && c <= 'z')
        || c == '_'

-- | Parses and fully validates a policy document.
parsePolicy :: String -> Maybe Policy
parsePolicy text = do
  root <- Json.parseJson text
  members <- case root of
    Json.JObject pairs -> Just pairs
    _ -> Nothing
  if length members /= 2 then Nothing else pure ()
  version <- Json.lookupKey root "version"
  allowValue <- Json.lookupKey root "allow"
  case version of
    Json.JNumber _ (Just 1) -> pure ()
    _ -> Nothing
  entries <- case allowValue of
    Json.JArray values -> Just values
    _ -> Nothing
  if length entries > maxEntries then Nothing else pure ()
  commands <- mapM asString entries
  validateEntries commands []
  where
    asString (Json.JString value) = Just value
    asString _ = Nothing
    validateEntries [] _ = Just []
    validateEntries (command : rest) seen = do
      if BS.length (utf8Encode command) > maxEntryLen then Nothing else pure ()
      if supportedCommand command then pure () else Nothing
      if command `elem` seen then Nothing else pure ()
      (command :) <$> validateEntries rest (command : seen)

-- | Exact, case-sensitive equality. Only tool "Bash" with a string command
-- that appears in the validated allow list is permitted.
permits :: Policy -> String -> Maybe String -> Bool
permits allow toolName command =
  toolName == "Bash" && case command of
    Just value -> value `elem` allow
    Nothing -> False

notice :: Policy -> String
notice allow
  | null allow = noticeHead ++ " none." ++ noticeTail
  | otherwise = noticeHead ++ " " ++ intercalate ", " allow ++ "." ++ noticeTail

scopeMessage :: Policy -> String
scopeMessage allow
  | null allow = scopePrefix ++ " Permitted: none."
  | otherwise =
      let shown = take maxQuotedEntries allow
          extra =
            if length allow > length shown
              then " (+" ++ show (length allow - length shown) ++ " more)"
              else ""
      in scopePrefix ++ " Permitted: " ++ intercalate ", " shown ++ extra ++ "."

-- | Same layout rule as the Rust service:
--   <root>/bin/<binary>               -> <root>
--   <root>/target/debug|release/<bin> -> <root>
--   any other directory               -> the executable's directory
installRoot :: FilePath -> FilePath
installRoot executable =
  let directory = takeDirectory executable
      name = takeFileName directory
      parent = takeDirectory directory
      parentName = takeFileName parent
      target = parentName == "target"
  in case name of
       "bin" -> parent
       "debug" | target -> takeDirectory parent
       "release" | target -> takeDirectory parent
       _ -> directory

-- | Reads and fully validates <install root>/policy.json. Any error is Nothing.
loadPolicyForExe :: FilePath -> IO (Maybe Policy)
loadPolicyForExe executable = do
  result <- try (loadPolicyIO executable) :: IO (Either SomeException (Maybe Policy))
  pure (either (const Nothing) id result)

loadPolicyIO :: FilePath -> IO (Maybe Policy)
loadPolicyIO executable = do
  let path = installRoot executable </> "policy.json"
  metadata <- getFileStatus path
  if not (isRegularFile metadata)
    then pure Nothing
    else do
      -- nonBlock prevents a FIFO swapped in after the stat from blocking open.
      fd <- openFd path ReadOnly defaultFileFlags{nonBlock = True}
      status <- getFdStatus fd
      if not (isRegularFile status)
        then closeFd fd >> pure Nothing
        else do
          handle <- fdToHandle fd `onException` closeFd fd
          bytes <-
            ( do
                hSetBinaryMode handle True
                BS.hGet handle (maxPolicyBytes + 1)
            )
              `finally` hClose handle
          if BS.length bytes > maxPolicyBytes
            then pure Nothing
            else case utf8Decode bytes of
              Nothing -> pure Nothing
              Just text -> pure (parsePolicy text)

-- | Directory of the running executable through /proc/self/exe.
executablePath :: IO (Maybe FilePath)
executablePath = do
  result <- try (readSymbolicLink "/proc/self/exe") :: IO (Either IOException FilePath)
  pure (either (const Nothing) Just result)
