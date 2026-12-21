-- Strict UTF-8 (RFC 3629) for the Haskell implementation (H0).
-- No external packages: only base and bytestring.
module Utf8
  ( utf8Decode
  , utf8Encode
  ) where

import Control.Monad (guard)
import Data.Bits ((.&.), (.|.), shiftL)
import Data.Char (chr, ord)
import Data.Word (Word8)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Lazy as BL

-- | Decodes strict UTF-8. Rejects overlong forms, surrogates, values above
-- U+10FFFF and truncated sequences.
utf8Decode :: BS.ByteString -> Maybe String
utf8Decode bytes = go 0 []
  where
    len = BS.length bytes
    at = BS.index bytes
    go i acc
      | i >= len = Just (reverse acc)
      | otherwise = do
          (size, value) <- decodeOne at len i
          go (i + size) (value : acc)

decodeOne :: (Int -> Word8) -> Int -> Int -> Maybe (Int, Char)
decodeOne at len i
  | b0 < 0x80 = Just (1, chr (fromIntegral b0))
  | b0 >= 0xC2 && b0 <= 0xDF = do
      guard (i + 1 < len)
      let b1 = at (i + 1)
      guard (b1 >= 0x80 && b1 <= 0xBF)
      let cp = (fromIntegral (b0 .&. 0x1F) `shiftL` 6) .|. fromIntegral (b1 .&. 0x3F)
      pure (2, chr cp)
  | b0 >= 0xE0 && b0 <= 0xEF = do
      guard (i + 2 < len)
      let b1 = at (i + 1)
          b2 = at (i + 2)
      guard (b1 >= 0x80 && b1 <= 0xBF)
      guard (b2 >= 0x80 && b2 <= 0xBF)
      guard (not (b0 == 0xE0 && b1 < 0xA0))
      guard (not (b0 == 0xED && b1 > 0x9F))
      let cp =
            (fromIntegral (b0 .&. 0x0F) `shiftL` 12)
              .|. (fromIntegral (b1 .&. 0x3F) `shiftL` 6)
              .|. fromIntegral (b2 .&. 0x3F)
      pure (3, chr cp)
  | b0 >= 0xF0 && b0 <= 0xF4 = do
      guard (i + 3 < len)
      let b1 = at (i + 1)
          b2 = at (i + 2)
          b3 = at (i + 3)
      guard (b1 >= 0x80 && b1 <= 0xBF)
      guard (b2 >= 0x80 && b2 <= 0xBF)
      guard (b3 >= 0x80 && b3 <= 0xBF)
      guard (not (b0 == 0xF0 && b1 < 0x90))
      guard (not (b0 == 0xF4 && b1 > 0x8F))
      let cp =
            (fromIntegral (b0 .&. 0x07) `shiftL` 18)
              .|. (fromIntegral (b1 .&. 0x3F) `shiftL` 12)
              .|. (fromIntegral (b2 .&. 0x3F) `shiftL` 6)
              .|. fromIntegral (b3 .&. 0x3F)
      pure (4, chr cp)
  | otherwise = Nothing
  where
    b0 = at i

-- | Encodes a String as UTF-8 bytes.
utf8Encode :: String -> BS.ByteString
utf8Encode text = BL.toStrict (B.toLazyByteString (foldMap encodeChar text))

encodeChar :: Char -> B.Builder
encodeChar c
  | cp < 0x80 = B.word8 (fromIntegral cp)
  | cp < 0x800 =
      B.word8 (fromIntegral (0xC0 .|. (cp `div` 0x40)))
        <> B.word8 (fromIntegral (0x80 .|. (cp .&. 0x3F)))
  | cp < 0x10000 =
      B.word8 (fromIntegral (0xE0 .|. (cp `div` 0x1000)))
        <> B.word8 (fromIntegral (0x80 .|. ((cp `div` 0x40) .&. 0x3F)))
        <> B.word8 (fromIntegral (0x80 .|. (cp .&. 0x3F)))
  | otherwise =
      B.word8 (fromIntegral (0xF0 .|. (cp `div` 0x40000)))
        <> B.word8 (fromIntegral (0x80 .|. ((cp `div` 0x1000) .&. 0x3F)))
        <> B.word8 (fromIntegral (0x80 .|. ((cp `div` 0x40) .&. 0x3F)))
        <> B.word8 (fromIntegral (0x80 .|. (cp .&. 0x3F)))
  where
    cp = ord c
