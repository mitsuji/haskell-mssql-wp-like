// E2E tests: drive a running server (which serves the client) in a browser
//
//   BASE_URL=http://localhost:3000 node --test tests/e2e.test.mjs
//
// * Assumes a DB freshly recreated by ../sql/setup.sh (with the seed admin / admin and hello-world).
//   The data created is deleted at the end, so a successful run can be repeated.
// * With SCREENSHOT_DIR set, saves screenshots of the main screens and a manifest.json
//   (combined into a PDF by tests/make-pdf.mjs).
// * Requires Playwright (chromium).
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

/** Take a screenshot (only when SCREENSHOT_DIR is set) */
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
  p.on('dialog', (dialog) => dialog.accept()); // always accept confirm()
  return p;
}

async function newContext(options = {}) {
  return browser.newContext({ baseURL: BASE_URL, viewport: { width: 1280, height: 800 }, deviceScaleFactor: 2, locale: 'ja-JP', timezoneId: 'Asia/Tokyo', ...options });
}

/** Wait for a visible notification (toast) */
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

describe('public site', () => {
  test('home page shows published posts and categories', async () => {
    await page.goto('/');
    const card = page.locator('.post-card', { hasText: 'Hello world!' });
    await card.waitFor();
    assert.match(await card.innerText(), /未分類/);
    assert.match(await page.locator('.category-list').innerText(), /未分類\s*1/);
    assert.equal(await page.title(), 'wp-like');
    await shot('home', 'Home page (public)', 'List of published posts. On the right, the category widget (categories with published posts and their counts).');
  });

  test('post page', async () => {
    await page.click('text=続きを読む');
    await page.waitForURL('**/posts/hello-world');
    await page.locator('h1.post-title', { hasText: 'Hello world!' }).waitFor();
    assert.equal(await page.title(), 'Hello world! | wp-like');
    await shot('post', 'Post page', 'Shows a post at its slug URL (/posts/hello-world). The content HTML is sanitized before display.');
  });

  test('nonexistent post and page', async () => {
    await page.goto('/posts/no-such-post');
    await page.locator('h1', { hasText: '記事が見つかりません' }).waitFor();
    await page.goto('/no/such/page');
    await page.locator('h1', { hasText: 'ページが見つかりません' }).waitFor();
    await shot('not-found', '404 page', 'A URL matching no route. The server returns index.html for GETs outside /api, and Vue Router shows the 404 screen.');
  });
});

describe('login', () => {
  test('opening the admin without login redirects to the login screen', async () => {
    await page.goto('/admin/categories');
    await page.waitForURL(/\/login\?redirect=/);
    assert.equal(new URL(page.url()).searchParams.get('redirect'), '/admin/categories');
    await shot('login', 'Login screen', 'Opening the admin without logging in moves to the login screen with a return target (redirect).');
  });

  test('wrong password shows an error', async () => {
    await page.fill('input[name=login]', 'admin');
    await page.fill('input[name=password]', 'wrong-password');
    await page.click('button[type=submit]');
    await page.locator('.alert-error', { hasText: 'ログイン名またはパスワードが違います。' }).waitFor();
    assert.equal(await page.inputValue('input[name=password]'), '');
    await shot('login-error', 'Login failure', 'Shows the server 401 as a Japanese message and clears the password field.');
  });

  test('logging in returns to the original screen', async () => {
    await page.fill('input[name=password]', 'admin');
    await page.click('button[type=submit]');
    await page.waitForURL('**/admin/categories');
    await page.locator('.admin-bar-name', { hasText: '管理者' }).waitFor();
  });
});

describe('admin screens (admin)', () => {
  test('category validation and creation', async () => {
    await waitLoaded(page);
    await page.fill('input[name=name]', '技術');
    await page.click('button:has-text("追加")');
    await page.locator('.field-error', { hasText: 'スラッグは' }).waitFor(); // no slug can be generated from a Japanese name
    await page.fill('input[name=slug]', 'tech');
    await page.fill('textarea[name=description]', 'プログラミングと Web 開発の記事');
    await page.click('button:has-text("追加")');
    await toast(page, 'カテゴリ「技術」を作成しました。');
    await page.locator('tr', { hasText: 'tech' }).waitFor();

    await page.fill('input[name=name]', 'Daily Life');
    assert.equal(await page.inputValue('input[name=slug]'), 'daily-life'); // generated automatically from an English name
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
    assert.ok(await page.locator('input[name=slug]').isDisabled()); // the slug of the uncategorized category cannot be changed
    assert.equal(await page.locator('tr', { hasText: 'uncategorized' }).getByRole('button', { name: '削除' }).count(), 0);
    await page.click('button:has-text("キャンセル")');
    await closeToasts(page);
    await page.locator('tr', { hasText: 'daily-life' }).getByRole('button', { name: '編集' }).click();
    assert.ok(!(await page.locator('input[name=slug]').isDisabled()));
    await shot('categories', 'Categories (admin)', 'Edit on a list row loads it into the form on the left. The slug is generated from an English name. Errors such as duplicates are shown in the form.');
    await page.click('button:has-text("キャンセル")');
  });

  test('post list', async () => {
    await page.click('.admin-menu >> text=記事');
    await page.waitForURL('**/admin/posts');
    await page.locator('td', { hasText: 'Hello world!' }).waitFor();
    await shot('admin-posts', 'Post list (admin)', 'Filter by status, category, own posts and keyword. The filters are kept in the URL query.');
  });

  test('new post: validation', async () => {
    await page.click('.page-header >> text=新規追加');
    await page.waitForURL('**/admin/posts/new');
    await page.click('button[type=submit]');
    await page.locator('.field-error', { hasText: 'タイトルを入力してください。' }).waitFor();
    await page.locator('.field-error', { hasText: 'スラッグは' }).waitFor();
    await shot('post-new-invalid', 'New post: validation', 'Title and slug are validated on the client too (and also by the server and DB).');
  });

  test('new post: create and publish', async () => {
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
    await shot('post-new-filled', 'New post: input', 'The slug is generated from an alphanumeric title. Content is HTML. Status, publish time and categories are chosen on the right.');
    await page.click('button[type=submit]');
    await page.waitForURL(/\/admin\/posts\/\d+$/);
    await toast(page, '記事を作成しました。');
    await page.locator('.meta-list', { hasText: '管理者' }).waitFor();
    await page.locator('a', { hasText: '記事を表示' }).waitFor();
    await shot('post-edit-saved', 'Post editor (after saving)', 'After creation, moves to the editor. A published post shows a view-post link, the author, and created/updated times.');
  });

  test('duplicate slug shows the server error', async () => {
    await page.goto('/admin/posts/new');
    await page.fill('input[name=title]', '重複テスト');
    await page.fill('input[name=slug]', 'hello-world');
    await page.click('button[type=submit]');
    await page.locator('.alert-error', { hasText: 'このスラッグはすでに使われています。' }).waitFor();
  });

  test('create a draft (not shown publicly)', async () => {
    await page.goto('/admin/posts/new');
    await page.fill('input[name=title]', '下書きの記事');
    await page.fill('input[name=slug]', 'draft-post');
    await page.fill('textarea[name=content]', '<p>まだ公開しない記事です。</p>');
    await page.check('label:has-text("Daily Life") input');
    await page.click('button[type=submit]');
    await toast(page, '記事を作成しました。');
  });

  test('post list filters', async () => {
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
    await shot('admin-posts-3', 'Post list (after adding posts)', 'Published and draft posts are listed. Status is shown as a badge.');
  });

  test('public: new post and per-category list', async () => {
    const pub = await newPage(context);
    await pub.goto('/');
    await pub.locator('.post-card', { hasText: 'Getting Started with wp-like' }).waitFor();
    assert.equal(await pub.locator('.post-card', { hasText: '下書きの記事' }).count(), 0);
    assert.match(await pub.locator('.category-list').innerText(), /技術\s*1/);
    assert.doesNotMatch(await pub.locator('.category-list').innerText(), /Daily Life/); // has no published posts

    await pub.click('.category-list >> text=技術');
    await pub.waitForURL('**/category/tech');
    await pub.locator('.archive-title', { hasText: '技術' }).waitFor();
    await pub.locator('.post-card', { hasText: 'Getting Started with wp-like' }).waitFor();
    assert.equal(await pub.locator('.post-card').count(), 1);
    await shot('category', 'Posts by category (public)', '/category/tech. The category name and description are shown in the heading.', pub);

    await pub.goto('/posts/draft-post');
    await pub.locator('h1', { hasText: '記事が見つかりません' }).waitFor();
    await pub.close();
  });

  test('public: content sanitization (XSS protection)', async () => {
    const pub = await newPage(context);
    await pub.goto('/posts/getting-started-with-wp-like');
    const content = pub.locator('.post-content');
    await content.locator('h2', { hasText: '特徴' }).waitFor();
    await pub.waitForTimeout(300); // wait for the image load failure (onerror)
    assert.equal(await pub.evaluate(() => window.__xss), undefined);
    assert.equal(await content.locator('script').count(), 0);
    assert.equal(await content.locator('img').getAttribute('onerror'), null);
    assert.equal(await content.locator('a', { hasText: '危ないリンク' }).getAttribute('href'), null);
    assert.equal(await content.locator('a', { hasText: '安全なリンク' }).getAttribute('href'), 'https://example.com/');
    assert.equal(await content.locator('a', { hasText: '安全なリンク' }).getAttribute('rel'), 'noopener noreferrer nofollow');
    await shot('post-sanitized', 'Post page (sanitized content)', 'script, onerror attributes and javascript: URLs are removed. Headings, lists, quotes etc. are kept.', pub);
    await pub.close();
  });

  test('sanitizeHtml unit tests (in the browser)', async () => {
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

  test('create a user', async () => {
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
    await shot('user-edit', 'User editor (admin)', 'Basic info, password reset, and deletion (choosing who inherits the posts). The login name cannot be changed.');

    await page.goto('/admin/users');
    await page.locator('td.cell-title', { hasText: 'hanako' }).waitFor();
    await shot('users', 'User list (admin)', 'Shows the role (admin, editor, author) and active/inactive.');
  });

  test('the last admin cannot be demoted', async () => {
    await page.click('text=admin');
    await page.waitForURL(/\/admin\/users\/1$/);
    await page.selectOption('select[name=role]', 'editor');
    await page.click('button:has-text("保存")');
    await page.locator('.alert-error', { hasText: '最後の管理者は降格・無効化できません。' }).waitFor();
  });
});

describe('author', () => {
  let ctx;
  let p;

  before(async () => {
    ctx = await newContext();
    p = await newPage(ctx);
  });
  after(async () => ctx.close());

  test('can log in with email address; no user management menu', async () => {
    await login(p, 'hanako@example.com', 'hanako-pass');
    await p.waitForURL('**/admin/posts');
    await p.locator('.admin-bar-name', { hasText: '山田 花子' }).waitFor();
    assert.equal(await p.locator('.admin-menu >> text=ユーザー').count(), 0);
  });

  test('others\' posts are read-only', async () => {
    await waitLoaded(p);
    await p.click('text=Getting Started with wp-like');
    await p.locator('.alert-info', { hasText: '閲覧のみ' }).waitFor();
    assert.ok(await p.locator('input[name=title]').isDisabled());
    assert.equal(await p.locator('button[type=submit]').count(), 0);
    await shot('author-readonly', 'Author opening another user\'s post', 'Authors can edit only their own posts (also enforced by the server\'s stored procedures). The form is disabled and there is no save button.', p);
  });

  test('cannot open the user management screen', async () => {
    await p.goto('/admin/users');
    await p.waitForURL('**/admin/posts');
    await toast(p, 'この画面を開く権限がありません。');
  });

  test('categories are read-only', async () => {
    await p.goto('/admin/categories');
    await p.locator('.alert-info', { hasText: '編集者と管理者だけ' }).waitFor();
    assert.equal(await p.locator('input[name=name]').count(), 0);
  });

  test('create own post (uncategorized when no category)', async () => {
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

  test('filter to own posts only', async () => {
    await p.goto('/admin/posts');
    await p.check('input[name=mine]');
    await p.click('button:has-text("絞り込み")');
    await p.waitForURL('**/admin/posts?mine=1');
    await waitLoaded(p);
    assert.equal(await p.locator('tbody tr').count(), 1);
    assert.match(await p.locator('tbody tr').first().innerText(), /はじめての投稿/);
  });

  test('change password', async () => {
    await p.click('.admin-menu >> text=プロフィール');
    await p.waitForURL('**/admin/profile');
    await p.fill('input[name=current_password]', 'hanako-pass');
    await p.fill('input[name=new_password]', 'hanako-pass-2');
    await p.fill('input[name=confirm_password]', 'hanako-pass-3');
    await p.click('button:has-text("変更")');
    await p.locator('.alert-error', { hasText: '一致しません' }).waitFor();
    await shot('profile', 'Profile and password change', 'The client reports an error when the confirmation password does not match.', p);

    await p.fill('input[name=current_password]', 'wrong-pass');
    await p.fill('input[name=confirm_password]', 'hanako-pass-2');
    await p.click('button:has-text("変更")');
    await p.locator('.alert-error', { hasText: '現在のパスワードが違います。' }).waitFor();

    await p.fill('input[name=current_password]', 'hanako-pass');
    await p.click('button:has-text("変更")');
    await toast(p, 'パスワードを変更しました。');
  });

  test('log out', async () => {
    await p.click('button:has-text("ログアウト")');
    await p.waitForURL('**/login');
    await login(p, 'hanako', 'hanako-pass-2');
    await p.waitForURL('**/admin/posts');
    await p.locator('.admin-bar-name', { hasText: '山田 花子' }).waitFor();
    await waitLoaded(p);
  });

  test('expired session returns to the login screen', async () => {
    await ctx.clearCookies();
    await p.click('.admin-menu >> text=カテゴリ');
    await p.waitForURL(/\/login\?redirect=/);
    await toast(p, 'ログインの有効期限が切れました。');
  });
});

describe('narrow screen (smartphone)', () => {
  test('public site and admin menu', async () => {
    const ctx = await newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true });
    const p = await newPage(ctx);
    await p.goto('/');
    await p.locator('.post-card').first().waitFor();
    await shot('mobile-home', 'Smartphone: home page', 'Width 390px. The sidebar moves below the posts.', p);

    await login(p, 'admin', 'admin');
    await p.waitForURL('**/admin/posts');
    await waitLoaded(p);
    assert.ok(!(await p.locator('.admin-menu').isVisible()));
    await p.click('.admin-menu-toggle');
    await p.locator('.admin-menu').waitFor({ state: 'visible' });
    await shot('mobile-admin', 'Smartphone: admin menu', '☰ opens the menu. Tables scroll horizontally.', p);
    await ctx.close();
  });
});

describe('cleanup (admin)', () => {
  test('a user with posts cannot be deleted without a reassignee', async () => {
    await page.goto('/admin/users');
    await page.click('td.cell-title >> text=hanako');
    await page.click('button:has-text("このユーザーを削除")');
    await page.locator('.alert-error', { hasText: '記事の引き継ぎ先を選んでください。' }).waitFor();
  });

  test('delete a user, reassigning posts', async () => {
    await page.selectOption('select[name=reassign_to]', { label: '管理者（admin）' });
    await page.click('button:has-text("このユーザーを削除")');
    await toast(page, 'ユーザー「山田 花子」を削除しました。');
    await page.waitForURL('**/admin/users');
    await waitLoaded(page);
    assert.equal(await page.locator('td.cell-title', { hasText: 'hanako' }).count(), 0);
  });

  test('delete the created posts and categories', async () => {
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

  test('no script errors occurred on the pages', () => {
    assert.deepEqual(pageErrors, []);
  });
});
