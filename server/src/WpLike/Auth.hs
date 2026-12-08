-- | パスワードとセッショントークン
--
-- * パスワードは bcrypt (cost 12, @$2b$@)。初期データの admin も同じ形式。
-- * セッショントークンは 32 バイトの乱数を base64url にしたもの（クッキーの値）。
--   DB にはその SHA-256 だけを保存する（sessions.session_id）。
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

-- | 新しく設定するパスワードの最小の長さ
minPasswordLength :: Int
minPasswordLength = 8

hashPassword :: Text -> IO Text
hashPassword password = decodeLatin1 <$> (BCrypt.hashPassword 12 (encodeUtf8 password) :: IO ByteString)

verifyPassword :: Text -> Text -> Bool
verifyPassword password hash = BCrypt.validatePassword (encodeUtf8 password) (encodeUtf8 hash)

-- | 存在しないユーザーでログインされたときに、存在するときと同じだけ時間をかける
-- （応答時間からユーザーの有無を推測されないようにする）
verifyDummyPassword :: Text -> Bool
verifyDummyPassword password =
  BCrypt.validatePassword
    (encodeUtf8 password)
    ("$2b$12$eGuBe5cgNgmrOlTcB3xUc.d4j9cLq.5BKh5/FMb58cYxyBO8qu4dm" :: ByteString)

-- | 新しいセッション: (クッキーに入れるトークン, DB に保存する session_id)
newSessionToken :: IO (Text, ByteString)
newSessionToken = do
  raw <- getRandomBytes 32 :: IO ByteString
  pure (decodeLatin1 (convertToBase Base64URLUnpadded raw), sha256 raw)

-- | クッキーのトークンから session_id を求める（形式が不正なら 'Nothing'）
sessionIdFromToken :: Text -> Maybe ByteString
sessionIdFromToken token =
  case convertFromBase Base64URLUnpadded (encodeUtf8 token) :: Either String ByteString of
    Right raw | B.length raw == 32 -> Just (sha256 raw)
    _ -> Nothing

sha256 :: ByteString -> ByteString
sha256 = convert . hashWith SHA256
