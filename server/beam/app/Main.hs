module Main (main) where

import WpLike.Backend.Beam (newRepo)
import WpLike.Server (runServer)

main :: IO ()
main = runServer newRepo
