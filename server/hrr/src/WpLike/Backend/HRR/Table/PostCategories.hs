{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}

-- | Table app.post_categories
--
-- Columns are written by hand (defineTableFromDB is not used because it needs a DB connection at compile time).
-- Column types match HDBC-mssql value types: int -> Int32, bit -> Bool, datetime2 -> LocalTime,
-- nvarchar / varchar -> Text.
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
