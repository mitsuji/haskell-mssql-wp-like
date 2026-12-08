-- | Server startup (called from each backend's Main)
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

-- | Read the settings, build the backend's 'Repo' and start the HTTP server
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
