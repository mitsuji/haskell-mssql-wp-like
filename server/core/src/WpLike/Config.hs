{-# LANGUAGE NoFieldSelectors #-}
-- | Settings read from environment variables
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
    -- ^ WP_LIKE_PORT (default 3000)
  , db :: ConnectSettings
    -- ^ Connection settings built from WP_LIKE_DB_*
  , dbPoolSize :: Int
    -- ^ WP_LIKE_DB_POOL_SIZE (default 10)
  , staticDir :: FilePath
    -- ^ WP_LIKE_STATIC_DIR. Location of the client (Vue).
    -- Defaults to whichever of ../client and ../../client exists (so it can be started from either server/ or server/<backend>/)
  , cookieSecure :: Bool
    -- ^ WP_LIKE_COOKIE_SECURE (default true). Set to false only in development environments not served over HTTPS
  , sessionTtlMinutes :: Int
    -- ^ WP_LIKE_SESSION_TTL_MINUTES (default 20160 = 14 days)
  }

-- | Read environment variables. Fails if WP_LIKE_DB_PASSWORD is missing.
--
-- * WP_LIKE_DB_HOST (default localhost) / WP_LIKE_DB_PORT (default 1433)
-- * WP_LIKE_DB_NAME (default wp_like)
-- * WP_LIKE_DB_USER (default wp_like_web) / WP_LIKE_DB_PASSWORD (required)
-- * WP_LIKE_DB_TRUST_SERVER_CERTIFICATE (default false). true only for development servers with self-signed certificates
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
