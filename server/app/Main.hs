module Main (main) where

import Network.Wai.Handler.Warp (defaultSettings, runSettings, setPort)
import Network.Wai.Middleware.RequestLogger (logStdout)
import WpLike.Api (Env (..), application)
import WpLike.Config (Config (..), loadConfig)
import WpLike.Db (newDb)
import System.IO (BufferMode (..), hSetBuffering, stdout)

main :: IO ()
main = do
  hSetBuffering stdout LineBuffering
  config <- loadConfig
  db <- newDb config.db config.dbPoolSize
  app <- application Env {config, db}
  putStrLn ("wp-like-server listening on port " <> show config.httpPort)
  runSettings (setPort config.httpPort defaultSettings) (logStdout app)
