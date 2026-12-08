module Main (main) where

import WpLike.Backend.HDBC (newRepo)
import WpLike.Server (runServer)

main :: IO ()
main = runServer newRepo
