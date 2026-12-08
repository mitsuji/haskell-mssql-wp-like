#!/usr/bin/env bash
#
# 業務ルールのテスト: 書き込み API の結果（ステータス、エラー、主な値）を 1 行ずつ出力する
#
#   使い方: BASE_URL=http://localhost:3000 test/rules.sh > out.txt
#           diff test/rules.expected out.txt
#
#   ストアドで書き込むバックエンド（mssql-simple）の出力を test/rules.expected にしてあり、
#   テーブルへ直接書き込むバックエンド（hrr, persistent）が同じ結果になることを確かめる。
#   出力には id や日時を含めない（データの有無や、値が同じかどうかだけを出す）。
#
#   前提: 初期データの admin / admin があり、admin がただ一人の有効な admin であること。
#   DB にデータを追加・変更するので、テスト用の DB で実行すること。必要なもの: curl, jq
#
set -uo pipefail

BASE_URL="${BASE_URL:-http://localhost:3000}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# 名前の重複を避ける接頭辞（出力では R に置き換える）
P="r$(date +%s%N | tail -c 7)"

req() {  # req <jar> <method> <path> [json-body]
  local jar="$1" method="$2" path="$3" body="${4:-}"
  local args=(-s -o "$WORK/body" -w '%{http_code}' -X "$method" -b "$WORK/$jar" -c "$WORK/$jar")
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' --data "$body")
  STATUS="$(curl "${args[@]}" "$BASE_URL$path")"
}

# out <ラベル> [成功のとき出す jq 式]
out() {
  local line
  if [ "$STATUS" -ge 400 ] 2> /dev/null; then
    line="$STATUS $(jq -r '"\(.error) \(.message)"' "$WORK/body" 2> /dev/null)"
  elif [ -n "${2:-}" ]; then
    line="$STATUS $(jq -c "$2" "$WORK/body")"
  else
    line="$STATUS"
  fi
  echo "$1: ${line//$P/R}"
}

json() { jq -r "$1" "$WORK/body"; }

touch "$WORK/admin" "$WORK/user" "$WORK/anon"
req admin POST /api/auth/login '{"login":"admin","password":"admin"}'
out "login admin"

USER_FIELDS='{login_name, email, display_name, role, is_active}'

echo "# ユーザーの作成"
req admin POST /api/admin/users "{\"login_name\":\"${P}a\",\"email\":\"${P}a@example.com\",\"display_name\":\"  \",\"password\":\"password-1\"}"
out "表示名が空白だけ"
req admin POST /api/admin/users "{\"login_name\":\"${P}a\",\"email\":\"${P}a.example.com\",\"display_name\":\"A\",\"password\":\"password-1\"}"
out "メールアドレスの形式"
req admin POST /api/admin/users "{\"login_name\":\"  ${P}a \",\"email\":\" ${P}a@example.com\",\"display_name\":\" 著者 A \",\"password\":\"password-1\"}"
out "作成（前後の空白を取る。role の既定は author）" "$USER_FIELDS"
USER_A=$(json .user_id)
req admin POST /api/admin/users "{\"login_name\":\"${P}a\",\"email\":\"${P}x@example.com\",\"display_name\":\"X\",\"password\":\"password-1\"}"
out "ログイン名の重複"
req admin POST /api/admin/users "{\"login_name\":\"${P}x\",\"email\":\"${P^^}A@EXAMPLE.COM\",\"display_name\":\"X\",\"password\":\"password-1\"}"
out "メールアドレスの重複（大文字小文字を区別しない）"
req admin POST /api/admin/users "{\"login_name\":\"${P}b\",\"email\":\"${P}b@example.com\",\"display_name\":\"B\",\"password\":\"password-1\",\"role\":\"admin\"}"
out "admin の作成" "$USER_FIELDS"
USER_B=$(json .user_id)

echo "# ユーザーの更新"
req admin PUT /api/admin/users/999999 '{"email":"z@example.com","display_name":"Z","role":"author","is_active":true}'
out "存在しないユーザー"
req admin PUT "/api/admin/users/$USER_A" '{"email":"admin@example.com","display_name":"A","role":"author","is_active":true}'
out "ほかのユーザーのメールアドレス"
req admin PUT "/api/admin/users/$USER_A" '{"email":"bad","display_name":"A","role":"author","is_active":true}'
out "メールアドレスの形式"
req admin PUT "/api/admin/users/$USER_A" "{\"email\":\" ${P}a2@example.com \",\"display_name\":\" A2 \",\"role\":\"editor\",\"is_active\":true}"
out "更新（前後の空白を取る）" "$USER_FIELDS"
req admin PUT "/api/admin/users/$USER_B" "{\"email\":\"${P}b@example.com\",\"display_name\":\"B\",\"role\":\"author\",\"is_active\":true}"
out "admin がほかにいれば降格できる" "$USER_FIELDS"
req admin PUT /api/admin/users/1 '{"email":"admin@example.com","display_name":"管理者","role":"editor","is_active":true}'
out "最後の admin は降格できない"
req admin PUT /api/admin/users/1 '{"email":"admin@example.com","display_name":"管理者","role":"admin","is_active":false}'
out "最後の admin は無効にできない"
req admin DELETE /api/admin/users/1
out "最後の admin は削除できない"

echo "# 無効化とパスワードの再設定はセッションを消す"
req user POST /api/auth/login "{\"login\":\"${P}a\",\"password\":\"password-1\"}"
out "A のログイン" '.login_name'
req admin PUT "/api/admin/users/$USER_A" "{\"email\":\"${P}a2@example.com\",\"display_name\":\"A2\",\"role\":\"editor\",\"is_active\":false}"
out "A を無効にする" '.is_active'
req user GET /api/auth/me
out "無効にした A のセッション"
req admin PUT "/api/admin/users/$USER_A" "{\"email\":\"${P}a2@example.com\",\"display_name\":\"A2\",\"role\":\"editor\",\"is_active\":true}"
out "A を有効に戻す" '.is_active'
req user POST /api/auth/login "{\"login\":\"${P}a\",\"password\":\"password-1\"}"
out "A のログイン" '.login_name'
req admin PUT "/api/admin/users/$USER_A/password" '{"password":"password-2"}'
out "A のパスワードの再設定"
req user GET /api/auth/me
out "再設定前の A のセッション"
req user POST /api/auth/login "{\"login\":\"${P}a\",\"password\":\"password-2\"}"
out "新しいパスワードでログイン" '.login_name'
req admin PUT /api/admin/users/999999/password '{"password":"password-2"}'
out "存在しないユーザーのパスワード"

echo "# カテゴリ"
req admin POST /api/admin/categories '{"name":"   ","slug":"x"}'
out "名前が空白だけ"
req admin POST /api/admin/categories "{\"name\":\"${P}c\",\"slug\":\"-${P}c\"}"
out "スラッグの形式（先頭のハイフン）"
req admin POST /api/admin/categories "{\"name\":\"${P}c\",\"slug\":\"${P}c--x\"}"
out "スラッグの形式（連続するハイフン）"
req admin POST /api/admin/categories "{\"name\":\" Cat ${P} \",\"slug\":\"${P}c\",\"description\":\"   \"}"
out "作成（名前の前後の空白を取る。空白だけの説明は null）" '{name, slug, description}'
CAT_C=$(json .category_id)
req admin POST /api/admin/categories "{\"name\":\"CAT ${P^^}\",\"slug\":\"${P}d\"}"
out "名前の重複（大文字小文字を区別しない）"
req admin POST /api/admin/categories "{\"name\":\"${P}d\",\"slug\":\"${P}c\"}"
out "スラッグの重複"
req admin POST /api/admin/categories "{\"name\":\"${P}d\",\"slug\":\"${P}d\",\"description\":\" 説明 \"}"
out "作成" '{name, slug, description}'
CAT_D=$(json .category_id)
req admin PUT /api/admin/categories/999999 '{"name":"z","slug":"z"}'
out "存在しないカテゴリの更新"
req admin PUT "/api/admin/categories/$CAT_D" "{\"name\":\"cat $P\",\"slug\":\"${P}d\"}"
out "更新で名前の重複"
req admin PUT "/api/admin/categories/$CAT_D" "{\"name\":\"${P}d\",\"slug\":\"${P}c\"}"
out "更新でスラッグの重複"
req admin PUT "/api/admin/categories/$CAT_D" "{\"name\":\"${P}d2\",\"slug\":\"${P}d2\"}"
out "更新" '{name, slug, description}'
UNCAT=$(curl -s "$BASE_URL/api/categories" | jq '.[] | select(.slug == "uncategorized") | .category_id')
req admin PUT "/api/admin/categories/$UNCAT" '{"name":"未分類","slug":"misc"}'
out "未分類のスラッグは変えられない"
req admin PUT "/api/admin/categories/$UNCAT" '{"name":"未分類","slug":"uncategorized","description":"カテゴリが指定されていない記事"}'
out "未分類の名前・説明は変えられる" '{name, slug}'
req admin DELETE "/api/admin/categories/$UNCAT"
out "未分類は削除できない"
req admin DELETE /api/admin/categories/999999
out "存在しないカテゴリの削除"

echo "# 記事の作成"
POST_FIELDS='{title, slug, excerpt, content, status, published: (.published_at != null), author: .author_display_name, categories: [.categories[].slug]}'
req user POST /api/admin/posts "{\"title\":\"  \",\"slug\":\"${P}p\"}"
out "タイトルが空白だけ"
req user POST /api/admin/posts "{\"title\":\"T\",\"slug\":\"${P}P\"}"
out "スラッグの形式（大文字）"
req user POST /api/admin/posts "{\"title\":\"T\",\"slug\":\"${P}p\",\"category_ids\":[999999]}"
out "存在しないカテゴリ"
req user POST /api/admin/posts "{\"title\":\" 記事 P \",\"slug\":\"${P}p\",\"excerpt\":\"  \"}"
out "作成（カテゴリ未指定は未分類。下書き）" "$POST_FIELDS"
POST_P=$(json .post_id)
req user POST /api/admin/posts "{\"title\":\"重複\",\"slug\":\"${P}p\"}"
out "スラッグの重複"
req user POST /api/admin/posts "{\"title\":\"Q\",\"slug\":\"${P}q\",\"status\":\"published\",\"category_ids\":[$CAT_C,$CAT_C,$CAT_D],\"excerpt\":\" 抜粋 \",\"content\":\" 本文 \"}"
out "公開で公開日時を省略すると現在時刻。カテゴリの重複は 1 つ" "$POST_FIELDS"
POST_Q=$(json .post_id); Q_PUBLISHED=$(json .published_at)
req user POST /api/admin/posts "{\"title\":\"R\",\"slug\":\"${P}r\",\"status\":\"draft\",\"published_at\":\"2030-01-01T00:00:00Z\",\"category_ids\":[]}"
out "下書きの公開日時はそのまま。空のカテゴリは未分類" "$POST_FIELDS + {published_at}"
POST_R=$(json .post_id)

echo "# 記事の更新"
req admin POST /api/admin/posts "{\"title\":\"admin の記事\",\"slug\":\"${P}x\"}"
out "admin の記事" '.author_display_name'
POST_X=$(json .post_id)
req user PUT /api/admin/posts/999999 '{"title":"T","slug":"t"}'
out "存在しない記事"
req user PUT "/api/admin/posts/$POST_X" "{\"title\":\"T\",\"slug\":\"${P}x\"}"
out "editor はほかの人の記事を編集できる" '{title, author: .author_display_name}'
req admin PUT "/api/admin/users/$USER_A" "{\"email\":\"${P}a2@example.com\",\"display_name\":\"A2\",\"role\":\"author\",\"is_active\":true}"
out "A を author にする" '.role'
req user PUT "/api/admin/posts/$POST_X" "{\"title\":\"T2\",\"slug\":\"${P}x\"}"
out "author はほかの人の記事を編集できない"
req user PUT "/api/admin/posts/$POST_Q" "{\"title\":\"Q\",\"slug\":\"${P}p\",\"status\":\"published\"}"
out "更新でスラッグの重複"
req user PUT "/api/admin/posts/$POST_Q" "{\"title\":\" Q2 \",\"slug\":\"${P}q\",\"status\":\"published\"}"
out "公開日時を省略すると既存の値（カテゴリ未指定は変更しない）" "$POST_FIELDS + {same_published_at: (.published_at == \"$Q_PUBLISHED\")}"
req user PUT "/api/admin/posts/$POST_Q" "{\"title\":\"Q3\",\"slug\":\"${P}q\",\"status\":\"private\",\"category_ids\":[]}"
out "非公開で公開日時を省略すると null。空のカテゴリは未分類" "$POST_FIELDS"
req user PUT "/api/admin/posts/$POST_Q" "{\"title\":\"Q4\",\"slug\":\"${P}q\",\"status\":\"published\",\"category_ids\":[$CAT_D]}"
out "公開日時がなければ現在時刻" "$POST_FIELDS"
req user PUT "/api/admin/posts/$POST_R" "{\"title\":\"R\",\"slug\":\"${P}r\",\"category_ids\":[999999]}"
out "存在しないカテゴリ"
req anon GET "/api/posts?category=${P}d2"
out "公開側のカテゴリの絞り込み" '{total, slugs: [.items[].slug]}'
req anon GET /api/categories
out "カテゴリの記事数" "[.[] | select(.slug | startswith(\"$P\")) | {slug, post_count, published_post_count}]"

echo "# 記事の削除"
req user DELETE /api/admin/posts/999999
out "存在しない記事"
req user DELETE "/api/admin/posts/$POST_X"
out "author はほかの人の記事を削除できない"
req user DELETE "/api/admin/posts/$POST_R"
out "自分の記事を削除する"
req admin DELETE "/api/admin/categories/$CAT_D"
out "記事の付いたカテゴリを削除する"
req admin GET "/api/admin/posts/$POST_Q"
out "削除したカテゴリは記事から外れる" '[.categories[].slug]'

echo "# ユーザーの削除"
req admin DELETE "/api/admin/users/$USER_A"
out "記事があれば引き継ぎ先が必要"
req admin DELETE "/api/admin/users/$USER_A?reassign_to=$USER_A"
out "引き継ぎ先が自分"
req admin DELETE "/api/admin/users/$USER_A?reassign_to=999999"
out "存在しない引き継ぎ先"
req admin DELETE "/api/admin/users/$USER_A?reassign_to=$USER_B"
out "引き継いで削除"
req user GET /api/auth/me
out "削除したユーザーのセッション"
req admin GET "/api/admin/posts/$POST_P"
out "記事は引き継ぎ先のもの" '.author_display_name'
req admin DELETE "/api/admin/users/$USER_B?reassign_to=1"
out "記事を持つ B を引き継いで削除"
req admin DELETE /api/admin/users/999999
out "存在しないユーザーの削除"

echo "# 後片付け"
req admin DELETE "/api/admin/posts/$POST_P"
out "記事 P の削除"
req admin DELETE "/api/admin/posts/$POST_Q"
out "記事 Q の削除"
req admin DELETE "/api/admin/posts/$POST_X"
out "記事 X の削除"
req admin DELETE "/api/admin/categories/$CAT_C"
out "カテゴリ C の削除"
