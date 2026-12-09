-- | HRR (relational-query) backend
--
-- * Reads: "WpLike.Backend.HRR.Read" (typed relations)
-- * Writes: "WpLike.Backend.HRR.Write" (typed INSERT / UPDATE / DELETE)
-- * Sessions and password verification reuse the stored procedure calls in "WpLike.Backend.HDBC" as is.
-- * Connection pool and transactions come from "WpLike.Backend.HDBC.Db" (one operation per transaction).
--   Connections are made with 'optLastInsertId', so an INSERT's generated id can be read with 'lastInsertId'.
-- * The connecting user is a member of app_writer_role, which can write tables directly (default wp_like_writer).
module WpLike.Backend.HRR (newRepo) where

import WpLike.Backend.HDBC (repoWith)
import Database.HDBC.MSSQL (defaultOptions, optLastInsertId)
import WpLike.Backend.HDBC.Db (newDbWith, withTransaction)
import WpLike.Backend.HRR.Read (hrrReads)
import WpLike.Backend.HRR.Write qualified as W
import WpLike.Config (Config (..))
import WpLike.Repo (Repo (..))

newRepo :: Config -> IO Repo
newRepo config = do
  db <- newDbWith defaultOptions {optLastInsertId = True} config.db config.dbPoolSize
  let tx = withTransaction db
  pure
    (repoWith "hrr" hrrReads db)
      { userCreate = \r h -> tx (\c -> W.userCreate c r h)
      , userUpdate = \i r -> tx (\c -> W.userUpdate c i r)
      , userSetPassword = \i h -> tx (\c -> W.userSetPassword c i h)
      , userDelete = \i r -> tx (\c -> W.userDelete c i r)
      , categoryCreate = \r -> tx (`W.categoryCreate` r)
      , categoryUpdate = \i r -> tx (\c -> W.categoryUpdate c i r)
      , categoryDelete = \i -> tx (`W.categoryDelete` i)
      , postCreate = \a r -> tx (\c -> W.postCreate c a r)
      , postUpdate = \a i r -> tx (\c -> W.postUpdate c a i r)
      , postDelete = \a i -> tx (\c -> W.postDelete c a i)
      }
