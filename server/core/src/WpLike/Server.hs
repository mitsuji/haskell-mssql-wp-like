-- | サーバーの起動（各バックエンドの Main から呼ぶ）
module WpLike.Server
  ( runServer
  ) where

import Data.Text qualified as T
import Network.Wai.Handler.Warp (defaultSettings, runSettings, setPort)
import Network.Wai.Middleware.RequestLogger (logStdout)
import WpLike.Api (Env (..), application)
import WpLike.Config (Config (..), loadConfig)
import WpLike.Repo (Repo (..))
import System.IO (BufferMode (..), hSetBuffering, stdout)

-- | 設定を読み、バックエンドの 'Repo' を作って HTTP サーバーを起動する
runServer :: (Config -> IO Repo) -> IO ()
runServer newRepo = do
  hSetBuffering stdout LineBuffering
  config <- loadConfig
  repo <- newRepo config
  app <- application Env {config, repo}
  putStrLn
    ( "wp-like-server (" <> T.unpack repo.backendName <> ") listening on port "
        <> show config.httpPort
    )
  runSettings (setPort config.httpPort defaultSettings) (logStdout app)
