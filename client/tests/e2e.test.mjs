// E2E テスト: 起動中のサーバー（クライアントを配信している）をブラウザで操作する
//
//   BASE_URL=http://localhost:3000 node --test tests/e2e.test.mjs
//
// * 前提: ../sql/setup.sh で作り直した直後の DB（初期データの admin / admin と hello-world がある）。
//   最後に作ったデータを消すので、成功すれば続けて実行できる。
// * SCREENSHOT_DIR を指定すると、主要な画面のスクリーンショットと manifest.json を保存する
//   （tests/make-pdf.mjs で PDF にまとめる）。
// * Playwright（chromium）が必要。
import assert from 'node:assert/strict';
import { mkdirSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import { after, before, describe, test } from 'node:test';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');

const BASE_URL = process.env.BASE_URL ?? 'http://localhost:3000';
const SHOT_DIR = process.env.SCREENSHOT_DIR ?? '';
const TIMEOUT = 10_000;

let browser;
let context;
let page;
const pageErrors = [];
const shots = [];

/** スクリーンショット（SCREENSHOT_DIR があるときだけ） */
async function shot(name, title, caption, target = page) {
  if (!SHOT_DIR) return;
  await target.evaluate(() => document.fonts.ready);
  const file = `${String(shots.length + 1).padStart(2, '0')}-${name}.png`;
  await target.screenshot({ path: join(SHOT_DIR, file), fullPage: true });
  shots.push({ file, title, caption, viewport: target.viewportSize() });
}

async function newPage(ctx) {
  const p = await ctx.newPage();
  p.setDefaultTimeout(TIMEOUT);
  p.on('pageerror', (err) => pageErrors.push(err.message));
  p.on('dialog', (dialog) => dialog.accept()); // confirm() は常に OK
  return p;
}

async function newContext(options = {}) {
  return browser.newContext({ baseURL: BASE_URL, viewport: { width: 1280, height: 800 }, deviceScaleFactor: 2, locale: 'ja-JP', timezoneId: 'Asia/Tokyo', ...options });
}

/** 表示中の通知（トースト）を待つ */
async function toast(p, text) {
  await p.locator('.toast', { hasText: text }).first().waitFor();
}

async function closeToasts(p) {
  for (const b of await p.locator('.toast-close').all()) await b.click().catch(() => {});
  await p.locator('.toast').first().waitFor({ state: 'detached' }).catch(() => {});
}

async function login(p, loginName, password) {
  await p.goto('/login');
  await p.fill('input[name=login]', loginName);
  await p.fill('input[name=password]', password);
  await p.click('button[type=submit]');
}

async function waitLoaded(p) {
  await p.locator('.loading').first().waitFor({ state: 'detached' });
  await p.locator('.table.is-loading').first().waitFor({ state: 'detached' });
}

before(async () => {
  if (SHOT_DIR) mkdirSync(SHOT_DIR, { recursive: true });
  browser = await chromium.launch();
  context = await newContext();
  page = await newPage(context);
});

after(async () => {
  if (SHOT_DIR) writeFileSync(join(SHOT_DIR, 'manifest.json'), JSON.stringify({ baseUrl: BASE_URL, shots }, null, 2));
  await browser?.close();
});

describe('公開側', () => {
  test('トップページに公開記事とカテゴリが表示される', async () => {
    await page.goto('/');
    const card = page.locator('.post-card', { hasText: 'Hello world!' });
    await card.waitFor();
    assert.match(await card.innerText(), /未分類/);
    assert.match(await page.locator('.category-list').innerText(), /未分類\s*1/);
    assert.equal(await page.title(), 'wp-like');
    await shot('home', 'トップページ（公開側）', '公開中の記事の一覧。右はカテゴリのウィジェット（公開記事のあるカテゴリと件数）。');
  });

  test('記事のページ', async () => {
    await page.click('text=続きを読む');
    await page.waitForURL('**/posts/hello-world');
    await page.locator('h1.post-title', { hasText: 'Hello world!' }).waitFor();
    assert.equal(await page.title(), 'Hello world! | wp-like');
    await shot('post', '記事のページ', 'スラッグの URL（/posts/hello-world）で記事を表示。本文の HTML は無害化してから表示する。');
  });

  test('存在しない記事・ページ', async () => {
    await page.goto('/posts/no-such-post');
    await page.locator('h1', { hasText: '記事が見つかりません' }).waitFor();
    await page.goto('/no/such/page');
    await page.locator('h1', { hasText: 'ページが見つかりません' }).waitFor();
    await shot('not-found', '404 ページ', 'ルートに一致しない URL。サーバーは /api 以外の GET に index.html を返し、Vue Router が 404 画面を出す。');
  });
});

describe('ログイン', () => {
  test('未ログインで管理画面を開くとログイン画面に移る', async () => {
    await page.goto('/admin/categories');
    await page.waitForURL(/\/login\?redirect=/);
    assert.equal(new URL(page.url()).searchParams.get('redirect'), '/admin/categories');
    await shot('login', 'ログイン画面', '未ログインで管理画面を開くと、戻り先（redirect）付きでログイン画面に移る。');
  });

  test('パスワードが違うとエラーを表示する', async () => {
    await page.fill('input[name=login]', 'admin');
    await page.fill('input[name=password]', 'wrong-password');
    await page.click('button[type=submit]');
    await page.locator('.alert-error', { hasText: 'ログイン名またはパスワードが違います。' }).waitFor();
    assert.equal(await page.inputValue('input[name=password]'), '');
    await shot('login-error', 'ログイン失敗', 'サーバーの 401 を日本語のメッセージで表示し、パスワード欄を空にする。');
  });

  test('ログインすると元の画面に戻る', async () => {
    await page.fill('input[name=password]', 'admin');
    await page.click('button[type=submit]');
    await page.waitForURL('**/admin/categories');
    await page.locator('.admin-bar-name', { hasText: '管理者' }).waitFor();
  });
});

describe('管理画面（admin）', () => {
  test('カテゴリの入力チェックと作成', async () => {
    await waitLoaded(page);
    await page.fill('input[name=name]', '技術');
    await page.click('button:has-text("追加")');
    await page.locator('.field-error', { hasText: 'スラッグは' }).waitFor(); // 日本語の名前からはスラッグを作れない
    await page.fill('input[name=slug]', 'tech');
    await page.fill('textarea[name=description]', 'プログラミングと Web 開発の記事');
    await page.click('button:has-text("追加")');
    await toast(page, 'カテゴリ「技術」を作成しました。');
    await page.locator('tr', { hasText: 'tech' }).waitFor();

    await page.fill('input[name=name]', 'Daily Life');
    assert.equal(await page.inputValue('input[name=slug]'), 'daily-life'); // 英語の名前からは自動
    await page.click('button:has-text("追加")');
    await toast(page, 'カテゴリ「Daily Life」を作成しました。');
    await page.locator('tr', { hasText: 'daily-life' }).waitFor();

    await page.fill('input[name=name]', '技術');
    await page.fill('input[name=slug]', 'tech-2');
    await page.click('button:has-text("追加")');
    await page.locator('.alert-error', { hasText: 'このカテゴリ名はすでに使われています。' }).waitFor();
    await page.fill('input[name=name]', '');
    await page.fill('input[name=slug]', '');
    await page.locator('tr', { hasText: 'uncategorized' }).getByRole('button', { name: '編集' }).click();
    assert.ok(await page.locator('input[name=slug]').isDisabled()); // 「未分類」のスラッグは変更できない
    assert.equal(await page.locator('tr', { hasText: 'uncategorized' }).getByRole('button', { name: '削除' }).count(), 0);
    await page.click('button:has-text("キャンセル")');
    await closeToasts(page);
    await page.locator('tr', { hasText: 'daily-life' }).getByRole('button', { name: '編集' }).click();
    assert.ok(!(await page.locator('input[name=slug]').isDisabled()));
    await shot('categories', 'カテゴリ（admin）', '一覧の行の「編集」で左のフォームに読み込む。スラッグは英語の名前から自動で作る。重複などのエラーはフォームに表示。');
    await page.click('button:has-text("キャンセル")');
  });

  test('記事一覧', async () => {
    await page.click('.admin-menu >> text=記事');
    await page.waitForURL('**/admin/posts');
    await page.locator('td', { hasText: 'Hello world!' }).waitFor();
    await shot('admin-posts', '記事一覧（admin）', '状態・カテゴリ・自分の記事・キーワードで絞り込める。条件は URL のクエリに入る。');
  });

  test('新しい記事: 入力チェック', async () => {
    await page.click('.page-header >> text=新規追加');
    await page.waitForURL('**/admin/posts/new');
    await page.click('button[type=submit]');
    await page.locator('.field-error', { hasText: 'タイトルを入力してください。' }).waitFor();
    await page.locator('.field-error', { hasText: 'スラッグは' }).waitFor();
    await shot('post-new-invalid', '新しい記事: 入力チェック', 'タイトルとスラッグはクライアントでも検査する（サーバー・DB でも検査する）。');
  });

  test('新しい記事: 作成して公開', async () => {
    await page.fill('input[name=title]', 'Getting Started with wp-like');
    assert.equal(await page.inputValue('input[name=slug]'), 'getting-started-with-wp-like');
    await page.fill(
      'textarea[name=content]',
      [
        '<p>wp-like は <strong>Haskell</strong> と <strong>SQL Server</strong> で動く小さなブログです。</p>',
        '<h2>特徴</h2>',
        '<ul><li>ビルド不要の Vue 3 クライアント</li><li>ストアドプロシージャ経由の更新</li></ul>',
        '<blockquote>シンプルに始めて、必要になったら育てる。</blockquote>',
        '<p><a href="javascript:alert(1)">危ないリンク</a> と <a href="https://example.com/">安全なリンク</a></p>',
        '<img src="/no-image.png" alt="" onerror="window.__xss = 1">',
        '<script>window.__xss = 2</script>',
      ].join('\n'),
    );
    await page.fill('textarea[name=excerpt]', 'Haskell・SQL Server・Vue 3 で作るブログの紹介。');
    await page.selectOption('select[name=status]', 'published');
    await page.check('label:has-text("技術") input');
    await shot('post-new-filled', '新しい記事: 入力', 'タイトル（英数字）からスラッグを自動で作る。本文は HTML。右側で状態・公開日時・カテゴリを選ぶ。');
    await page.click('button[type=submit]');
    await page.waitForURL(/\/admin\/posts\/\d+$/);
    await toast(page, '記事を作成しました。');
    await page.locator('.meta-list', { hasText: '管理者' }).waitFor();
    await page.locator('a', { hasText: '記事を表示' }).waitFor();
    await shot('post-edit-saved', '記事の編集（保存後）', '作成後は編集画面に移る。公開中の記事には「記事を表示」リンク、著者・作成・更新日時を表示。');
  });

  test('スラッグの重複はサーバーのエラーを表示する', async () => {
    await page.goto('/admin/posts/new');
    await page.fill('input[name=title]', '重複テスト');
    await page.fill('input[name=slug]', 'hello-world');
    await page.click('button[type=submit]');
    await page.locator('.alert-error', { hasText: 'このスラッグはすでに使われています。' }).waitFor();
  });

  test('下書きを作る（公開側には出ない）', async () => {
    await page.goto('/admin/posts/new');
    await page.fill('input[name=title]', '下書きの記事');
    await page.fill('input[name=slug]', 'draft-post');
    await page.fill('textarea[name=content]', '<p>まだ公開しない記事です。</p>');
    await page.check('label:has-text("Daily Life") input');
    await page.click('button[type=submit]');
    await toast(page, '記事を作成しました。');
  });

  test('記事一覧の絞り込み', async () => {
    await page.goto('/admin/posts');
    await page.selectOption('select[name=status]', 'draft');
    await page.click('button:has-text("絞り込み")');
    await page.waitForURL('**/admin/posts?status=draft');
    await waitLoaded(page);
    const rows = page.locator('tbody tr');
    assert.equal(await rows.count(), 1);
    assert.match(await rows.first().innerText(), /下書きの記事/);

    await page.selectOption('select[name=status]', '');
    await page.fill('input[name=search]', 'Haskell');
    await page.click('button:has-text("絞り込み")');
    await page.waitForURL('**/admin/posts?search=Haskell');
    await waitLoaded(page);
    assert.equal(await rows.count(), 1);
    assert.match(await rows.first().innerText(), /Getting Started/);

    await page.click('button:has-text("解除")');
    await page.waitForURL(/\/admin\/posts$/);
    await waitLoaded(page);
    assert.equal(await rows.count(), 3);
    await closeToasts(page);
    await shot('admin-posts-3', '記事一覧（記事を追加した後）', '公開・下書きの記事が並ぶ。状態はバッジで表示。');
  });

  test('公開側: 新しい記事とカテゴリ別の一覧', async () => {
    const pub = await newPage(context);
    await pub.goto('/');
    await pub.locator('.post-card', { hasText: 'Getting Started with wp-like' }).waitFor();
    assert.equal(await pub.locator('.post-card', { hasText: '下書きの記事' }).count(), 0);
    assert.match(await pub.locator('.category-list').innerText(), /技術\s*1/);
    assert.doesNotMatch(await pub.locator('.category-list').innerText(), /Daily Life/); // 公開記事がない

    await pub.click('.category-list >> text=技術');
    await pub.waitForURL('**/category/tech');
    await pub.locator('.archive-title', { hasText: '技術' }).waitFor();
    await pub.locator('.post-card', { hasText: 'Getting Started with wp-like' }).waitFor();
    assert.equal(await pub.locator('.post-card').count(), 1);
    await shot('category', 'カテゴリ別の記事一覧（公開側）', '/category/tech。カテゴリの名前と説明を見出しに出す。', pub);

    await pub.goto('/posts/draft-post');
    await pub.locator('h1', { hasText: '記事が見つかりません' }).waitFor();
    await pub.close();
  });

  test('公開側: 本文の無害化（XSS 対策）', async () => {
    const pub = await newPage(context);
    await pub.goto('/posts/getting-started-with-wp-like');
    const content = pub.locator('.post-content');
    await content.locator('h2', { hasText: '特徴' }).waitFor();
    await pub.waitForTimeout(300); // 画像の読み込み失敗（onerror）を待つ
    assert.equal(await pub.evaluate(() => window.__xss), undefined);
    assert.equal(await content.locator('script').count(), 0);
    assert.equal(await content.locator('img').getAttribute('onerror'), null);
    assert.equal(await content.locator('a', { hasText: '危ないリンク' }).getAttribute('href'), null);
    assert.equal(await content.locator('a', { hasText: '安全なリンク' }).getAttribute('href'), 'https://example.com/');
    assert.equal(await content.locator('a', { hasText: '安全なリンク' }).getAttribute('rel'), 'noopener noreferrer nofollow');
    await shot('post-sanitized', '記事のページ（無害化した本文）', 'script・onerror 属性・javascript: の URL を取り除いて表示する。見出し・リスト・引用などは残す。', pub);
    await pub.close();
  });

  test('sanitizeHtml の単体テスト（ブラウザ内）', async () => {
    const result = await page.evaluate(async () => {
      const { sanitizeHtml, isSafeUrl } = await import('/js/sanitize.js');
      return {
        unknownTag: sanitizeHtml('<p>a<custom-x>b</custom-x><font color="red">c</font></p>'),
        style: sanitizeHtml('<p style="color:red" onclick="x()">t</p><style>p{}</style>'),
        iframe: sanitizeHtml('<iframe src="https://evil.example"></iframe>ok'),
        comment: sanitizeHtml('<!-- c -->t'),
        urls: ['https://a', 'mailto:a@b', '/x', 'x.html', '#a', 'javascript:alert(1)', ' JaVaScRiPt:x', 'java\tscript:x', 'data:text/html,x'].map(isSafeUrl),
        img: sanitizeHtml('<img src="data:image/svg+xml,x" alt="a">'),
      };
    });
    assert.equal(result.unknownTag, '<p>abc</p>');
    assert.equal(result.style, '<p>t</p>');
    assert.equal(result.iframe, 'ok');
    assert.equal(result.comment, 't');
    assert.deepEqual(result.urls, [true, true, true, true, true, false, false, false, false]);
    assert.equal(result.img, '<img alt="a">');
  });

  test('ユーザーの作成', async () => {
    await page.click('.admin-menu >> text=ユーザー');
    await page.waitForURL('**/admin/users');
    await page.click('.page-header >> text=新規追加');
    await page.fill('input[name=login_name]', 'hanako');
    await page.fill('input[name=email]', 'hanako@example.com');
    await page.fill('input[name=display_name]', '山田 花子');
    await page.fill('input[name=password]', 'short');
    await page.click('button:has-text("作成")');
    await page.locator('.field-error', { hasText: 'パスワードは 8 文字以上' }).waitFor();
    await page.fill('input[name=password]', 'hanako-pass');
    await page.click('button:has-text("作成")');
    await toast(page, 'ユーザー「山田 花子」を作成しました。');
    await page.waitForURL(/\/admin\/users\/\d+$/);
    assert.equal(await page.inputValue('select[name=role]'), 'author');
    assert.ok(await page.locator('input[name=login_name]').isDisabled());
    await closeToasts(page);
    await shot('user-edit', 'ユーザーの編集（admin）', '基本情報・パスワードの再設定・削除（記事の引き継ぎ先を選ぶ）。ログイン名は変更できない。');

    await page.goto('/admin/users');
    await page.locator('td.cell-title', { hasText: 'hanako' }).waitFor();
    await shot('users', 'ユーザー一覧（admin）', '権限（管理者・編集者・投稿者）と有効・無効を表示。');
  });

  test('最後の管理者は降格できない', async () => {
    await page.click('text=admin');
    await page.waitForURL(/\/admin\/users\/1$/);
    await page.selectOption('select[name=role]', 'editor');
    await page.click('button:has-text("保存")');
    await page.locator('.alert-error', { hasText: '最後の管理者は降格・無効化できません。' }).waitFor();
  });
});

describe('投稿者（author）', () => {
  let ctx;
  let p;

  before(async () => {
    ctx = await newContext();
    p = await newPage(ctx);
  });
  after(async () => ctx.close());

  test('メールアドレスでログインできる。ユーザー管理のメニューはない', async () => {
    await login(p, 'hanako@example.com', 'hanako-pass');
    await p.waitForURL('**/admin/posts');
    await p.locator('.admin-bar-name', { hasText: '山田 花子' }).waitFor();
    assert.equal(await p.locator('.admin-menu >> text=ユーザー').count(), 0);
  });

  test('ほかの人の記事は閲覧のみ', async () => {
    await waitLoaded(p);
    await p.click('text=Getting Started with wp-like');
    await p.locator('.alert-info', { hasText: '閲覧のみ' }).waitFor();
    assert.ok(await p.locator('input[name=title]').isDisabled());
    assert.equal(await p.locator('button[type=submit]').count(), 0);
    await shot('author-readonly', '投稿者が他人の記事を開いたとき', '投稿者は自分の記事だけ編集できる（サーバーのストアドでも検査）。フォームは無効になり、保存ボタンは出ない。', p);
  });

  test('ユーザー管理の画面は開けない', async () => {
    await p.goto('/admin/users');
    await p.waitForURL('**/admin/posts');
    await toast(p, 'この画面を開く権限がありません。');
  });

  test('カテゴリは閲覧のみ', async () => {
    await p.goto('/admin/categories');
    await p.locator('.alert-info', { hasText: '編集者と管理者だけ' }).waitFor();
    assert.equal(await p.locator('input[name=name]').count(), 0);
  });

  test('自分の記事を作る（カテゴリなしなら未分類）', async () => {
    await p.goto('/admin/posts/new');
    await p.fill('input[name=title]', 'はじめての投稿');
    assert.equal(await p.inputValue('input[name=slug]'), '');
    await p.fill('input[name=slug]', 'my-first-post');
    await p.fill('textarea[name=content]', '<p>投稿者の記事です。</p>');
    await p.selectOption('select[name=status]', 'published');
    await p.click('button[type=submit]');
    await toast(p, '記事を作成しました。');
    assert.ok(await p.locator('label:has-text("未分類") input').isChecked());
  });

  test('自分の記事だけに絞り込む', async () => {
    await p.goto('/admin/posts');
    await p.check('input[name=mine]');
    await p.click('button:has-text("絞り込み")');
    await p.waitForURL('**/admin/posts?mine=1');
    await waitLoaded(p);
    assert.equal(await p.locator('tbody tr').count(), 1);
    assert.match(await p.locator('tbody tr').first().innerText(), /はじめての投稿/);
  });

  test('パスワードの変更', async () => {
    await p.click('.admin-menu >> text=プロフィール');
    await p.waitForURL('**/admin/profile');
    await p.fill('input[name=current_password]', 'hanako-pass');
    await p.fill('input[name=new_password]', 'hanako-pass-2');
    await p.fill('input[name=confirm_password]', 'hanako-pass-3');
    await p.click('button:has-text("変更")');
    await p.locator('.alert-error', { hasText: '一致しません' }).waitFor();
    await shot('profile', 'プロフィールとパスワードの変更', '確認用のパスワードが一致しないときはクライアントでエラーにする。', p);

    await p.fill('input[name=current_password]', 'wrong-pass');
    await p.fill('input[name=confirm_password]', 'hanako-pass-2');
    await p.click('button:has-text("変更")');
    await p.locator('.alert-error', { hasText: '現在のパスワードが違います。' }).waitFor();

    await p.fill('input[name=current_password]', 'hanako-pass');
    await p.click('button:has-text("変更")');
    await toast(p, 'パスワードを変更しました。');
  });

  test('ログアウト', async () => {
    await p.click('button:has-text("ログアウト")');
    await p.waitForURL('**/login');
    await login(p, 'hanako', 'hanako-pass-2');
    await p.waitForURL('**/admin/posts');
    await p.locator('.admin-bar-name', { hasText: '山田 花子' }).waitFor();
    await waitLoaded(p);
  });

  test('セッションが切れたらログイン画面に戻る', async () => {
    await ctx.clearCookies();
    await p.click('.admin-menu >> text=カテゴリ');
    await p.waitForURL(/\/login\?redirect=/);
    await toast(p, 'ログインの有効期限が切れました。');
  });
});

describe('狭い画面（スマートフォン）', () => {
  test('公開側と管理画面のメニュー', async () => {
    const ctx = await newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true });
    const p = await newPage(ctx);
    await p.goto('/');
    await p.locator('.post-card').first().waitFor();
    await shot('mobile-home', 'スマートフォン: トップページ', '幅 390px。サイドバーは記事の下に回る。', p);

    await login(p, 'admin', 'admin');
    await p.waitForURL('**/admin/posts');
    await waitLoaded(p);
    assert.ok(!(await p.locator('.admin-menu').isVisible()));
    await p.click('.admin-menu-toggle');
    await p.locator('.admin-menu').waitFor({ state: 'visible' });
    await shot('mobile-admin', 'スマートフォン: 管理画面のメニュー', '☰ でメニューを開く。表は横にスクロールできる。', p);
    await ctx.close();
  });
});

describe('後片付け（admin）', () => {
  test('記事を持つユーザーは引き継ぎ先なしでは削除できない', async () => {
    await page.goto('/admin/users');
    await page.click('td.cell-title >> text=hanako');
    await page.click('button:has-text("このユーザーを削除")');
    await page.locator('.alert-error', { hasText: '記事の引き継ぎ先を選んでください。' }).waitFor();
  });

  test('記事を引き継いでユーザーを削除する', async () => {
    await page.selectOption('select[name=reassign_to]', { label: '管理者（admin）' });
    await page.click('button:has-text("このユーザーを削除")');
    await toast(page, 'ユーザー「山田 花子」を削除しました。');
    await page.waitForURL('**/admin/users');
    await waitLoaded(page);
    assert.equal(await page.locator('td.cell-title', { hasText: 'hanako' }).count(), 0);
  });

  test('作った記事とカテゴリを削除する', async () => {
    for (const title of ['はじめての投稿', '下書きの記事', 'Getting Started with wp-like']) {
      await page.goto('/admin/posts');
      await page.click(`text=${title}`);
      await page.locator('input[name=title]').waitFor();
      await page.click('button:has-text("削除")');
      await toast(page, '記事を削除しました。');
      await page.waitForURL(/\/admin\/posts$/);
    }
    await page.goto('/admin/categories');
    for (const slug of ['tech', 'daily-life']) {
      await page.locator('tr', { hasText: slug }).getByRole('button', { name: '削除' }).click();
      await toast(page, 'を削除しました。');
      await page.locator('code', { hasText: new RegExp(`^${slug}$`) }).waitFor({ state: 'detached' });
    }
    await page.goto('/');
    await page.locator('.post-card').first().waitFor();
    assert.equal(await page.locator('.post-card').count(), 1);
  });

  test('ページでスクリプトのエラーが起きていない', () => {
    assert.deepEqual(pageErrors, []);
  });
});
