-- MCP stdio wire helpers for the Haskell implementation (H0).
-- Messages are newline-delimited JSON-RPC 2.0 with the pinned Rust/SWI shapes.
module Protocol
  ( serverName
  , supportedVersions
  , versionSupported
  , negotiateVersion
  , initializeRequest
  , initializedNotification
  , callRequest
  , initializeResult
  , toolsListResult
  , permitResult
  , denyResult
  , errorResult
  ) where

import qualified Json

serverName :: String
serverName = "latchguard-haskell"

supportedVersions :: [String]
supportedVersions =
  [ "2024-11-05"
  , "2025-03-26"
  , "2025-06-18"
  , "2025-11-25"
  ]

versionSupported :: String -> Bool
versionSupported version = version `elem` supportedVersions

negotiateVersion :: String -> String
negotiateVersion version
  | versionSupported version = version
  | otherwise = "2025-11-25"

numId :: Integer -> Json.JValue
numId value = Json.JNumber (show value) (Just value)

initializeRequest :: String -> String
initializeRequest clientName =
  Json.encodeJValue $
    Json.JObject
      [ ("jsonrpc", Json.JString "2.0")
      , ("id", numId 0)
      , ("method", Json.JString "initialize")
      , ( "params"
        , Json.JObject
            [ ("protocolVersion", Json.JString "2025-11-25")
            , ("capabilities", Json.JObject [])
            , ( "clientInfo"
              , Json.JObject
                  [ ("name", Json.JString clientName)
                  , ("version", Json.JString "0.2.0")
                  ]
              )
            ]
        )
      ]

initializedNotification :: String
initializedNotification =
  Json.encodeJValue $
    Json.JObject
      [ ("jsonrpc", Json.JString "2.0")
      , ("method", Json.JString "notifications/initialized")
      ]

-- | tools/call authorize. The command keeps its decoded JSON value, so a
-- non-string command is forwarded unchanged and denied by the service.
callRequest :: String -> Maybe Json.JValue -> String
callRequest toolName command =
  Json.encodeJValue $
    Json.JObject
      [ ("jsonrpc", Json.JString "2.0")
      , ("id", numId 1)
      , ("method", Json.JString "tools/call")
      , ( "params"
        , Json.JObject
            [ ("name", Json.JString "authorize")
            , ("arguments", Json.JObject arguments)
            ]
        )
      ]
  where
    arguments =
      ("tool_name", Json.JString toolName)
        : case command of
          Just value -> [("command", value)]
          Nothing -> []

initializeResult :: Json.JValue -> String -> String
initializeResult ident requestedVersion =
  Json.encodeJValue $
    Json.JObject
      [ ("jsonrpc", Json.JString "2.0")
      , ("id", ident)
      , ( "result"
        , Json.JObject
            [ ("protocolVersion", Json.JString (negotiateVersion requestedVersion))
            , ("capabilities", Json.JObject [("tools", Json.JObject [])])
            , ( "serverInfo"
              , Json.JObject
                  [ ("name", Json.JString serverName)
                  , ("version", Json.JString "0.2.0")
                  ]
              )
            ]
        )
      ]

toolsListResult :: Json.JValue -> String
toolsListResult ident =
  Json.encodeJValue $
    Json.JObject
      [ ("jsonrpc", Json.JString "2.0")
      , ("id", ident)
      , ( "result"
        , Json.JObject
            [ ( "tools"
              , Json.JArray
                  [ Json.JObject
                      [ ("name", Json.JString "authorize")
                      , ( "description"
                        , Json.JString "Check a proposed tool request against the local operator policy."
                        )
                      , ( "inputSchema"
                        , Json.JObject
                            [ ( "$schema"
                              , Json.JString "https://json-schema.org/draft/2020-12/schema"
                              )
                            , ("type", Json.JString "object")
                            , ( "properties"
                              , Json.JObject
                                  [ ("tool_name", Json.JObject [("default", Json.JNull)])
                                  , ("command", Json.JObject [("default", Json.JNull)])
                                  ]
                              )
                            ]
                        )
                      ]
                  ]
              )
            ]
        )
      ]

textResult :: Json.JValue -> String -> String
textResult ident text =
  Json.encodeJValue $
    Json.JObject
      [ ("jsonrpc", Json.JString "2.0")
      , ("id", ident)
      , ( "result"
        , Json.JObject
            [ ( "content"
              , Json.JArray
                  [ Json.JObject
                      [ ("type", Json.JString "text")
                      , ("text", Json.JString text)
                      ]
                  ]
              )
            , ("isError", Json.JBool False)
            ]
        )
      ]

permitResult :: Json.JValue -> String
permitResult ident = textResult ident "{}"

denyResult :: Json.JValue -> String -> String
denyResult ident reason =
  textResult ident $
    Json.encodeJValue $
      Json.JObject
        [ ( "hookSpecificOutput"
          , Json.JObject
              [ ("hookEventName", Json.JString "PreToolUse")
              , ("permissionDecision", Json.JString "deny")
              , ("permissionDecisionReason", Json.JString reason)
              ]
          )
        ]

errorResult :: Json.JValue -> Int -> String -> String
errorResult ident code message =
  Json.encodeJValue $
    Json.JObject
      [ ("jsonrpc", Json.JString "2.0")
      , ("id", ident)
      , ( "error"
        , Json.JObject
            [ ("code", Json.JNumber (show code) (Just (fromIntegral code)))
            , ("message", Json.JString message)
            ]
        )
      ]
