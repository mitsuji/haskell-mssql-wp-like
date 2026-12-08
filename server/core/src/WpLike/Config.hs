{-# LANGUAGE NoFieldSelectors #-}
-- | 環境変数から読む設定
module WpLike.Config
  ( Config (..)
  , loadConfig
  ) where

import Control.Monad (filterM)
import Data.Char (toLower)
import Data.Maybe (fromMaybe)
import Database.MSSQLServer.Connection
  ( Authentication (..)
  , ConnectSettings (..)
  , defaultConnectSettings
  )
import System.Directory (doesDirectoryExist)
import System.Environment (lookupEnv)
import Text.Read (readMaybe)

data Config = Config
  { httpPort :: Int
    -- ^ WP_LIKE_PORT (既定 3000)
  , db :: ConnectSettings
    -- ^ WP_LIKE_DB_* から組み立てた接続設定
  , dbPoolSize :: Int
    -- ^ WP_LIKE_DB_POOL_SIZE (既定 10)
  , staticDir :: FilePath
    -- ^ WP_LIKE_STATIC_DIR。クライアント (Vue) の配置場所。
    -- 既定は ../client と ../../client のうち、あるほう（server/ と server/<バックエンド>/ のどちらで起動してもよい）
  , cookieSecure :: Bool
    -- ^ WP_LIKE_COOKIE_SECURE (既定 true)。HTTPS で配信しない開発環境だけ false にする
  , sessionTtlMinutes :: Int
    -- ^ WP_LIKE_SESSION_TTL_MINUTES (既定 20160 = 14 日)
  }

-- | 環境変数を読む。WP_LIKE_DB_PASSWORD がなければ失敗する。
--
-- * WP_LIKE_DB_HOST (既定 localhost) / WP_LIKE_DB_PORT (既定 1433)
-- * WP_LIKE_DB_NAME (既定 wp_like)
-- * WP_LIKE_DB_USER (既定 wp_like_web) / WP_LIKE_DB_PASSWORD (必須)
-- * WP_LIKE_DB_TRUST_SERVER_CERTIFICATE (既定 false)。自己署名証明書の開発用サーバーだけ true
loadConfig :: IO Config
loadConfig = do
  port <- envRead "WP_LIKE_PORT" 3000
  host <- envStr "WP_LIKE_DB_HOST" "localhost"
  dbPort <- envRead "WP_LIKE_DB_PORT" 1433
  dbName <- envStr "WP_LIKE_DB_NAME" "wp_like"
  user <- envStr "WP_LIKE_DB_USER" "wp_like_web"
  password <- lookupEnv "WP_LIKE_DB_PASSWORD" >>= maybe (fail "WP_LIKE_DB_PASSWORD is required") pure
  trust <- envBool "WP_LIKE_DB_TRUST_SERVER_CERTIFICATE" False
  poolSize <- envRead "WP_LIKE_DB_POOL_SIZE" 10
  static <- lookupEnv "WP_LIKE_STATIC_DIR" >>= maybe defaultStaticDir pure
  secure <- envBool "WP_LIKE_COOKIE_SECURE" True
  ttl <- envRead "WP_LIKE_SESSION_TTL_MINUTES" 20160
  pure
    Config
      { httpPort = port
      , db =
          defaultConnectSettings
            { csHost = host
            , csPort = dbPort
            , csDatabase = dbName
            , csAuthentication = SqlPassword user password
            , csTrustServerCertificate = trust
            , csApplicationName = "wp-like-server"
            , csCommandTimeout = Just 30
            }
      , dbPoolSize = poolSize
      , staticDir = static
      , cookieSecure = secure
      , sessionTtlMinutes = ttl
      }

defaultStaticDir :: IO FilePath
defaultStaticDir = do
  found <- filterM doesDirectoryExist ["../client", "../../client"]
  pure (case found of
    d : _ -> d
    [] -> "../client")

envStr :: String -> String -> IO String
envStr name def = fromMaybe def <$> lookupEnv name

envRead :: Read a => String -> a -> IO a
envRead name def =
  lookupEnv name >>= \case
    Nothing -> pure def
    Just s -> maybe (fail (name <> ": invalid value " <> show s)) pure (readMaybe s)

envBool :: String -> Bool -> IO Bool
envBool name def =
  lookupEnv name >>= \case
    Nothing -> pure def
    Just s -> case map toLower s of
      v | v `elem` ["1", "true", "yes", "on"] -> pure True
        | v `elem` ["0", "false", "no", "off"] -> pure False
      _ -> fail (name <> ": expected true or false, got " <> show s)
