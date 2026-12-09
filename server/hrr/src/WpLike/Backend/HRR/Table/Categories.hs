{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}

-- | Table app.categories
--
-- Columns are written by hand (defineTableFromDB is not used because it needs a DB connection at compile time).
-- Column types match HDBC-mssql value types: int -> Int32, bit -> Bool, datetime2 -> LocalTime,
-- nvarchar / varchar -> Text.
module WpLike.Backend.HRR.Table.Categories where

import Data.Int (Int32)
import Data.Text (Text)
import Data.Time (LocalTime)
import Database.HDBC.Query.TH (defineTableDefault)
import Database.Relational.Schema.SQLServer (config)
import GHC.Generics (Generic)

$( defineTableDefault
    config
    "app"
    "categories"
    [ ("category_id", [t|Int32|])
    , ("name", [t|Text|])
    , ("slug", [t|Text|])
    , ("description", [t|Maybe Text|])
    , ("created_at", [t|LocalTime|])
    , ("updated_at", [t|LocalTime|])
    ]
    [''Show, ''Generic]
    [0]
    (Just 0)
 )
