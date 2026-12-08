#!/usr/bin/env bash
#
# API smoke test (runs a full scenario against a running server with curl)
#
#   Usage: BASE_URL=http://localhost:3000 ./smoke.sh
#
#   Assumes a DB freshly recreated by ../../sql/setup.sh (with the seed user admin / admin).
#   It adds and modifies data, so run it against a test DB.
#   Requires: curl, jq
#
set -uo pipefail

BASE_URL="${BASE_URL:-http://localhost:3000}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

# req <jar> <method> <path> [json-body] -> body in $WORK/body, status in $STATUS
req() {
  local jar="$1" method="$2" path="$3" body="${4:-}"
  local args=(-s -o "$WORK/body" -w '%{http_code}' -X "$method" -b "$WORK/$jar" -c "$WORK/$jar")
  if [ -n "$body" ]; then
    args+=(-H 'Content-Type: application/json' --data "$body")
  fi
  STATUS="$(curl "${args[@]}" "$BASE_URL$path")"
}

check() {  # check <description> <expected status> [jq condition]
  local name="$1" want="$2" cond="${3:-}"
  local ok=1
  [ "$STATUS" = "$want" ] || ok=0
  if [ $ok = 1 ] && [ -n "$cond" ]; then
    jq -e "$cond" "$WORK/body" > /dev/null 2>&1 || ok=0
  fi
  if [ $ok = 1 ]; then
    PASS=$((PASS + 1)); echo "ok   - $name"
  else
    FAIL=$((FAIL + 1)); echo "FAIL - $name (status $STATUS, want $want${cond:+, $cond})"
    head -c 400 "$WORK/body"; echo
  fi
}

json() { jq -r "$1" "$WORK/body"; }

touch "$WORK/anon" "$WORK/admin" "$WORK/author"
SUFFIX="$(date +%s)"

echo "# Public"
req anon GET /api/health
check "health" 200 '.status == "ok"'
req anon GET /api/posts
check "list published posts" 200 '.total >= 1 and (.items | map(.slug) | index("hello-world")) != null and .page == 1 and .per_page == 10'
req anon GET /api/posts/hello-world
check "get a published post" 200 '.title == "Hello world!" and (.categories[0].slug == "uncategorized")'
req anon GET /api/posts/no-such-post
check "nonexistent post is 404" 404 '.error == "not_found"'
req anon GET /api/categories
check "list categories" 200 'map(.slug) | index("uncategorized") != null'
req anon GET "/api/posts?per_page=1000"
check "out-of-range per_page is 400" 400 '.error == "bad_request"'
req anon GET /api/unknown
check "unknown API is 404 (JSON)" 404 '.error == "not_found"'

echo "# Authentication"
req anon GET /api/admin/posts
check "admin API without login is 401" 401 '.error == "unauthorized"'
req admin POST /api/auth/login '{"login":"admin","password":"wrong"}'
check "wrong password is 401" 401
req admin POST /api/auth/login '{"login":"nobody","password":"whatever"}'
check "unknown user gets the same 401" 401 '.message == "login or password is incorrect."'
req admin POST /api/auth/login '{"login":"admin","password":"admin"}'
check "log in as admin" 200 '.login_name == "admin" and .role == "admin" and (has("password_hash") | not)'
grep -q wp_like_session "$WORK/admin" && { PASS=$((PASS + 1)); echo "ok   - session cookie is set"; } \
  || { FAIL=$((FAIL + 1)); echo "FAIL - session cookie is set"; }
req admin GET /api/auth/me
check "me" 200 '.login_name == "admin"'
req admin POST /api/auth/login 'not json'
check "malformed JSON is 400" 400 '.error == "bad_request"'
STATUS="$(curl -s -o "$WORK/body" -w '%{http_code}' -X POST -b "$WORK/admin" \
  -H 'Origin: https://evil.example' -H 'Content-Type: application/json' \
  --data '{"name":"x","slug":"x"}' "$BASE_URL/api/admin/categories")"
check "cross-origin POST is 403" 403 '.message == "cross-origin request."'

echo "# Categories (admin)"
req admin POST /api/admin/categories "{\"name\":\"技術$SUFFIX\",\"slug\":\"tech-$SUFFIX\"}"
check "create category" 201 ".slug == \"tech-$SUFFIX\""
TECH_ID="$(json .category_id)"
req admin POST /api/admin/categories "{\"name\":\"技術$SUFFIX\",\"slug\":\"tech2-$SUFFIX\"}"
check "duplicate category name is 409" 409 '.error == "conflict"'
req admin POST /api/admin/categories '{"name":"bad","slug":"Bad Slug"}'
check "invalid slug is 400" 400 '.error == "bad_request"'
UNCAT_ID="$(curl -s "$BASE_URL/api/categories" | jq '.[] | select(.slug == "uncategorized") | .category_id')"
req admin DELETE "/api/admin/categories/$UNCAT_ID"
check "default (uncategorized) category cannot be deleted" 409 '.message == "the default category cannot be deleted."'
req admin PUT "/api/admin/categories/$UNCAT_ID" '{"name":"Uncategorized","slug":"misc"}'
check "slug of the default category cannot be changed" 409 '.message == "the slug of the default category cannot be changed."'

echo "# Posts (admin)"
req admin POST /api/admin/posts "{\"title\":\"管理者の記事\",\"slug\":\"admin-$SUFFIX\",\"content\":\"<p>本文</p>\",\"status\":\"published\",\"category_ids\":[$TECH_ID]}"
check "create post (published)" 201 ".status == \"published\" and .published_at != null and .categories[0].category_id == $TECH_ID"
ADMIN_POST_ID="$(json .post_id)"
req admin POST /api/admin/posts "{\"title\":\"重複\",\"slug\":\"admin-$SUFFIX\"}"
check "duplicate slug is 409" 409 '.error == "conflict"'
req admin POST /api/admin/posts '{"title":"下書き"}'
check "missing required field is 400" 400 '.error == "bad_request"'
req anon GET "/api/posts?category=tech-$SUFFIX"
check "published posts filtered by category" 200 ".total == 1 and .items[0].slug == \"admin-$SUFFIX\""
req admin GET "/api/admin/posts?status=published&search=%E7%AE%A1%E7%90%86%E8%80%85"
check "admin post search" 200 "(.items | map(.post_id) | index($ADMIN_POST_ID)) != null"
req admin GET "/api/admin/posts?status=trash"
check "invalid status is 400" 400

echo "# Users (admin)"
req admin POST /api/admin/users "{\"login_name\":\"author$SUFFIX\",\"email\":\"author$SUFFIX@example.com\",\"display_name\":\"著者\",\"password\":\"short\"}"
check "too-short password is 400" 400
req admin POST /api/admin/users "{\"login_name\":\"author$SUFFIX\",\"email\":\"author$SUFFIX@example.com\",\"display_name\":\"著者\",\"password\":\"author-pass\"}"
check "create user (default role author)" 201 '.role == "author" and .is_active == true'
AUTHOR_ID="$(json .user_id)"
req admin GET "/api/admin/users?per_page=100"
check "list users" 200 "(.items | map(.user_id) | index($AUTHOR_ID)) != null and .total >= 2"

echo "# Permissions (author)"
req author POST /api/auth/login "{\"login\":\"author$SUFFIX@example.com\",\"password\":\"author-pass\"}"
check "author logs in with email address" 200 ".user_id == $AUTHOR_ID"
req author GET /api/admin/users
check "author cannot use the user admin API" 403 '.error == "forbidden"'
req author POST /api/admin/categories '{"name":"x","slug":"x"}'
check "author cannot create categories" 403
req author PUT "/api/admin/posts/$ADMIN_POST_ID" "{\"title\":\"乗っ取り\",\"slug\":\"admin-$SUFFIX\"}"
check "author cannot edit others' posts" 403 '.error == "forbidden"'
req author POST /api/admin/posts "{\"title\":\"著者の記事\",\"slug\":\"author-$SUFFIX\"}"
check "author creates own post (default draft, uncategorized)" 201 ".author_id == $AUTHOR_ID and .status == \"draft\" and .categories[0].slug == \"uncategorized\""
AUTHOR_POST_ID="$(json .post_id)"
req author PUT "/api/admin/posts/$AUTHOR_POST_ID" "{\"title\":\"著者の記事（改）\",\"slug\":\"author-$SUFFIX\",\"status\":\"private\"}"
check "author updates own post" 200 '.title == "著者の記事（改）" and .status == "private"'
req anon GET "/api/posts/author-$SUFFIX"
check "private post is not visible publicly" 404

echo "# User deletion and password change"
req admin DELETE "/api/admin/users/$AUTHOR_ID"
check "user with posts cannot be deleted without a reassignee" 409 '.error == "conflict"'
req admin PUT /api/admin/users/1 '{"email":"admin@example.com","display_name":"Administrator","role":"author","is_active":true}'
check "last admin cannot be demoted" 409
req author PUT /api/auth/password '{"current_password":"wrong-pass","new_password":"author-pass-2"}'
check "wrong current password is 400" 400
cp "$WORK/author" "$WORK/author_old"
req author PUT /api/auth/password '{"current_password":"author-pass","new_password":"author-pass-2"}'
check "change password" 204
req author GET /api/auth/me
check "own session stays valid after the change" 200 ".user_id == $AUTHOR_ID"
req author_old GET /api/auth/me
check "session from before the change is invalid" 401
req admin DELETE "/api/admin/users/$AUTHOR_ID?reassign_to=1"
check "delete user, reassigning posts" 204
req author GET /api/auth/me
check "deleted user's session is invalid" 401
req admin GET "/api/admin/posts/$AUTHOR_POST_ID"
check "posts are reassigned to admin" 200 '.author_id == 1'

echo "# Cleanup and logout"
req admin DELETE "/api/admin/posts/$AUTHOR_POST_ID"
check "delete post" 204
req admin DELETE "/api/admin/posts/$ADMIN_POST_ID"
check "delete post (second)" 204
req admin DELETE "/api/admin/categories/$TECH_ID"
check "delete category" 204
req admin POST /api/auth/logout
check "log out" 204
req admin GET /api/auth/me
check "401 after logout" 401

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
