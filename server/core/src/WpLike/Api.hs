-- | HTTP API (JSON) and static file serving
--
-- Authentication uses a cookie session (wp_like_session, HttpOnly, SameSite=Lax).
-- See ../README.md for the list of endpoints.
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
import Network.HTTP.Types (methodGet, methodHead, status200, status201, status204, status403)
import Network.Wai (Application, Middleware, Request (..), mapResponseHeaders, responseLBS)
import Network.Wai.Middleware.Static (addBase, noDots, staticPolicy, (>->))
import WpLike.Auth
import WpLike.Config (Config (..))
import WpLike.Error
import WpLike.Model
import WpLike.Repo (PostListFilter (..), Repo (..))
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
  , repo :: Repo
    -- ^ DB access (implemented per backend)
  }

application :: Env -> IO Application
application env = do
  hasStatic <- doesDirectoryExist env.config.staticDir
  scottyApp (routes env hasStatic)

sessionCookieName :: ByteString
sessionCookieName = "wp_like_session"

------------------------------------------------------------------------------
-- Routing

routes :: Env -> Bool -> ScottyM ()
routes env hasStatic = do
  middleware securityHeaders
  middleware checkOrigin
  when hasStatic $ middleware (staticPolicy (noDots >-> addBase env.config.staticDir))
  setMaxRequestBodySize 4096 -- KB
  defaultHandler (Handler (errorHandler env))

  get "/api/health" $ do
    liftIO env.repo.ping
    json (object ["status" .= ("ok" :: Text), "backend" .= env.repo.backendName])

  -- Authentication -----------------------------------------------------------

  post "/api/auth/login" $ do
    r <- jsonData :: ActionM LoginReq
    found <- liftIO (env.repo.userGetAuth r.login)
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
    mapM_ (liftIO . env.repo.sessionDelete . fst) session
    clearSessionCookie env
    status status204

  get "/api/auth/me" $ requireUser env >>= json

  -- Change your own password. All sessions on other devices are invalidated
  put "/api/auth/password" $ do
    user <- requireUser env
    r <- jsonData :: ActionM ChangePasswordReq
    validatePassword r.newPassword
    found <- liftIO (env.repo.userGetAuth user.loginName)
    case found of
      Just (AuthUser _ hash) | verifyPassword r.currentPassword hash -> pure ()
      _ -> throw (badRequest "current password is incorrect.")
    newHash <- liftIO (hashPassword r.newPassword)
    liftIO (env.repo.userSetPassword user.userId newHash)
    startSession env user
    status status204

  -- Public side --------------------------------------------------------------

  get "/api/posts" $ do
    category <- queryParamMaybe "category"
    (page, perPage) <- paging 10
    (items, total) <- liftIO (env.repo.postListPublished category ((page - 1) * perPage) perPage)
    json Page {items, total, page, perPage}

  get "/api/posts/:slug" $ do
    slug <- pathParam "slug"
    liftIO (env.repo.postGetPublished slug) >>= orNotFound "post not found." >>= json

  get "/api/categories" $ liftIO (env.repo.categoryList) >>= json

  -- Admin: posts (logged-in users; the stored procedure decides whether a post can be edited or deleted)

  get "/api/admin/posts" $ do
    _ <- requireUser env
    st <- queryParamMaybe "status" >>= traverse (parseParam "status" parseStatusParam)
    authorId <- queryParamMaybe "author_id"
    categoryId <- queryParamMaybe "category_id"
    search <- queryParamMaybe "search"
    (page, perPage) <- paging 20
    let f = PostListFilter {status = st, authorId, categoryId, search}
    (items, total) <- liftIO (env.repo.postList f ((page - 1) * perPage) perPage)
    json Page {items, total, page, perPage}

  get "/api/admin/posts/:id" $ do
    _ <- requireUser env
    pid <- pathParam "id"
    liftIO (env.repo.postGet pid) >>= orNotFound "post not found." >>= json

  post "/api/admin/posts" $ do
    user <- requireUser env
    r <- jsonData
    created <- liftIO (env.repo.postCreate user.userId r)
    status status201
    json created

  put "/api/admin/posts/:id" $ do
    user <- requireUser env
    pid <- pathParam "id"
    r <- jsonData
    liftIO (env.repo.postUpdate user.userId pid r) >>= json

  delete "/api/admin/posts/:id" $ do
    user <- requireUser env
    pid <- pathParam "id"
    liftIO (env.repo.postDelete user.userId pid)
    status status204

  -- Admin: categories (logged-in users can read; admin / editor can modify)

  get "/api/admin/categories" $ requireUser env >> liftIO (env.repo.categoryList) >>= json

  post "/api/admin/categories" $ do
    requireRole env [Admin, Editor]
    r <- jsonData
    created <- liftIO (env.repo.categoryCreate r)
    status status201
    json created

  put "/api/admin/categories/:id" $ do
    requireRole env [Admin, Editor]
    cid <- pathParam "id"
    r <- jsonData
    liftIO (env.repo.categoryUpdate cid r) >>= json

  delete "/api/admin/categories/:id" $ do
    requireRole env [Admin, Editor]
    cid <- pathParam "id"
    liftIO (env.repo.categoryDelete cid)
    status status204

  -- Admin: users (admin only)

  get "/api/admin/users" $ do
    requireRole env [Admin]
    (page, perPage) <- paging 20
    (items, total) <- liftIO (env.repo.userList ((page - 1) * perPage) perPage)
    json Page {items, total, page, perPage}

  get "/api/admin/users/:id" $ do
    requireRole env [Admin]
    uid <- pathParam "id"
    liftIO (env.repo.userGet uid) >>= orNotFound "user not found." >>= json

  post "/api/admin/users" $ do
    requireRole env [Admin]
    r <- jsonData :: ActionM UserCreateReq
    validatePassword r.password
    hash <- liftIO (hashPassword r.password)
    created <- liftIO (env.repo.userCreate r hash)
    status status201
    json created

  put "/api/admin/users/:id" $ do
    requireRole env [Admin]
    uid <- pathParam "id"
    r <- jsonData
    liftIO (env.repo.userUpdate uid r) >>= json

  put "/api/admin/users/:id/password" $ do
    requireRole env [Admin]
    uid <- pathParam "id"
    r <- jsonData :: ActionM SetPasswordReq
    validatePassword r.password
    hash <- liftIO (hashPassword r.password)
    liftIO (env.repo.userSetPassword uid hash)
    status status204

  -- For a user who has posts, ?reassign_to=<user_id> specifies who takes over the posts
  delete "/api/admin/users/:id" $ do
    requireRole env [Admin]
    uid <- pathParam "id"
    reassignTo <- queryParamMaybe "reassign_to"
    liftIO (env.repo.userDelete uid reassignTo)
    status status204

  -- Everything else: 404 under /api; other GETs get the client's index.html (Vue Router history mode)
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
-- Sessions

-- | (session_id, user) of a valid session
currentSession :: Env -> ActionM (Maybe (ByteString, User))
currentSession env = do
  token <- getCookie (T.pack (BC.unpack sessionCookieName))
  case token >>= sessionIdFromToken of
    Nothing -> pure Nothing
    Just sid -> fmap (\(SessionUser u _) -> (sid, u)) <$> liftIO (env.repo.sessionGetUser sid)

requireUser :: Env -> ActionM User
requireUser env = currentSession env >>= maybe (throw (unauthorized "login required.")) (pure . snd)

requireRole :: Env -> [Role] -> ActionM ()
requireRole env roles = do
  user <- requireUser env
  unless (user.role `elem` roles) $ throw (forbidden "permission denied.")

-- | Create a session and set the cookie
startSession :: Env -> User -> ActionM ()
startSession env user = do
  (token, sid) <- liftIO newSessionToken
  expires <- liftIO (env.repo.sessionCreate sid user.userId env.config.sessionTtlMinutes)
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
-- Helpers

-- | ?page= (from 1) &per_page= (1-100)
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
-- Errors

errorHandler :: Env -> SomeException -> ActionM ()
errorHandler env e
  | Just a <- fromException e = respond a
  | Just a <- env.repo.classifyError e = respond a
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
-- Middleware

-- | Basic security headers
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

-- | Requests that change state (POST / PUT / PATCH / DELETE) must, if they carry an Origin header,
-- match this server itself (Host). CSRF protection on top of the SameSite=Lax cookie.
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
