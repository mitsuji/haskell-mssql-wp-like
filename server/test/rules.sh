#!/usr/bin/env bash
#
# Business-rule test: prints the result of each write API call (status, error, key values) one per line
#
#   Usage: BASE_URL=http://localhost:3000 test/rules.sh > out.txt
#           diff test/rules.expected out.txt
#
#   test/rules.expected holds the output of the stored-procedure backend (mssql-simple); this checks
#   that the backends writing to tables directly (hrr, persistent, beam) produce the same result.
#   The output contains no ids or timestamps (only whether data exists, or whether values are equal).
#
#   Assumes the seed user admin / admin exists and is the only active admin.
#   It adds and modifies data, so run it against a test DB. Requires: curl, jq
#
set -uo pipefail

BASE_URL="${BASE_URL:-http://localhost:3000}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# Prefix to avoid name collisions (replaced with R in the output)
P="r$(date +%s%N | tail -c 7)"

req() {  # req <jar> <method> <path> [json-body]
  local jar="$1" method="$2" path="$3" body="${4:-}"
  local args=(-s -o "$WORK/body" -w '%{http_code}' -X "$method" -b "$WORK/$jar" -c "$WORK/$jar")
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' --data "$body")
  STATUS="$(curl "${args[@]}" "$BASE_URL$path")"
}

# out <label> [jq expression to print on success]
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

echo "# Create users"
req admin POST /api/admin/users "{\"login_name\":\"${P}a\",\"email\":\"${P}a@example.com\",\"display_name\":\"  \",\"password\":\"password-1\"}"
out "blank display name"
req admin POST /api/admin/users "{\"login_name\":\"${P}a\",\"email\":\"${P}a.example.com\",\"display_name\":\"A\",\"password\":\"password-1\"}"
out "invalid email on create"
req admin POST /api/admin/users "{\"login_name\":\"  ${P}a \",\"email\":\" ${P}a@example.com\",\"display_name\":\" 著者 A \",\"password\":\"password-1\"}"
out "create (trims whitespace, role defaults to author)" "$USER_FIELDS"
USER_A=$(json .user_id)
req admin POST /api/admin/users "{\"login_name\":\"${P}a\",\"email\":\"${P}x@example.com\",\"display_name\":\"X\",\"password\":\"password-1\"}"
out "duplicate login name"
req admin POST /api/admin/users "{\"login_name\":\"${P}x\",\"email\":\"${P^^}A@EXAMPLE.COM\",\"display_name\":\"X\",\"password\":\"password-1\"}"
out "duplicate email (case-insensitive)"
req admin POST /api/admin/users "{\"login_name\":\"${P}b\",\"email\":\"${P}b@example.com\",\"display_name\":\"B\",\"password\":\"password-1\",\"role\":\"admin\"}"
out "create admin" "$USER_FIELDS"
USER_B=$(json .user_id)

echo "# Update users"
req admin PUT /api/admin/users/999999 '{"email":"z@example.com","display_name":"Z","role":"author","is_active":true}'
out "update nonexistent user"
req admin PUT "/api/admin/users/$USER_A" '{"email":"admin@example.com","display_name":"A","role":"author","is_active":true}'
out "another user's email"
req admin PUT "/api/admin/users/$USER_A" '{"email":"bad","display_name":"A","role":"author","is_active":true}'
out "invalid email on update"
req admin PUT "/api/admin/users/$USER_A" "{\"email\":\" ${P}a2@example.com \",\"display_name\":\" A2 \",\"role\":\"editor\",\"is_active\":true}"
out "update (trims whitespace)" "$USER_FIELDS"
req admin PUT "/api/admin/users/$USER_B" "{\"email\":\"${P}b@example.com\",\"display_name\":\"B\",\"role\":\"author\",\"is_active\":true}"
out "admin can be demoted if another admin exists" "$USER_FIELDS"
req admin PUT /api/admin/users/1 '{"email":"admin@example.com","display_name":"Administrator","role":"editor","is_active":true}'
out "last admin cannot be demoted"
req admin PUT /api/admin/users/1 '{"email":"admin@example.com","display_name":"Administrator","role":"admin","is_active":false}'
out "last admin cannot be deactivated"
req admin DELETE /api/admin/users/1
out "last admin cannot be deleted"

echo "# Deactivation and password reset clear sessions"
req user POST /api/auth/login "{\"login\":\"${P}a\",\"password\":\"password-1\"}"
out "A logs in" '.login_name'
req admin PUT "/api/admin/users/$USER_A" "{\"email\":\"${P}a2@example.com\",\"display_name\":\"A2\",\"role\":\"editor\",\"is_active\":false}"
out "deactivate A" '.is_active'
req user GET /api/auth/me
out "session of deactivated A"
req admin PUT "/api/admin/users/$USER_A" "{\"email\":\"${P}a2@example.com\",\"display_name\":\"A2\",\"role\":\"editor\",\"is_active\":true}"
out "reactivate A" '.is_active'
req user POST /api/auth/login "{\"login\":\"${P}a\",\"password\":\"password-1\"}"
out "A logs in again" '.login_name'
req admin PUT "/api/admin/users/$USER_A/password" '{"password":"password-2"}'
out "reset A's password"
req user GET /api/auth/me
out "A's session from before the reset"
req user POST /api/auth/login "{\"login\":\"${P}a\",\"password\":\"password-2\"}"
out "log in with the new password" '.login_name'
req admin PUT /api/admin/users/999999/password '{"password":"password-2"}'
out "password of nonexistent user"

echo "# Categories"
req admin POST /api/admin/categories '{"name":"   ","slug":"x"}'
out "blank category name"
req admin POST /api/admin/categories "{\"name\":\"${P}c\",\"slug\":\"-${P}c\"}"
out "invalid slug (leading hyphen)"
req admin POST /api/admin/categories "{\"name\":\"${P}c\",\"slug\":\"${P}c--x\"}"
out "invalid slug (consecutive hyphens)"
req admin POST /api/admin/categories "{\"name\":\" Cat ${P} \",\"slug\":\"${P}c\",\"description\":\"   \"}"
out "create category (trims name, blank description is null)" '{name, slug, description}'
CAT_C=$(json .category_id)
req admin POST /api/admin/categories "{\"name\":\"CAT ${P^^}\",\"slug\":\"${P}d\"}"
out "duplicate category name (case-insensitive)"
req admin POST /api/admin/categories "{\"name\":\"${P}d\",\"slug\":\"${P}c\"}"
out "duplicate category slug"
req admin POST /api/admin/categories "{\"name\":\"${P}d\",\"slug\":\"${P}d\",\"description\":\" 説明 \"}"
out "create category" '{name, slug, description}'
CAT_D=$(json .category_id)
req admin PUT /api/admin/categories/999999 '{"name":"z","slug":"z"}'
out "update nonexistent category"
req admin PUT "/api/admin/categories/$CAT_D" "{\"name\":\"cat $P\",\"slug\":\"${P}d\"}"
out "duplicate name on category update"
req admin PUT "/api/admin/categories/$CAT_D" "{\"name\":\"${P}d\",\"slug\":\"${P}c\"}"
out "duplicate slug on category update"
req admin PUT "/api/admin/categories/$CAT_D" "{\"name\":\"${P}d2\",\"slug\":\"${P}d2\"}"
out "update category" '{name, slug, description}'
UNCAT=$(curl -s "$BASE_URL/api/categories" | jq '.[] | select(.slug == "uncategorized") | .category_id')
req admin PUT "/api/admin/categories/$UNCAT" '{"name":"Uncategorized","slug":"misc"}'
out "uncategorized slug cannot change"
req admin PUT "/api/admin/categories/$UNCAT" '{"name":"Uncategorized","slug":"uncategorized","description":"Posts with no category"}'
out "uncategorized name and description can change" '{name, slug}'
req admin DELETE "/api/admin/categories/$UNCAT"
out "uncategorized cannot be deleted"
req admin DELETE /api/admin/categories/999999
out "delete nonexistent category"

echo "# Create posts"
POST_FIELDS='{title, slug, excerpt, content, status, published: (.published_at != null), author: .author_display_name, categories: [.categories[].slug]}'
req user POST /api/admin/posts "{\"title\":\"  \",\"slug\":\"${P}p\"}"
out "blank title"
req user POST /api/admin/posts "{\"title\":\"T\",\"slug\":\"${P}P\"}"
out "invalid slug (uppercase)"
req user POST /api/admin/posts "{\"title\":\"T\",\"slug\":\"${P}p\",\"category_ids\":[999999]}"
out "nonexistent category on create"
req user POST /api/admin/posts "{\"title\":\" 記事 P \",\"slug\":\"${P}p\",\"excerpt\":\"  \"}"
out "create post (no category means uncategorized, draft)" "$POST_FIELDS"
POST_P=$(json .post_id)
req user POST /api/admin/posts "{\"title\":\"重複\",\"slug\":\"${P}p\"}"
out "duplicate post slug"
req user POST /api/admin/posts "{\"title\":\"Q\",\"slug\":\"${P}q\",\"status\":\"published\",\"category_ids\":[$CAT_C,$CAT_C,$CAT_D],\"excerpt\":\" 抜粋 \",\"content\":\" 本文 \"}"
out "published without publish time uses now, duplicate categories collapse" "$POST_FIELDS"
POST_Q=$(json .post_id); Q_PUBLISHED=$(json .published_at)
req user POST /api/admin/posts "{\"title\":\"R\",\"slug\":\"${P}r\",\"status\":\"draft\",\"published_at\":\"2030-01-01T00:00:00Z\",\"category_ids\":[]}"
out "draft keeps publish time, empty categories mean uncategorized" "$POST_FIELDS + {published_at}"
POST_R=$(json .post_id)

echo "# Update posts"
req admin POST /api/admin/posts "{\"title\":\"admin の記事\",\"slug\":\"${P}x\"}"
out "admin's post" '.author_display_name'
POST_X=$(json .post_id)
req user PUT /api/admin/posts/999999 '{"title":"T","slug":"t"}'
out "update nonexistent post"
req user PUT "/api/admin/posts/$POST_X" "{\"title\":\"T\",\"slug\":\"${P}x\"}"
out "editor can edit others' posts" '{title, author: .author_display_name}'
req admin PUT "/api/admin/users/$USER_A" "{\"email\":\"${P}a2@example.com\",\"display_name\":\"A2\",\"role\":\"author\",\"is_active\":true}"
out "make A an author" '.role'
req user PUT "/api/admin/posts/$POST_X" "{\"title\":\"T2\",\"slug\":\"${P}x\"}"
out "author cannot edit others' posts"
req user PUT "/api/admin/posts/$POST_Q" "{\"title\":\"Q\",\"slug\":\"${P}p\",\"status\":\"published\"}"
out "duplicate slug on post update"
req user PUT "/api/admin/posts/$POST_Q" "{\"title\":\" Q2 \",\"slug\":\"${P}q\",\"status\":\"published\"}"
out "omitted publish time keeps existing value (omitted categories unchanged)" "$POST_FIELDS + {same_published_at: (.published_at == \"$Q_PUBLISHED\")}"
req user PUT "/api/admin/posts/$POST_Q" "{\"title\":\"Q3\",\"slug\":\"${P}q\",\"status\":\"private\",\"category_ids\":[]}"
out "private without publish time is null, empty categories mean uncategorized" "$POST_FIELDS"
req user PUT "/api/admin/posts/$POST_Q" "{\"title\":\"Q4\",\"slug\":\"${P}q\",\"status\":\"published\",\"category_ids\":[$CAT_D]}"
out "published with no publish time uses now" "$POST_FIELDS"
req user PUT "/api/admin/posts/$POST_R" "{\"title\":\"R\",\"slug\":\"${P}r\",\"category_ids\":[999999]}"
out "nonexistent category on update"
req anon GET "/api/posts?category=${P}d2"
out "public category filter" '{total, slugs: [.items[].slug]}'
req anon GET /api/categories
out "category post counts" "[.[] | select(.slug | startswith(\"$P\")) | {slug, post_count, published_post_count}]"

echo "# Delete posts"
req user DELETE /api/admin/posts/999999
out "delete nonexistent post"
req user DELETE "/api/admin/posts/$POST_X"
out "author cannot delete others' posts"
req user DELETE "/api/admin/posts/$POST_R"
out "delete own post"
req admin DELETE "/api/admin/categories/$CAT_D"
out "delete category that has posts"
req admin GET "/api/admin/posts/$POST_Q"
out "deleted category is removed from posts" '[.categories[].slug]'

echo "# Delete users"
req admin DELETE "/api/admin/users/$USER_A"
out "posts require a reassignee"
req admin DELETE "/api/admin/users/$USER_A?reassign_to=$USER_A"
out "reassignee is the user itself"
req admin DELETE "/api/admin/users/$USER_A?reassign_to=999999"
out "nonexistent reassignee"
req admin DELETE "/api/admin/users/$USER_A?reassign_to=$USER_B"
out "delete with reassignment"
req user GET /api/auth/me
out "session of deleted user"
req admin GET "/api/admin/posts/$POST_P"
out "posts belong to the reassignee" '.author_display_name'
req admin DELETE "/api/admin/users/$USER_B?reassign_to=1"
out "delete B (has posts) with reassignment"
req admin DELETE /api/admin/users/999999
out "delete nonexistent user"

echo "# Cleanup"
req admin DELETE "/api/admin/posts/$POST_P"
out "delete post P"
req admin DELETE "/api/admin/posts/$POST_Q"
out "delete post Q"
req admin DELETE "/api/admin/posts/$POST_X"
out "delete post X"
req admin DELETE "/api/admin/categories/$CAT_C"
out "delete category C"
