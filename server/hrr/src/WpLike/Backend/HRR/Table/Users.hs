{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}

-- | テーブル app.users
--
-- password_hash は Web 用ログインから読めない（列の DENY）ので、ここには書かない。
-- SELECT は列を並べて書かれるので、ほかの列は読める。
--
-- 列は手で書く（defineTableFromDB はコンパイル時に DB への接続が要るので使わない）。
-- 列の型は HDBC-mssql の値の型に合わせる: int → Int32, bit → Bool, datetime2 → LocalTime,
-- nvarchar / varchar → Text。
module WpLike.Backend.HRR.Table.Users where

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
    , ("role", [t|Text|])
    , ("is_active", [t|Bool|])
    , ("created_at", [t|LocalTime|])
    , ("updated_at", [t|LocalTime|])
    ]
    [''Show, ''Generic]
    [0]
    (Just 0)
 )
