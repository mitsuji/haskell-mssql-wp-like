-- | HRR（relational-query）のバックエンド
--
-- * 読み取り: "WpLike.Backend.HRR.Read"（型付きのリレーション）
-- * 書き込み: "WpLike.Backend.HRR.Write"（型付きの INSERT / UPDATE / DELETE）
-- * セッションとパスワードの照合は、"WpLike.Backend.HDBC" のストアドの呼び出しをそのまま使う。
-- * 接続プールとトランザクションは "WpLike.Backend.HDBC.Db"（1 回の操作を 1 つのトランザクションで）。
-- * 接続ユーザーは、テーブルへ直接書き込める app_writer_role のメンバー（既定 wp_like_writer）。
module WpLike.Backend.HRR (newRepo) where

import WpLike.Backend.HDBC (repoWith)
import WpLike.Backend.HDBC.Db (newDb, withTransaction)
import WpLike.Backend.HRR.Read (hrrReads)
import WpLike.Backend.HRR.Write qualified as W
import WpLike.Config (Config (..))
import WpLike.Repo (Repo (..))

newRepo :: Config -> IO Repo
newRepo config = do
  db <- newDb config.db config.dbPoolSize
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
