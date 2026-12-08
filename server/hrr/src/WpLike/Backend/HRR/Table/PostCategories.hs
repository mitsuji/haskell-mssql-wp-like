{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}

-- | テーブル app.post_categories
--
-- 列は手で書く（defineTableFromDB はコンパイル時に DB への接続が要るので使わない）。
-- 列の型は HDBC-mssql の値の型に合わせる: int → Int32, bit → Bool, datetime2 → LocalTime,
-- nvarchar / varchar → Text。
module WpLike.Backend.HRR.Table.PostCategories where

import Data.Int (Int32)
import Database.HDBC.Query.TH (defineTableDefault)
import Database.Relational.Schema.SQLServer (config)
import GHC.Generics (Generic)

$( defineTableDefault
    config
    "app"
    "post_categories"
    [ ("post_id", [t|Int32|])
    , ("category_id", [t|Int32|])
    ]
    [''Show, ''Generic]
    [0, 1]
    Nothing
 )
