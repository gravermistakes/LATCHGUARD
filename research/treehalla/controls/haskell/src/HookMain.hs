-- Synchronous host adapter, Haskell experimental implementation (H0).
--
-- Reads at most 1 MiB of the host event, validates UTF-8 and JSON, spawns the
-- adjacent private MCP service, and turns the reply into the documented hook
-- output. Every failure path prints LATCHGUARD: authorization unavailable.
-- and exits 2. An eight-second timeout covers spawn, handshake and call.
module Main (main) where

import Control.Exception (SomeException, bracket, bracketOnError, try)
import Control.Monad (void)
import qualified Data.ByteString as BS
import Data.List (isPrefixOf)
import qualified Json
import Protocol
import Core
import Utf8
import System.Exit (ExitCode (ExitFailure), exitSuccess, exitWith)
import System.FilePath ((</>), takeDirectory)
import System.IO
  ( Handle
  , hClose
  , hFlush
  , hSetBinaryMode
  , stderr
  , stdin
  , stdout
  )
import System.Posix.Signals (sigKILL, signalProcess)
import System.Process
  ( CreateProcess (..)
  , ProcessHandle
  , StdStream (CreatePipe, NoStream)
  , createProcess
  , getPid
  , proc
  , terminateProcess
  , waitForProcess
  )
import System.Timeout (timeout)

maxEventBytes :: Int
maxEventBytes = 1024 * 1024

maxResponseLine :: Int
maxResponseLine = 256 * 1024

consultTimeoutUs :: Int
consultTimeoutUs = 8 * 1000 * 1000

data Event = Event
  { eventToolName :: String
  , eventCommand :: Maybe Json.JValue
  }

data Verdict
  = Permit
  | Deny String
  | Unavailable

tryAny :: IO a -> IO (Either SomeException a)
tryAny = try

ignoreIO :: IO a -> IO ()
ignoreIO action = void (tryAny action)

asString :: Json.JValue -> Maybe String
asString (Json.JString value) = Just value
asString _ = Nothing

encodeLine :: String -> BS.ByteString
encodeLine text = utf8Encode (text ++ "\n")

-- | Reads standard input up to limit bytes; one byte more rejects the event.
-- Each read asks for at most the remaining allowance plus one probe byte, so
-- no more than limit + 1 bytes are consumed from the handle.
readStdinBounded :: Handle -> Int -> IO (Maybe BS.ByteString)
readStdinBounded handle limit = go [] 0
  where
    go chunks total = do
      let remaining = limit - total
          requestSize = remaining + 1
      result <- tryAny (BS.hGetSome handle requestSize)
      case result of
        Left _ -> pure Nothing
        Right chunk
          | BS.null chunk -> pure (Just (BS.concat (reverse chunks)))
          | BS.length chunk > remaining -> pure Nothing
          | otherwise -> go (chunk : chunks) (total + BS.length chunk)

parseEvent :: String -> Maybe (String, Event)
parseEvent text = do
  root <- Json.parseJson text
  case root of
    Json.JObject _ -> pure ()
    _ -> Nothing
  hookEvent <- asString =<< Json.lookupKey root "hook_event_name"
  toolName <- asString =<< Json.lookupKey root "tool_name"
  toolInput <- case Json.lookupKey root "tool_input" of
    Just object@(Json.JObject _) -> Just object
    _ -> Nothing
  pure (hookEvent, Event toolName (Json.lookupKey toolInput "command"))

validateInitialize :: Json.JValue -> Bool
validateInitialize result = versionOk && capabilitiesOk && serverInfoOk
  where
    versionOk = case Json.lookupKey result "protocolVersion" of
      Just (Json.JString version) -> versionSupported version
      _ -> False
    capabilitiesOk = case Json.lookupKey result "capabilities" of
      Just (Json.JObject _) -> True
      _ -> False
    serverInfoOk = case Json.lookupKey result "serverInfo" of
      Just serverInfo ->
        case (Json.lookupKey serverInfo "name", Json.lookupKey serverInfo "version") of
          (Just (Json.JString _), Just (Json.JString _)) -> True
          _ -> False
      Nothing -> False

parseResponse :: String -> Integer -> Maybe Json.JValue
parseResponse line expectedId = do
  message <- Json.parseJson line
  case message of
    Json.JObject _ -> pure ()
    _ -> Nothing
  jsonrpc <- asString =<< Json.lookupKey message "jsonrpc"
  if jsonrpc /= "2.0" then Nothing else pure ()
  case Json.lookupKey message "error" of
    Just _ -> Nothing
    Nothing -> pure ()
  ident <- Json.lookupKey message "id"
  case ident of
    Json.JNumber _ (Just value) | value == expectedId -> pure ()
    _ -> Nothing
  result <- Json.lookupKey message "result"
  case result of
    Json.JObject _ -> Just result
    _ -> Nothing

-- | Accepts exactly the documented denial object and returns its reason.
policyDenial :: String -> Maybe String
policyDenial text = do
  body <- Json.parseJson text
  hook <- case body of
    Json.JObject [("hookSpecificOutput", Json.JObject fields)]
      | length fields == 3 -> Just (Json.JObject fields)
    _ -> Nothing
  eventName <- asString =<< Json.lookupKey hook "hookEventName"
  decision <- asString =<< Json.lookupKey hook "permissionDecision"
  reason <- asString =<< Json.lookupKey hook "permissionDecisionReason"
  if eventName == "PreToolUse" && decision == "deny" && scopePrefix `isPrefixOf` reason
    then Just reason
    else Nothing

interpretCallResult :: Json.JValue -> Verdict
interpretCallResult result
  | hasStructuredContent = Unavailable
  | not errorFieldAcceptable = Unavailable
  | otherwise = case Json.lookupKey result "content" of
      Just (Json.JArray [item]) -> interpretItem item
      _ -> Unavailable
  where
    hasStructuredContent = case Json.lookupKey result "structuredContent" of
      Nothing -> False
      Just _ -> True
    errorFieldAcceptable = case Json.lookupKey result "isError" of
      Nothing -> True
      Just (Json.JBool False) -> True
      Just Json.JNull -> True
      Just _ -> False

interpretItem :: Json.JValue -> Verdict
interpretItem item = case Json.lookupKey item "type" of
  Just (Json.JString "text") -> case Json.lookupKey item "text" of
    Just (Json.JString "{}") -> Permit
    Just (Json.JString text) -> maybe Unavailable Deny (policyDenial text)
    _ -> Unavailable
  _ -> Unavailable

-- | Reads one response line, bounded by maxResponseLine bytes. Each read asks
-- for at most the remaining line allowance plus one probe byte.
readResponseLine :: Handle -> IO (Maybe String)
readResponseLine handle = go BS.empty
  where
    go acc = do
      let remaining = maxResponseLine - BS.length acc
          requestSize = remaining + 1
      result <- tryAny (BS.hGetSome handle requestSize)
      case result of
        Left _ -> pure Nothing
        Right chunk
          | BS.null chunk ->
              if BS.null acc then pure Nothing else pure (utf8Decode acc)
          | otherwise ->
              let combined = acc <> chunk
              in case BS.elemIndex 10 combined of
                   Just index ->
                     if index > maxResponseLine
                       then pure Nothing
                       else pure (utf8Decode (BS.take index combined))
                   Nothing ->
                     if BS.length combined > maxResponseLine
                       then pure Nothing
                       else go combined

-- | Kills and reaps the private service, even after a timeout exception.
cleanup :: (Handle, Handle, ProcessHandle) -> IO ()
cleanup (hin, hout, processHandle) = do
  ignoreIO (hClose hin)
  ignoreIO (hClose hout)
  ignoreIO (terminateProcess processHandle)
  waited <- timeout 500000 (waitForProcess processHandle)
  case waited of
    Just _ -> pure ()
    Nothing -> do
      maybePid <- getPid processHandle
      case maybePid of
        Just pid -> ignoreIO (signalProcess sigKILL pid)
        Nothing -> pure ()
      ignoreIO (waitForProcess processHandle)

sendLine :: Handle -> String -> IO ()
sendLine handle text = do
  BS.hPutStr handle (encodeLine text)
  hFlush handle

exchange :: Event -> (Handle, Handle, ProcessHandle) -> IO Verdict
exchange event (hin, hout, _) = do
  sendLine hin (initializeRequest "latchguard-haskell")
  initLine <- readResponseLine hout
  case initLine >>= \line -> parseResponse line 0 of
    Nothing -> pure Unavailable
    Just initResult ->
      if not (validateInitialize initResult)
        then pure Unavailable
        else do
          sendLine hin initializedNotification
          sendLine hin (callRequest (eventToolName event) (eventCommand event))
          replyLine <- readResponseLine hout
          pure $ case replyLine >>= \line -> parseResponse line 1 of
            Nothing -> Unavailable
            Just result -> interpretCallResult result

consult :: FilePath -> Event -> IO Verdict
consult service event = do
  let settings = (proc service []) {std_in = CreatePipe, std_out = CreatePipe, std_err = NoStream}
  started <-
    tryAny $ do
      (maybeIn, maybeOut, _, processHandle) <- createProcess settings
      case (maybeIn, maybeOut) of
        (Just hin, Just hout) -> do
          resources <-
            bracketOnError
              (pure (hin, hout, processHandle))
              cleanup
              (\(inHandle, outHandle, _) -> do
                  hSetBinaryMode inHandle True
                  hSetBinaryMode outHandle True
                  pure (inHandle, outHandle, processHandle))
          pure (Just resources)
        _ -> do
          case maybeIn of
            Just handle -> ignoreIO (hClose handle)
            Nothing -> pure ()
          case maybeOut of
            Just handle -> ignoreIO (hClose handle)
            Nothing -> pure ()
          ignoreIO (terminateProcess processHandle)
          pure Nothing
  case started of
    Left _ -> pure Unavailable
    Right Nothing -> pure Unavailable
    Right (Just resources) -> do
      result <- tryAny (bracket (pure resources) cleanup (exchange event))
      pure (either (const Unavailable) id result)

-- | Writes one line; returns False on any write or flush failure.
writeLineChecked :: Handle -> String -> IO Bool
writeLineChecked handle text = do
  result <- tryAny $ do
    BS.hPutStr handle (encodeLine text)
    hFlush handle
  pure (either (const False) (const True) result)

unavailable :: IO a
unavailable = do
  _ <- writeLineChecked stderr unavailableMessage
  exitWith (ExitFailure 2)

main :: IO ()
main = do
  hSetBinaryMode stdin True
  hSetBinaryMode stdout True
  hSetBinaryMode stderr True
  raw <- readStdinBounded stdin maxEventBytes
  case raw >>= utf8Decode of
    Nothing -> unavailable
    Just text -> case parseEvent text of
      Just (hookEvent, event)
        | hookEvent == "PreToolUse" -> do
            executable <- executablePath
            case executable of
              Nothing -> unavailable
              Just path -> do
                let service = takeDirectory path </> "latchguard-mcp"
                timed <- timeout consultTimeoutUs (consult service event)
                case timed of
                  Just Permit -> do
                    wrote <- writeLineChecked stdout "{}"
                    if wrote then exitSuccess else unavailable
                  Just (Deny reason) -> do
                    wrote <- writeLineChecked stderr reason
                    if wrote then exitWith (ExitFailure 2) else unavailable
                  _ -> unavailable
      _ -> unavailable
