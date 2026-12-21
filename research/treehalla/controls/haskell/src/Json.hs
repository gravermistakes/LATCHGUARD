-- Strict JSON (RFC 8259) for the Haskell implementation (H0).
--
-- Duplicate object keys are rejected everywhere, numbers keep their raw
-- lexeme, and integers carry an exact Integer value when the lexeme has no
-- fraction or exponent. Depth is bounded at 128.
module Json
  ( JValue (..)
  , parseJson
  , encodeJValue
  , encodeJsonString
  , lookupKey
  ) where

import Data.Char (chr, digitToInt, isHexDigit, ord)
import Data.List (intercalate)
import qualified Data.Set as Set

data JValue
  = JNull
  | JBool Bool
  | JNumber String (Maybe Integer)
  | JString String
  | JArray [JValue]
  | JObject [(String, JValue)]
  deriving (Eq, Show)

maxDepth :: Int
maxDepth = 128

-- | Parses exactly one JSON value with only JSON whitespace around it.
parseJson :: String -> Maybe JValue
parseJson input = do
  (value, rest) <- parseValue 0 (dropWs input)
  if null (dropWs rest) then Just value else Nothing

dropWs :: String -> String
dropWs = dropWhile (`elem` " \t\n\r")

parseValue :: Int -> String -> Maybe (JValue, String)
parseValue depth rawInput = case dropWs rawInput of
  ('{' : rest) -> parseObject depth rest
  ('[' : rest) -> parseArray depth rest
  ('"' : rest) -> do
    (value, remaining) <- parseStringBody rest
    pure (JString value, remaining)
  ('t' : 'r' : 'u' : 'e' : rest) -> Just (JBool True, rest)
  ('f' : 'a' : 'l' : 's' : 'e' : rest) -> Just (JBool False, rest)
  ('n' : 'u' : 'l' : 'l' : rest) -> Just (JNull, rest)
  (c : _) | c == '-' || isAsciiDigit c -> parseNumber (dropWs rawInput)
  _ -> Nothing

isAsciiDigit :: Char -> Bool
isAsciiDigit c = c >= '0' && c <= '9'

parseNumber :: String -> Maybe (JValue, String)
parseNumber input = do
  let (sign, afterSign) = case input of
        ('-' : rest) -> ("-", rest)
        _ -> ("", input)
  (integerPart, afterInteger) <- case afterSign of
    ('0' : next : _) | isAsciiDigit next -> Nothing
    ('0' : rest) -> Just ("0", rest)
    (c : rest) | c >= '1' && c <= '9' ->
      let (digits, remaining) = span isAsciiDigit rest
      in Just (c : digits, remaining)
    _ -> Nothing
  (fraction, afterFraction) <- case afterInteger of
    ('.' : c : rest) | isAsciiDigit c ->
      let (digits, remaining) = span isAsciiDigit rest
      in Just ('.' : c : digits, remaining)
    ('.' : _) -> Nothing
    _ -> Just ("", afterInteger)
  (exponentPart, afterExponent) <- case afterFraction of
    (e : rest) | e == 'e' || e == 'E' ->
      let (expSign, afterSign2) = case rest of
            (s : r) | s == '+' || s == '-' -> ([s], r)
            _ -> ("", rest)
          (digits, remaining) = span isAsciiDigit afterSign2
      in if null digits then Nothing else Just (e : expSign ++ digits, remaining)
    _ -> Just ("", afterFraction)
  case afterExponent of
    (next : _) | isAsciiDigit next -> Nothing
    _ -> do
      let raw = sign ++ integerPart ++ fraction ++ exponentPart
          -- Avoid unbounded integer conversion on very long digit strings;
          -- only small integer lexemes can be relevant to version or ids.
          intValue =
            if null fraction && null exponentPart && length integerPart <= 19
              then case reads raw :: [(Integer, String)] of
                [(n, "")] -> Just n
                _ -> Nothing
              else Nothing
      pure (JNumber raw intValue, afterExponent)

-- | Parses the body of a string after the opening quote.
parseStringBody :: String -> Maybe (String, String)
parseStringBody = go []
  where
    go _ [] = Nothing
    go acc ('"' : rest) = Just (reverse acc, rest)
    go _ (c : _) | ord c < 0x20 = Nothing
    go acc ('\\' : rest) = case rest of
      ('"' : r) -> go ('"' : acc) r
      ('\\' : r) -> go ('\\' : acc) r
      ('/' : r) -> go ('/' : acc) r
      ('b' : r) -> go ('\b' : acc) r
      ('f' : r) -> go ('\f' : acc) r
      ('n' : r) -> go ('\n' : acc) r
      ('r' : r) -> go ('\r' : acc) r
      ('t' : r) -> go ('\t' : acc) r
      ('u' : r) -> do
        (unit, r1) <- readHex4 r
        if unit >= 0xD800 && unit <= 0xDBFF
          then case r1 of
            ('\\' : 'u' : r2) -> do
              (low, r3) <- readHex4 r2
              if low < 0xDC00 || low > 0xDFFF
                then Nothing
                else
                  let cp = 0x10000 + ((unit - 0xD800) * 0x400) + (low - 0xDC00)
                  in go (chr cp : acc) r3
            _ -> Nothing
          else
            if unit >= 0xDC00 && unit <= 0xDFFF
              then Nothing
              else go (chr unit : acc) r1
      _ -> Nothing
    go acc (c : rest) = go (c : acc) rest

readHex4 :: String -> Maybe (Int, String)
readHex4 (a : b : c : d : rest)
  | all isHexDigit [a, b, c, d] =
      let value = ((digitToInt a * 16 + digitToInt b) * 16 + digitToInt c) * 16 + digitToInt d
      in Just (value, rest)
readHex4 _ = Nothing

parseArray :: Int -> String -> Maybe (JValue, String)
parseArray depth input = do
  if depth >= maxDepth then Nothing else do
    case dropWs input of
      (']' : rest) -> Just (JArray [], rest)
      start -> do
        (items, rest) <- loop [] start
        pure (JArray (reverse items), rest)
  where
    loop acc s = do
      (item, r1) <- parseValue (depth + 1) s
      case dropWs r1 of
        (',' : r2) -> loop (item : acc) r2
        (']' : r2) -> Just (item : acc, r2)
        _ -> Nothing

parseObject :: Int -> String -> Maybe (JValue, String)
parseObject depth input = do
  if depth >= maxDepth then Nothing else do
    case dropWs input of
      ('}' : rest) -> Just (JObject [], rest)
      start -> do
        (members, rest) <- loop Set.empty [] start
        pure (JObject (reverse members), rest)
  where
    loop seen acc s = case dropWs s of
      ('"' : r1) -> do
        (key, r2) <- parseStringBody r1
        if Set.member key seen then Nothing else do
          case dropWs r2 of
            (':' : r3) -> do
              (value, r4) <- parseValue (depth + 1) r3
              let seen' = Set.insert key seen
                  acc' = (key, value) : acc
              case dropWs r4 of
                (',' : r5) -> loop seen' acc' r5
                ('}' : r5) -> Just (acc', r5)
                _ -> Nothing
            _ -> Nothing
      _ -> Nothing

-- | Looks up a member of a JObject.
lookupKey :: JValue -> String -> Maybe JValue
lookupKey (JObject members) key = lookup key members
lookupKey _ _ = Nothing

-- | JSON-escapes a string, including the surrounding quotes.
encodeJsonString :: String -> String
encodeJsonString text = '"' : concatMap escapeChar text ++ "\""
  where
    escapeChar c = case c of
      '"' -> "\\\""
      '\\' -> "\\\\"
      '\b' -> "\\b"
      '\f' -> "\\f"
      '\n' -> "\\n"
      '\r' -> "\\r"
      '\t' -> "\\t"
      _ | ord c < 0x20 -> "\\u" ++ pad4 (hex (ord c))
        | otherwise -> [c]
    pad4 h = replicate (4 - length h) '0' ++ h
    hex 0 = "0"
    hex n = go n ""
      where
        go 0 acc = acc
        go m acc = go (m `div` 16) ("0123456789abcdef" !! (m `mod` 16) : acc)

-- | Serializes a JValue with deterministic member order.
encodeJValue :: JValue -> String
encodeJValue value = case value of
  JNull -> "null"
  JBool True -> "true"
  JBool False -> "false"
  JNumber raw _ -> raw
  JString text -> encodeJsonString text
  JArray items -> "[" ++ intercalate "," (map encodeJValue items) ++ "]"
  JObject members ->
    "{"
      ++ intercalate
        ","
        [encodeJsonString key ++ ":" ++ encodeJValue member | (key, member) <- members]
      ++ "}"
