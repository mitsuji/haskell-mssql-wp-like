{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}

-- | Table app.users
--
-- password_hash cannot be read by the web login (column DENY), so it is not listed here.
-- SELECTs list columns explicitly, so the other columns can be read.
--
-- Columns are written by hand (defineTableFromDB is not used because it needs a DB connection at compile time).
-- Column types match HDBC-mssql value types: int -> Int32, bit -> Bool, datetime2 -> LocalTime,
-- nvarchar / varchar -> Text.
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
