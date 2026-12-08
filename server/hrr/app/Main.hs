module Main (main) where

import WpLike.Backend.HRR (newRepo)
import WpLike.Server (runServer)

main :: IO ()
main = runServer newRepo
