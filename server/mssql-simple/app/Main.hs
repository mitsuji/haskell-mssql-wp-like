module Main (main) where

import WpLike.Backend.MssqlSimple (newRepo)
import WpLike.Server (runServer)

main :: IO ()
main = runServer newRepo
