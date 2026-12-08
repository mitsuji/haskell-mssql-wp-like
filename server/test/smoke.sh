#!/usr/bin/env bash
#
# API のスモークテスト（起動中のサーバーに curl で一通りのシナリオを流す）
#
#   使い方: BASE_URL=http://localhost:3000 ./smoke.sh
#
#   前提: ../../sql/setup.sh で作り直した直後の DB（初期データの admin / admin がある）。
#   DB にデータを追加・変更するので、テスト用の DB で実行すること。
#   必要なもの: curl, jq
#
set -uo pipefail

BASE_URL="${BASE_URL:-http://localhost:3000}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

# req <jar> <method> <path> [json-body] -> 本文は $WORK/body、ステータスは $STATUS
req() {
  local jar="$1" method="$2" path="$3" body="${4:-}"
  local args=(-s -o "$WORK/body" -w '%{http_code}' -X "$method" -b "$WORK/$jar" -c "$WORK/$jar")
  if [ -n "$body" ]; then
    args+=(-H 'Content-Type: application/json' --data "$body")
  fi
  STATUS="$(curl "${args[@]}" "$BASE_URL$path")"
}

check() {  # check <説明> <期待するステータス> [jq の条件]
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

echo "# 公開側"
req anon GET /api/health
check "health" 200 '.status == "ok"'
req anon GET /api/posts
check "公開記事の一覧" 200 '.total >= 1 and (.items | map(.slug) | index("hello-world")) != null and .page == 1 and .per_page == 10'
req anon GET /api/posts/hello-world
check "公開記事の取得" 200 '.title == "Hello world!" and (.categories[0].slug == "uncategorized")'
req anon GET /api/posts/no-such-post
check "存在しない記事は 404" 404 '.error == "not_found"'
req anon GET /api/categories
check "カテゴリ一覧" 200 'map(.slug) | index("uncategorized") != null'
req anon GET "/api/posts?per_page=1000"
check "per_page の範囲外は 400" 400 '.error == "bad_request"'
req anon GET /api/unknown
check "存在しない API は 404 (JSON)" 404 '.error == "not_found"'

echo "# 認証"
req anon GET /api/admin/posts
check "未ログインの管理 API は 401" 401 '.error == "unauthorized"'
req admin POST /api/auth/login '{"login":"admin","password":"wrong"}'
check "パスワード違いは 401" 401
req admin POST /api/auth/login '{"login":"nobody","password":"whatever"}'
check "存在しないユーザーも同じ 401" 401 '.message == "login or password is incorrect."'
req admin POST /api/auth/login '{"login":"admin","password":"admin"}'
check "admin でログイン" 200 '.login_name == "admin" and .role == "admin" and (has("password_hash") | not)'
grep -q wp_like_session "$WORK/admin" && { PASS=$((PASS + 1)); echo "ok   - セッションクッキーが設定される"; } \
  || { FAIL=$((FAIL + 1)); echo "FAIL - セッションクッキーが設定される"; }
req admin GET /api/auth/me
check "me" 200 '.login_name == "admin"'
req admin POST /api/auth/login 'not json'
check "不正な JSON は 400" 400 '.error == "bad_request"'
STATUS="$(curl -s -o "$WORK/body" -w '%{http_code}' -X POST -b "$WORK/admin" \
  -H 'Origin: https://evil.example' -H 'Content-Type: application/json' \
  --data '{"name":"x","slug":"x"}' "$BASE_URL/api/admin/categories")"
check "別オリジンからの POST は 403" 403 '.message == "cross-origin request."'

echo "# カテゴリ（admin）"
req admin POST /api/admin/categories "{\"name\":\"技術$SUFFIX\",\"slug\":\"tech-$SUFFIX\"}"
check "カテゴリ作成" 201 ".slug == \"tech-$SUFFIX\""
TECH_ID="$(json .category_id)"
req admin POST /api/admin/categories "{\"name\":\"技術$SUFFIX\",\"slug\":\"tech2-$SUFFIX\"}"
check "カテゴリ名の重複は 409" 409 '.error == "conflict"'
req admin POST /api/admin/categories '{"name":"bad","slug":"Bad Slug"}'
check "不正なスラッグは 400" 400 '.error == "bad_request"'
UNCAT_ID="$(curl -s "$BASE_URL/api/categories" | jq '.[] | select(.slug == "uncategorized") | .category_id')"
req admin DELETE "/api/admin/categories/$UNCAT_ID"
check "「未分類」カテゴリは削除できない" 409 '.message == "the default category cannot be deleted."'
req admin PUT "/api/admin/categories/$UNCAT_ID" '{"name":"未分類","slug":"misc"}'
check "「未分類」のスラッグは変更できない" 409 '.message == "the slug of the default category cannot be changed."'

echo "# 記事（admin）"
req admin POST /api/admin/posts "{\"title\":\"管理者の記事\",\"slug\":\"admin-$SUFFIX\",\"content\":\"<p>本文</p>\",\"status\":\"published\",\"category_ids\":[$TECH_ID]}"
check "記事作成（公開）" 201 ".status == \"published\" and .published_at != null and .categories[0].category_id == $TECH_ID"
ADMIN_POST_ID="$(json .post_id)"
req admin POST /api/admin/posts "{\"title\":\"重複\",\"slug\":\"admin-$SUFFIX\"}"
check "スラッグの重複は 409" 409 '.error == "conflict"'
req admin POST /api/admin/posts '{"title":"下書き"}'
check "必須項目の欠落は 400" 400 '.error == "bad_request"'
req anon GET "/api/posts?category=tech-$SUFFIX"
check "カテゴリで絞り込んだ公開記事一覧" 200 ".total == 1 and .items[0].slug == \"admin-$SUFFIX\""
req admin GET "/api/admin/posts?status=published&search=%E7%AE%A1%E7%90%86%E8%80%85"
check "管理画面の記事検索" 200 "(.items | map(.post_id) | index($ADMIN_POST_ID)) != null"
req admin GET "/api/admin/posts?status=trash"
check "不正な status は 400" 400

echo "# ユーザー（admin）"
req admin POST /api/admin/users "{\"login_name\":\"author$SUFFIX\",\"email\":\"author$SUFFIX@example.com\",\"display_name\":\"著者\",\"password\":\"short\"}"
check "短すぎるパスワードは 400" 400
req admin POST /api/admin/users "{\"login_name\":\"author$SUFFIX\",\"email\":\"author$SUFFIX@example.com\",\"display_name\":\"著者\",\"password\":\"author-pass\"}"
check "ユーザー作成（既定は author）" 201 '.role == "author" and .is_active == true'
AUTHOR_ID="$(json .user_id)"
req admin GET "/api/admin/users?per_page=100"
check "ユーザー一覧" 200 "(.items | map(.user_id) | index($AUTHOR_ID)) != null and .total >= 2"

echo "# 権限（author）"
req author POST /api/auth/login "{\"login\":\"author$SUFFIX@example.com\",\"password\":\"author-pass\"}"
check "author がメールアドレスでログイン" 200 ".user_id == $AUTHOR_ID"
req author GET /api/admin/users
check "author はユーザー管理 API を使えない" 403 '.error == "forbidden"'
req author POST /api/admin/categories '{"name":"x","slug":"x"}'
check "author はカテゴリを作れない" 403
req author PUT "/api/admin/posts/$ADMIN_POST_ID" "{\"title\":\"乗っ取り\",\"slug\":\"admin-$SUFFIX\"}"
check "author は他人の記事を編集できない" 403 '.error == "forbidden"'
req author POST /api/admin/posts "{\"title\":\"著者の記事\",\"slug\":\"author-$SUFFIX\"}"
check "author が自分の記事を作成（既定は下書き・未分類）" 201 ".author_id == $AUTHOR_ID and .status == \"draft\" and .categories[0].slug == \"uncategorized\""
AUTHOR_POST_ID="$(json .post_id)"
req author PUT "/api/admin/posts/$AUTHOR_POST_ID" "{\"title\":\"著者の記事（改）\",\"slug\":\"author-$SUFFIX\",\"status\":\"private\"}"
check "author が自分の記事を更新" 200 '.title == "著者の記事（改）" and .status == "private"'
req anon GET "/api/posts/author-$SUFFIX"
check "非公開の記事は公開側から見えない" 404

echo "# ユーザーの削除・パスワード変更"
req admin DELETE "/api/admin/users/$AUTHOR_ID"
check "記事を持つユーザーは引き継ぎ先なしで削除できない" 409 '.error == "conflict"'
req admin PUT /api/admin/users/1 '{"email":"admin@example.com","display_name":"管理者","role":"author","is_active":true}'
check "最後の admin は降格できない" 409
req author PUT /api/auth/password '{"current_password":"wrong-pass","new_password":"author-pass-2"}'
check "現在のパスワード違いは 400" 400
cp "$WORK/author" "$WORK/author_old"
req author PUT /api/auth/password '{"current_password":"author-pass","new_password":"author-pass-2"}'
check "パスワード変更" 204
req author GET /api/auth/me
check "変更後も自分のセッションは有効" 200 ".user_id == $AUTHOR_ID"
req author_old GET /api/auth/me
check "変更前のセッションは無効" 401
req admin DELETE "/api/admin/users/$AUTHOR_ID?reassign_to=1"
check "記事を引き継いでユーザーを削除" 204
req author GET /api/auth/me
check "削除されたユーザーのセッションは無効" 401
req admin GET "/api/admin/posts/$AUTHOR_POST_ID"
check "記事は admin に引き継がれる" 200 '.author_id == 1'

echo "# 後片付けとログアウト"
req admin DELETE "/api/admin/posts/$AUTHOR_POST_ID"
check "記事の削除" 204
req admin DELETE "/api/admin/posts/$ADMIN_POST_ID"
check "記事の削除（2 件目）" 204
req admin DELETE "/api/admin/categories/$TECH_ID"
check "カテゴリの削除" 204
req admin POST /api/auth/logout
check "ログアウト" 204
req admin GET /api/auth/me
check "ログアウト後は 401" 401

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
