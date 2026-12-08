-- | Passwords and session tokens
--
-- * Passwords use bcrypt (cost 12, @$2b$@). The seed admin uses the same format.
-- * A session token is 32 random bytes encoded as base64url (the cookie value).
--   Only its SHA-256 is stored in the DB (sessions.session_id).
module WpLike.Auth
  ( hashPassword
  , verifyPassword
  , verifyDummyPassword
  , newSessionToken
  , sessionIdFromToken
  , minPasswordLength
  ) where

import Crypto.Hash (SHA256 (..), hashWith)
import Crypto.KDF.BCrypt qualified as BCrypt
import Crypto.Random (getRandomBytes)
import Data.ByteArray (convert)
import Data.ByteArray.Encoding (Base (Base64URLUnpadded), convertFromBase, convertToBase)
import Data.ByteString (ByteString)
import Data.ByteString qualified as B
import Data.Text (Text)
import Data.Text.Encoding (decodeLatin1, encodeUtf8)

-- | Minimum length of a newly set password
minPasswordLength :: Int
minPasswordLength = 8

hashPassword :: Text -> IO Text
hashPassword password = decodeLatin1 <$> (BCrypt.hashPassword 12 (encodeUtf8 password) :: IO ByteString)

verifyPassword :: Text -> Text -> Bool
verifyPassword password hash = BCrypt.validatePassword (encodeUtf8 password) (encodeUtf8 hash)

-- | When a login is attempted for a nonexistent user, take as long as for an existing one
-- (so that the existence of a user cannot be inferred from the response time)
verifyDummyPassword :: Text -> Bool
verifyDummyPassword password =
  BCrypt.validatePassword
    (encodeUtf8 password)
    ("$2b$12$eGuBe5cgNgmrOlTcB3xUc.d4j9cLq.5BKh5/FMb58cYxyBO8qu4dm" :: ByteString)

-- | A new session: (token to put in the cookie, session_id to store in the DB)
newSessionToken :: IO (Text, ByteString)
newSessionToken = do
  raw <- getRandomBytes 32 :: IO ByteString
  pure (decodeLatin1 (convertToBase Base64URLUnpadded raw), sha256 raw)

-- | Compute the session_id from the cookie token ('Nothing' if the format is invalid)
sessionIdFromToken :: Text -> Maybe ByteString
sessionIdFromToken token =
  case convertFromBase Base64URLUnpadded (encodeUtf8 token) :: Either String ByteString of
    Right raw | B.length raw == 32 -> Just (sha256 raw)
    _ -> Nothing

sha256 :: ByteString -> ByteString
sha256 = convert . hashWith SHA256
