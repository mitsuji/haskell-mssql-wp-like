{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}

-- | Write-side definition of table app.users (includes password_hash)
--
-- Used only for creating users and updating passwords. SELECTing it fails due to the DENY on password_hash, so
-- use "WpLike.Backend.HRR.Table.Users" for reads.
-- The type name (Users) and column names are the same as in the Users module, so import it qualified.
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
