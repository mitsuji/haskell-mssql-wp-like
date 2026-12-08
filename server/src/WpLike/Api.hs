-- | HTTP API（JSON）と静的ファイルの配信
--
-- 認証はクッキー (wp_like_session, HttpOnly, SameSite=Lax) のセッション。
-- エンドポイントの一覧は ../README.md を参照。
module WpLike.Api
  ( Env (..)
  , application
  ) where

import Control.Exception (SomeException, fromException)
import Control.Monad (unless, when)
import Control.Monad.IO.Class (liftIO)
import Data.Aeson (object, (.=))
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as BC
import Data.Char (toLower)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (addUTCTime)
import Database.MSSQLServer.Query (SqlError)
import Network.HTTP.Types (methodGet, methodHead, status200, status201, status204, status403)
import Network.Wai (Application, Middleware, Request (..), mapResponseHeaders, responseLBS)
import Network.Wai.Middleware.Static (addBase, noDots, staticPolicy, (>->))
import WpLike.Auth
import WpLike.Config (Config (..))
import WpLike.Db (Db, ping)
import WpLike.Error
import WpLike.Model
import WpLike.Repo qualified as Repo
import System.Directory (doesDirectoryExist, doesFileExist)
import System.FilePath ((</>))
import System.IO (hPutStrLn, stderr)
import Web.Cookie (SetCookie (..), defaultSetCookie, sameSiteLax)
import Web.Scotty
  ( ActionM
  , Handler (..)
  , ScottyException (..)
  , ScottyM
  , defaultHandler
  , delete
  , file
  , get
  , json
  , jsonData
  , middleware
  , pathParam
  , post
  , put
  , queryParamMaybe
  , request
  , scottyApp
  , setHeader
  , setMaxRequestBodySize
  , status
  , throw
  )
import Web.Scotty qualified as S
import Web.Scotty.Cookie (getCookie, setCookie)

data Env = Env
  { config :: Config
  , db :: Db
  }

application :: Env -> IO Application
application env = do
  hasStatic <- doesDirectoryExist env.config.staticDir
  scottyApp (routes env hasStatic)

sessionCookieName :: ByteString
sessionCookieName = "wp_like_session"

------------------------------------------------------------------------------
-- ルーティング

routes :: Env -> Bool -> ScottyM ()
routes env hasStatic = do
  middleware securityHeaders
  middleware checkOrigin
  when hasStatic $ middleware (staticPolicy (noDots >-> addBase env.config.staticDir))
  setMaxRequestBodySize 4096 -- KB
  defaultHandler (Handler errorHandler)

  get "/api/health" $ do
    liftIO (ping env.db)
    json (object ["status" .= ("ok" :: Text)])

  -- 認証 -------------------------------------------------------------------

  post "/api/auth/login" $ do
    r <- jsonData :: ActionM LoginReq
    found <- liftIO (Repo.userGetAuth env.db r.login)
    user <- case found of
      Just (AuthUser u hash) | u.isActive && verifyPassword r.password hash -> pure u
      Just _ -> loginFailed
      Nothing -> do
        _ <- pure $! verifyDummyPassword r.password
        loginFailed
    startSession env user
    json user

  post "/api/auth/logout" $ do
    session <- currentSession env
    mapM_ (liftIO . Repo.sessionDelete env.db . fst) session
    clearSessionCookie env
    status status204

  get "/api/auth/me" $ requireUser env >>= json

  -- 自分のパスワードの変更。ほかの端末のセッションはすべて無効になる
  put "/api/auth/password" $ do
    user <- requireUser env
    r <- jsonData :: ActionM ChangePasswordReq
    validatePassword r.newPassword
    found <- liftIO (Repo.userGetAuth env.db user.loginName)
    case found of
      Just (AuthUser _ hash) | verifyPassword r.currentPassword hash -> pure ()
      _ -> throw (badRequest "current password is incorrect.")
    newHash <- liftIO (hashPassword r.newPassword)
    liftIO (Repo.userSetPassword env.db user.userId newHash)
    startSession env user
    status status204

  -- 公開側 -----------------------------------------------------------------

  get "/api/posts" $ do
    category <- queryParamMaybe "category"
    (page, perPage) <- paging 10
    (items, total) <- liftIO (Repo.postListPublished env.db category ((page - 1) * perPage) perPage)
    json Page {items, total, page, perPage}

  get "/api/posts/:slug" $ do
    slug <- pathParam "slug"
    liftIO (Repo.postGetPublished env.db slug) >>= orNotFound "post not found." >>= json

  get "/api/categories" $ liftIO (Repo.categoryList env.db) >>= json

  -- 管理画面: 記事（ログインユーザー。編集・削除の可否はストアドが判定する）

  get "/api/admin/posts" $ do
    _ <- requireUser env
    st <- queryParamMaybe "status" >>= traverse (parseParam "status" parseStatusParam)
    authorId <- queryParamMaybe "author_id"
    categoryId <- queryParamMaybe "category_id"
    search <- queryParamMaybe "search"
    (page, perPage) <- paging 20
    let f = Repo.PostListFilter {status = st, authorId, categoryId, search}
    (items, total) <- liftIO (Repo.postList env.db f ((page - 1) * perPage) perPage)
    json Page {items, total, page, perPage}

  get "/api/admin/posts/:id" $ do
    _ <- requireUser env
    pid <- pathParam "id"
    liftIO (Repo.postGet env.db pid) >>= orNotFound "post not found." >>= json

  post "/api/admin/posts" $ do
    user <- requireUser env
    r <- jsonData
    created <- liftIO (Repo.postCreate env.db user.userId r)
    status status201
    json created

  put "/api/admin/posts/:id" $ do
    user <- requireUser env
    pid <- pathParam "id"
    r <- jsonData
    liftIO (Repo.postUpdate env.db user.userId pid r) >>= json

  delete "/api/admin/posts/:id" $ do
    user <- requireUser env
    pid <- pathParam "id"
    liftIO (Repo.postDelete env.db user.userId pid)
    status status204

  -- 管理画面: カテゴリ（参照はログインユーザー、変更は admin / editor）

  get "/api/admin/categories" $ requireUser env >> liftIO (Repo.categoryList env.db) >>= json

  post "/api/admin/categories" $ do
    requireRole env [Admin, Editor]
    r <- jsonData
    created <- liftIO (Repo.categoryCreate env.db r)
    status status201
    json created

  put "/api/admin/categories/:id" $ do
    requireRole env [Admin, Editor]
    cid <- pathParam "id"
    r <- jsonData
    liftIO (Repo.categoryUpdate env.db cid r) >>= json

  delete "/api/admin/categories/:id" $ do
    requireRole env [Admin, Editor]
    cid <- pathParam "id"
    liftIO (Repo.categoryDelete env.db cid)
    status status204

  -- 管理画面: ユーザー（admin のみ）

  get "/api/admin/users" $ do
    requireRole env [Admin]
    (page, perPage) <- paging 20
    (items, total) <- liftIO (Repo.userList env.db ((page - 1) * perPage) perPage)
    json Page {items, total, page, perPage}

  get "/api/admin/users/:id" $ do
    requireRole env [Admin]
    uid <- pathParam "id"
    liftIO (Repo.userGet env.db uid) >>= orNotFound "user not found." >>= json

  post "/api/admin/users" $ do
    requireRole env [Admin]
    r <- jsonData :: ActionM UserCreateReq
    validatePassword r.password
    hash <- liftIO (hashPassword r.password)
    created <- liftIO (Repo.userCreate env.db r hash)
    status status201
    json created

  put "/api/admin/users/:id" $ do
    requireRole env [Admin]
    uid <- pathParam "id"
    r <- jsonData
    liftIO (Repo.userUpdate env.db uid r) >>= json

  put "/api/admin/users/:id/password" $ do
    requireRole env [Admin]
    uid <- pathParam "id"
    r <- jsonData :: ActionM SetPasswordReq
    validatePassword r.password
    hash <- liftIO (hashPassword r.password)
    liftIO (Repo.userSetPassword env.db uid hash)
    status status204

  -- 記事を持つユーザーは ?reassign_to=<user_id> で記事の引き継ぎ先を指定する
  delete "/api/admin/users/:id" $ do
    requireRole env [Admin]
    uid <- pathParam "id"
    reassignTo <- queryParamMaybe "reassign_to"
    liftIO (Repo.userDelete env.db uid reassignTo)
    status status204

  -- それ以外: /api は 404、ほかの GET はクライアント (Vue Router の history モード) の index.html
  S.notFound $ do
    req <- request
    let index = env.config.staticDir </> "index.html"
    hasIndex <- liftIO (doesFileExist index)
    if take 1 (pathInfo req) /= ["api"] && requestMethod req `elem` [methodGet, methodHead] && hasIndex
      then do
        status status200
        setHeader "Content-Type" "text/html; charset=utf-8"
        setHeader "Cache-Control" "no-cache"
        file index
      else throw (notFound "not found.")

------------------------------------------------------------------------------
-- セッション

-- | 有効なセッションの (session_id, ユーザー)
currentSession :: Env -> ActionM (Maybe (ByteString, User))
currentSession env = do
  token <- getCookie (T.pack (BC.unpack sessionCookieName))
  case token >>= sessionIdFromToken of
    Nothing -> pure Nothing
    Just sid -> fmap (\(SessionUser u _) -> (sid, u)) <$> liftIO (Repo.sessionGetUser env.db sid)

requireUser :: Env -> ActionM User
requireUser env = currentSession env >>= maybe (throw (unauthorized "login required.")) (pure . snd)

requireRole :: Env -> [Role] -> ActionM ()
requireRole env roles = do
  user <- requireUser env
  unless (user.role `elem` roles) $ throw (forbidden "permission denied.")

-- | セッションを作り、クッキーを設定する
startSession :: Env -> User -> ActionM ()
startSession env user = do
  (token, sid) <- liftIO newSessionToken
  expires <- liftIO (Repo.sessionCreate env.db sid user.userId env.config.sessionTtlMinutes)
  setCookie
    (baseCookie env)
      { setCookieValue = BC.pack (T.unpack token)
      , setCookieExpires = Just expires
      }

clearSessionCookie :: Env -> ActionM ()
clearSessionCookie env =
  setCookie (baseCookie env) {setCookieExpires = Just (addUTCTime (-1) epoch), setCookieMaxAge = Just 0}
  where
    epoch = read "1970-01-01 00:00:00 UTC"

baseCookie :: Env -> SetCookie
baseCookie env =
  defaultSetCookie
    { setCookieName = sessionCookieName
    , setCookiePath = Just "/"
    , setCookieHttpOnly = True
    , setCookieSecure = env.config.cookieSecure
    , setCookieSameSite = Just sameSiteLax
    }

loginFailed :: ActionM a
loginFailed = throw (unauthorized "login or password is incorrect.")

validatePassword :: Text -> ActionM ()
validatePassword p =
  when (T.length p < minPasswordLength) $
    throw (badRequest ("password must be at least " <> T.pack (show minPasswordLength) <> " characters."))

------------------------------------------------------------------------------
-- 小物

-- | ?page=（1 から）&per_page=（1〜100）
paging :: Int -> ActionM (Int, Int)
paging defPerPage = do
  page <- fromMaybe 1 <$> queryParamMaybe "page"
  perPage <- fromMaybe defPerPage <$> queryParamMaybe "per_page"
  when (page < 1) $ throw (badRequest "page must be 1 or greater.")
  when (perPage < 1 || perPage > 100) $ throw (badRequest "per_page must be between 1 and 100.")
  pure (page, perPage)

parseStatusParam :: Text -> Maybe PostStatus
parseStatusParam = \case
  "draft" -> Just Draft
  "published" -> Just Published
  "private" -> Just Private
  _ -> Nothing

parseParam :: Text -> (Text -> Maybe a) -> Text -> ActionM a
parseParam name f v = maybe (throw (badRequest ("invalid " <> name <> ": " <> v))) pure (f v)

orNotFound :: Text -> Maybe a -> ActionM a
orNotFound msg = maybe (throw (notFound msg)) pure

------------------------------------------------------------------------------
-- エラー

errorHandler :: SomeException -> ActionM ()
errorHandler e
  | Just a <- fromException e = respond a
  | Just (s :: SqlError) <- fromException e = case fromSqlError s of
      Just a -> respond a
      Nothing -> unexpected
  | Just (s :: ScottyException) <- fromException e = case s of
      MalformedJSON _ m -> respond (badRequest ("malformed JSON: " <> m))
      FailedToParseJSON _ m -> respond (badRequest ("invalid request body: " <> m))
      FailedToParseParameter k v _ -> respond (badRequest ("invalid parameter " <> k <> ": " <> v))
      QueryParameterNotFound k -> respond (badRequest ("missing parameter: " <> k))
      RequestTooLarge -> respond (ApiError (toEnum 413) "payload_too_large" "request body is too large.")
      _ -> unexpected
  | otherwise = unexpected
  where
    unexpected = do
      liftIO (hPutStrLn stderr ("unexpected error: " <> show e))
      respond (internalError "internal server error.")

respond :: ApiError -> ActionM ()
respond a = status a.status >> json a

------------------------------------------------------------------------------
-- ミドルウェア

-- | 基本的なセキュリティヘッダー
securityHeaders :: Middleware
securityHeaders app req send = app req $ \res ->
  send $
    mapResponseHeaders
      ( <>
          [ ("X-Content-Type-Options", "nosniff")
          , ("X-Frame-Options", "DENY")
          , ("Referrer-Policy", "same-origin")
          ]
      )
      res

-- | 状態を変えるリクエスト (POST / PUT / PATCH / DELETE) は、Origin ヘッダーがあれば
-- 自分自身 (Host) と一致することを要求する。SameSite=Lax のクッキーに加えた CSRF 対策。
checkOrigin :: Middleware
checkOrigin app req send
  | requestMethod req `elem` [methodGet, methodHead, "OPTIONS"] = app req send
  | Just origin <- lookup "Origin" (requestHeaders req)
  , Just (lower (authority origin)) /= fmap lower (requestHeaderHost req) =
      send $
        responseLBS
          status403
          [("Content-Type", "application/json")]
          "{\"error\":\"forbidden\",\"message\":\"cross-origin request.\"}"
  | otherwise = app req send
  where
    -- "https://example.com:8080" -> "example.com:8080"
    authority o = case BC.breakSubstring "://" o of
      (_, rest) | not (BC.null rest) -> BC.drop 3 rest
      _ -> o
    lower = BC.map toLower
