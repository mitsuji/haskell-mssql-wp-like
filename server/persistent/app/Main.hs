module Main (main) where

import WpLike.Backend.Persistent (newRepo)
import WpLike.Server (runServer)

main :: IO ()
main = runServer newRepo
