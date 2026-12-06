// 単体テスト（DOM を使わない関数）: node --test tests/unit.test.mjs
import assert from 'node:assert/strict';
import { describe, test } from 'node:test';
import { ApiError, buildQuery, errorMessage } from '../js/api.js';
import {
  formatDate,
  formatDateTime,
  fromLocalInput,
  isValidSlug,
  pageCount,
  parsePage,
  plainExcerpt,
  safeRedirect,
  slugify,
  toLocalInput,
} from '../js/format.js';

// 日時の表示はブラウザ（ここでは node）のタイムゾーンに依存するので、テストは TZ=Asia/Tokyo で動かす
process.env.TZ = 'Asia/Tokyo';

describe('slugify', () => {
  test('英数字のタイトルからスラッグを作る', () => {
    assert.equal(slugify('Hello World!'), 'hello-world');
    assert.equal(slugify('  Getting Started with wp-like  '), 'getting-started-with-wp-like');
  });
  test('連続・先頭・末尾の区切りはハイフン 1 つにまとめて取り除く', () => {
    assert.equal(slugify('--a  &  b--'), 'a-b');
  });
  test('全角英数字は半角にする', () => {
    assert.equal(slugify('Ｖｕｅ３ 入門'), 'vue3');
  });
  test('日本語だけなら空文字', () => {
    assert.equal(slugify('はじめての投稿'), '');
    assert.equal(slugify(null), '');
  });
  test('200 文字まで。切った末尾にハイフンを残さない', () => {
    const s = slugify(`${'a'.repeat(199)} b`);
    assert.equal(s, 'a'.repeat(199));
    assert.ok(isValidSlug(s));
  });
});

describe('isValidSlug（DB の fn_is_valid_slug と同じ規則）', () => {
  test('有効', () => {
    for (const s of ['a', 'hello-world', 'post-2026', '123']) assert.ok(isValidSlug(s), s);
  });
  test('無効', () => {
    for (const s of ['', 'Hello', 'a_b', '-a', 'a-', 'a--b', 'あ', 'a b', 'a'.repeat(201), null]) {
      assert.ok(!isValidSlug(s), String(s));
    }
  });
});

describe('日時', () => {
  test('ISO 8601 をローカル時刻で表示する', () => {
    assert.equal(formatDateTime('2026-12-06T00:30:00Z'), '2026/12/06 09:30');
    assert.equal(formatDate('2026-12-06T15:00:00Z'), '2026/12/07');
    assert.equal(formatDateTime(null), '');
    assert.equal(formatDateTime('invalid'), '');
  });
  test('datetime-local の値との相互変換', () => {
    assert.equal(toLocalInput('2026-12-06T00:30:00.000Z'), '2026-12-06T09:30');
    assert.equal(fromLocalInput('2026-12-06T09:30'), '2026-12-06T00:30:00.000Z');
    assert.equal(fromLocalInput(''), null);
    assert.equal(toLocalInput(null), '');
  });
});

describe('plainExcerpt', () => {
  test('タグを除いて空白をまとめる', () => {
    assert.equal(plainExcerpt('<p>こんにちは</p>\n<p>世界&amp;<b>Vue</b></p>'), 'こんにちは 世界& Vue');
  });
  test('script / style の中身は含めない', () => {
    assert.equal(plainExcerpt('<style>p{}</style><p>本文</p><script>alert(1)</script>'), '本文');
  });
  test('長い本文は切って … を付ける', () => {
    assert.equal(plainExcerpt('あいうえおかきくけこ', 5), 'あいうえお…');
  });
});

describe('ページ', () => {
  test('pageCount は 1 以上', () => {
    assert.equal(pageCount(0, 10), 1);
    assert.equal(pageCount(10, 10), 1);
    assert.equal(pageCount(11, 10), 2);
  });
  test('parsePage は不正な値なら 1', () => {
    assert.equal(parsePage('3'), 3);
    for (const v of [undefined, '', '0', '-1', 'abc']) assert.equal(parsePage(v), 1);
  });
});

describe('safeRedirect（ログイン後の戻り先）', () => {
  test('サイト内のパスはそのまま', () => {
    assert.equal(safeRedirect('/admin/posts?status=draft'), '/admin/posts?status=draft');
  });
  test('外部サイトや不正な値は既定値', () => {
    for (const v of ['//evil.example', '/\\evil.example', 'https://evil.example', 'javascript:alert(1)', undefined, ['x']]) {
      assert.equal(safeRedirect(v), '/admin');
    }
  });
});

describe('api', () => {
  test('buildQuery は空の値を送らない', () => {
    assert.equal(buildQuery({ a: 1, b: '', c: null, d: undefined, e: 'x y' }), '?a=1&e=x+y');
    assert.equal(buildQuery({}), '');
    assert.equal(buildQuery(undefined), '');
  });
  test('errorMessage はサーバーのメッセージを日本語にする', () => {
    assert.equal(
      errorMessage(new ApiError(409, 'conflict', 'slug already exists.')),
      'このスラッグはすでに使われています。',
    );
    assert.match(errorMessage(new ApiError(400, 'bad_request', 'something else.')), /入力内容を確認/);
    assert.equal(errorMessage(new Error('x')), '予期しないエラーが発生しました。');
  });
});
