# client — Vue 3 クライアント（ビルドなし）

公開側のブログと管理画面。サーバー（`../server`）が静的ファイルとして配信する。

- Vue 3 + vue-router を **importmap** で読み込む ES モジュール。コンパイル・バンドルはしない。
- コンポーネントは Composition API（`setup()`）。
- テンプレートは `index.html` の `<template id="tpl-...">` に書き、コンポーネントから `template: '#tpl-...'` で参照する
  （Vue の実行時コンパイラ付きのビルド `vue.esm-browser.prod.js` を使う）。
- Vue と vue-router は `vendor/` に同梱している（CDN に依存しない）。差し替えるときは npm のパッケージの
  `dist/vue.esm-browser.prod.js` と `dist/vue-router.esm-browser.prod.js` をコピーする。

## 構成

```
index.html              importmap と、すべてのテンプレート
css/style.css
js/main.js              ルーティング、ログインの確認（ナビゲーションガード）、起動
js/api.js               fetch のラッパー（エラーは ApiError。メッセージの日本語化）
js/auth.js              ログイン中のユーザー（共有の reactive な状態）
js/format.js            日時・スラッグなどの変換（DOM を使わない純粋な関数）
js/sanitize.js          記事本文の HTML の無害化（XSS 対策）
js/notify.js            画面右上の通知
js/components.js        ページ送り、状態のバッジ
js/pages/*.js           画面
vendor/                 Vue, vue-router（MIT）
tests/                  テスト
```

### in-DOM テンプレートの注意

テンプレートはブラウザが HTML として解析するので、単一ファイルコンポーネントとは書き方が少し違う。

- 属性名は小文字になる → props はケバブケースで渡す（`:per-page="..."`）
- 自己終了タグは使えない → `<app-pager ...></app-pager>`
- `<table>` の中に独自のコンポーネントを直接置かない（HTML の解析で外に出される）

## 画面

| URL | 画面 | 権限 |
|---|---|---|
| `/` | 公開記事の一覧 | |
| `/category/:slug` | カテゴリ別の公開記事 | |
| `/posts/:slug` | 記事 | |
| `/login` | ログイン（`?redirect=` で戻り先） | |
| `/admin/posts` | 記事の一覧（状態・カテゴリ・自分の記事・キーワードで絞り込み） | ログイン |
| `/admin/posts/new`, `/admin/posts/:id` | 記事の作成・編集・削除（他人の記事は閲覧のみ） | ログイン |
| `/admin/categories` | カテゴリの一覧・作成・編集・削除 | 変更は editor / admin |
| `/admin/users`, `/admin/users/new`, `/admin/users/:id` | ユーザーの管理 | admin |
| `/admin/profile` | 自分の情報とパスワードの変更 | ログイン |

- 権限の検査はクライアントでは表示の切り替えだけ。実際の検査はサーバー（とストアド）で行う。
- 管理画面で 401（セッション切れ）になったら、ログイン画面に戻る。
- 記事の本文は HTML。投稿者（author）も書けるので、表示前に `sanitizeHtml` で許可したタグ・属性だけを残す
  （script・iframe・on* 属性・style 属性・`javascript:` の URL などを除く）。

## 開発

サーバーを起動すれば、`http://localhost:3000/` で動く（`../server/README.md`）。ファイルを保存してブラウザを再読み込みするだけで反映される。

## テスト

```bash
cd client

# 単体テスト（format.js, api.js の純粋な関数）
node --test tests/unit.test.mjs

# E2E テスト（起動中のサーバーをブラウザで操作する。Playwright が必要）
#   ../sql/setup.sh で作り直した直後の DB で実行する。作ったデータは最後に消す。
BASE_URL=http://localhost:3000 node --test tests/e2e.test.mjs

# 主要な画面のスクリーンショットを撮って PDF にまとめる
SCREENSHOT_DIR=/tmp/shots node --test tests/e2e.test.mjs
node tests/make-pdf.mjs /tmp/shots screens.pdf
```

E2E テストの内容: 公開側の表示と 404、ログイン（失敗・戻り先）、カテゴリと記事の作成・入力チェック・重複エラー、
絞り込み、公開側への反映、本文の無害化（XSS）、ユーザーの作成、最後の管理者の保護、投稿者の権限（閲覧のみ・
画面の制限）、パスワードの変更、セッション切れ、スマートフォンの表示、記事の引き継ぎとユーザーの削除。
