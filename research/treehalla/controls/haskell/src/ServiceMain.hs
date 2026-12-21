-- Latchguard private MCP service, Haskell experimental implementation (H0).
--
-- Reads newline-delimited JSON-RPC requests, re-reads and re-validates
-- <install root>/policy.json for every authorization decision, and answers
-- over stdio. It never executes the proposed command and opens no listener.
module Main (main) where

import Control.Exception (SomeException, try)
import qualified Data.ByteString as BS
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.Maybe (fromMaybe)
import qualified Json
import Protocol
import Core
import Utf8
import System.Environment (getArgs)
import System.Exit (ExitCode (ExitFailure), exitSuccess, exitWith)
import System.IO (Handle, hFlush, hSetBinaryMode, stdin, stdout)

maxRpcLine :: Int
maxRpcLine = 2 * 1024 * 1024

data State = SNew | SInitialized | SReady deriving (Eq)

data LineStatus
  = LineOk BS.ByteString
  | LineEof
  | LineOverflow
  | LineError

data LineReader = LineReader
  { lrHandle :: Handle
  , lrBuffer :: IORef BS.ByteString
  , lrEof :: IORef Bool
  }

newLineReader :: Handle -> IO LineReader
newLineReader handle =
  LineReader handle <$> newIORef BS.empty <*> newIORef False

tryAny :: IO a -> IO (Either SomeException a)
tryAny = try

protocolFailure :: IO a
protocolFailure = exitWith (ExitFailure 1)

-- | Reads one newline-terminated line, bounded by limit bytes.
readLineBounded :: LineReader -> Int -> IO LineStatus
readLineBounded reader limit = do
  buffer <- readIORef (lrBuffer reader)
  case BS.elemIndex 10 buffer of
    Just index -> do
      let line = BS.take index buffer
          rest = BS.drop (index + 1) buffer
      if BS.length line > limit
        then pure LineOverflow
        else do
          writeIORef (lrBuffer reader) rest
          pure (LineOk line)
    Nothing
      | BS.length buffer > limit -> pure LineOverflow
      | otherwise -> do
          eof <- readIORef (lrEof reader)
          if eof
            then
              if BS.null buffer
                then pure LineEof
                else do
                  writeIORef (lrBuffer reader) BS.empty
                  pure (LineOk buffer)
            else do
              -- Ask for at most the remaining line allowance plus one probe
              -- byte so an oversized line cannot consume extra input.
              let requestSize = limit - BS.length buffer + 1
              result <- tryAny (BS.hGetSome (lrHandle reader) requestSize)
              case result of
                Left _ -> pure LineError
                Right chunk
                  | BS.null chunk -> do
                      writeIORef (lrEof reader) True
                      readLineBounded reader limit
                  | otherwise -> do
                      writeIORef (lrBuffer reader) (buffer <> chunk)
                      readLineBounded reader limit

main :: IO ()
main = do
  args <- getArgs
  if "--scope" `elem` args
    then runScope
    else runServer

runScope :: IO ()
runScope = do
  executable <- executablePath
  output <- case executable of
    Nothing -> pure unavailableMessage
    Just exe -> do
      policy <- loadPolicyForExe exe
      pure $ case policy of
        Just allow -> notice allow
        Nothing -> unavailableMessage
  result <- tryAny $ do
    BS.hPutStr stdout (utf8Encode (output ++ "\n"))
    hFlush stdout
  case result of
    Left _ -> exitWith (ExitFailure 1)
    Right _ -> exitSuccess

runServer :: IO ()
runServer = do
  executable <- executablePath
  hSetBinaryMode stdin True
  hSetBinaryMode stdout True
  reader <- newLineReader stdin
  loop reader SNew executable

sendReply :: String -> IO ()
sendReply text = do
  result <- tryAny $ do
    BS.hPutStr stdout (utf8Encode (text ++ "\n"))
    hFlush stdout
  case result of
    Left _ -> protocolFailure
    Right _ -> pure ()

requireString :: Json.JValue -> String -> IO String
requireString value key = case Json.lookupKey value key of
  Just (Json.JString text) -> pure text
  _ -> protocolFailure

loop :: LineReader -> State -> Maybe FilePath -> IO ()
loop reader state executable = do
  status <- readLineBounded reader maxRpcLine
  case status of
    LineEof -> exitSuccess
    LineOverflow -> protocolFailure
    LineError -> protocolFailure
    LineOk bytes -> case utf8Decode bytes of
      Nothing -> protocolFailure
      Just text -> case Json.parseJson text of
        Just request@(Json.JObject _) -> handleRequest reader state executable request
        _ -> protocolFailure

handleRequest :: LineReader -> State -> Maybe FilePath -> Json.JValue -> IO ()
handleRequest reader state executable request = do
  jsonrpc <- requireString request "jsonrpc"
  if jsonrpc /= "2.0" then protocolFailure else pure ()
  method <- requireString request "method"
  case Json.lookupKey request "id" of
    Nothing -> do
      let nextState =
            if state == SInitialized && method == "notifications/initialized"
              then SReady
              else state
      loop reader nextState executable
    Just ident -> case ident of
      Json.JNumber _ _ -> dispatch reader state executable request method ident
      Json.JString _ -> dispatch reader state executable request method ident
      _ -> protocolFailure

dispatch :: LineReader -> State -> Maybe FilePath -> Json.JValue -> String -> Json.JValue -> IO ()
dispatch reader state executable request method ident = do
  reply <- case state of
    SNew -> do
      if method /= "initialize" then protocolFailure else pure ()
      params <- case Json.lookupKey request "params" of
        Just value@(Json.JObject _) -> pure value
        _ -> protocolFailure
      version <- requireString params "protocolVersion"
      case Json.lookupKey params "capabilities" of
        Just (Json.JObject _) -> pure ()
        _ -> protocolFailure
      clientInfo <- case Json.lookupKey params "clientInfo" of
        Just value@(Json.JObject _) -> pure value
        _ -> protocolFailure
      _ <- requireString clientInfo "name"
      _ <- requireString clientInfo "version"
      pure (initializeResult ident version)
    SInitialized -> protocolFailure
    SReady -> case method of
      "ping" ->
        pure $
          Json.encodeJValue $
            Json.JObject
              [ ("jsonrpc", Json.JString "2.0")
              , ("id", ident)
              , ("result", Json.JObject [])
              ]
      "tools/list" -> pure (toolsListResult ident)
      "tools/call" -> handleCall ident (Json.lookupKey request "params") executable
      _ -> pure (errorResult ident (-32601) "Method not found")
  sendReply reply
  let nextState = if state == SNew then SInitialized else state
  loop reader nextState executable

stringField :: Json.JValue -> String -> Maybe String
stringField value key = case Json.lookupKey value key of
  Just (Json.JString text) -> Just text
  _ -> Nothing

handleCall :: Json.JValue -> Maybe Json.JValue -> Maybe FilePath -> IO String
handleCall ident maybeParams executable =
  case maybeParams of
    Just params@(Json.JObject _) -> case stringField params "name" of
      Just "authorize" -> do
        policyResult <- case executable of
          Nothing -> pure Nothing
          Just exe -> loadPolicyForExe exe
        pure $ case policyResult of
          Nothing -> errorResult ident (-32603) "authorization unavailable"
          Just allow ->
            let arguments = fromMaybe (Json.JObject []) (Json.lookupKey params "arguments")
                toolName = fromMaybe "" (stringField arguments "tool_name")
                command = stringField arguments "command"
            in if permits allow toolName command
                 then permitResult ident
                 else denyResult ident (scopeMessage allow)
      _ -> pure (errorResult ident (-32602) "tool not found")
    _ -> pure (errorResult ident (-32602) "tool not found")
