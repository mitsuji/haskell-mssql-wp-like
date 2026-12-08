{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}

-- | テーブル app.users の書き込み用の定義（password_hash を含む）
--
-- 作成とパスワードの更新だけに使う。SELECT すると password_hash の DENY で失敗するので、
-- 読み取りには "WpLike.Backend.HRR.Table.Users" を使う。
-- 型の名前（Users）や列の名前は Users モジュールと同じなので、qualified で import する。
module WpLike.Backend.HRR.Table.UserAccounts where

import Data.Int (Int32)
import Data.Text (Text)
import Data.Time (LocalTime)
import Database.HDBC.Query.TH (defineTableDefault)
import Database.Relational.Schema.SQLServer (config)
import GHC.Generics (Generic)

$( defineTableDefault
    config
    "app"
    "users"
    [ ("user_id", [t|Int32|])
    , ("login_name", [t|Text|])
    , ("email", [t|Text|])
    , ("display_name", [t|Text|])
    , ("password_hash", [t|Text|])
    , ("role", [t|Text|])
    , ("is_active", [t|Bool|])
    , ("created_at", [t|LocalTime|])
    , ("updated_at", [t|LocalTime|])
    ]
    [''Show, ''Generic]
    [0]
    (Just 0)
 )
