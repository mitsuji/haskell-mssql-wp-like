// Unit tests (functions that do not use the DOM): node --test tests/unit.test.mjs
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

// Datetime display depends on the browser's (here node's) time zone, so the tests run with TZ=Asia/Tokyo
process.env.TZ = 'Asia/Tokyo';

describe('slugify', () => {
  test('builds a slug from an alphanumeric title', () => {
    assert.equal(slugify('Hello World!'), 'hello-world');
    assert.equal(slugify('  Getting Started with wp-like  '), 'getting-started-with-wp-like');
  });
  test('collapses consecutive separators into one hyphen and strips leading/trailing ones', () => {
    assert.equal(slugify('--a  &  b--'), 'a-b');
  });
  test('converts full-width alphanumerics to half-width', () => {
    assert.equal(slugify('Ｖｕｅ３ 入門'), 'vue3');
  });
  test('returns an empty string for a Japanese-only title', () => {
    assert.equal(slugify('はじめての投稿'), '');
    assert.equal(slugify(null), '');
  });
  test('truncates to 200 characters without a trailing hyphen', () => {
    const s = slugify(`${'a'.repeat(199)} b`);
    assert.equal(s, 'a'.repeat(199));
    assert.ok(isValidSlug(s));
  });
});

describe('isValidSlug (same rule as the DB fn_is_valid_slug)', () => {
  test('valid', () => {
    for (const s of ['a', 'hello-world', 'post-2026', '123']) assert.ok(isValidSlug(s), s);
  });
  test('invalid', () => {
    for (const s of ['', 'Hello', 'a_b', '-a', 'a-', 'a--b', 'あ', 'a b', 'a'.repeat(201), null]) {
      assert.ok(!isValidSlug(s), String(s));
    }
  });
});

describe('datetime', () => {
  test('formats ISO 8601 in local time', () => {
    assert.equal(formatDateTime('2026-12-06T00:30:00Z'), '2026/12/06 09:30');
    assert.equal(formatDate('2026-12-06T15:00:00Z'), '2026/12/07');
    assert.equal(formatDateTime(null), '');
    assert.equal(formatDateTime('invalid'), '');
  });
  test('round-trips datetime-local values', () => {
    assert.equal(toLocalInput('2026-12-06T00:30:00.000Z'), '2026-12-06T09:30');
    assert.equal(fromLocalInput('2026-12-06T09:30'), '2026-12-06T00:30:00.000Z');
    assert.equal(fromLocalInput(''), null);
    assert.equal(toLocalInput(null), '');
  });
});

describe('plainExcerpt', () => {
  test('strips tags and collapses whitespace', () => {
    assert.equal(plainExcerpt('<p>こんにちは</p>\n<p>世界&amp;<b>Vue</b></p>'), 'こんにちは 世界& Vue');
  });
  test('excludes script / style contents', () => {
    assert.equal(plainExcerpt('<style>p{}</style><p>本文</p><script>alert(1)</script>'), '本文');
  });
  test('truncates long text and appends …', () => {
    assert.equal(plainExcerpt('あいうえおかきくけこ', 5), 'あいうえお…');
  });
});

describe('pagination', () => {
  test('pageCount is at least 1', () => {
    assert.equal(pageCount(0, 10), 1);
    assert.equal(pageCount(10, 10), 1);
    assert.equal(pageCount(11, 10), 2);
  });
  test('parsePage returns 1 for invalid values', () => {
    assert.equal(parsePage('3'), 3);
    for (const v of [undefined, '', '0', '-1', 'abc']) assert.equal(parsePage(v), 1);
  });
});

describe('safeRedirect (post-login redirect target)', () => {
  test('keeps same-site paths', () => {
    assert.equal(safeRedirect('/admin/posts?status=draft'), '/admin/posts?status=draft');
  });
  test('falls back to the default for external sites and invalid values', () => {
    for (const v of ['//evil.example', '/\\evil.example', 'https://evil.example', 'javascript:alert(1)', undefined, ['x']]) {
      assert.equal(safeRedirect(v), '/admin');
    }
  });
});

describe('api', () => {
  test('buildQuery omits empty values', () => {
    assert.equal(buildQuery({ a: 1, b: '', c: null, d: undefined, e: 'x y' }), '?a=1&e=x+y');
    assert.equal(buildQuery({}), '');
    assert.equal(buildQuery(undefined), '');
  });
  test('errorMessage translates server messages into Japanese', () => {
    assert.equal(
      errorMessage(new ApiError(409, 'conflict', 'slug already exists.')),
      'このスラッグはすでに使われています。',
    );
    assert.match(errorMessage(new ApiError(400, 'bad_request', 'something else.')), /入力内容を確認/);
    assert.equal(errorMessage(new Error('x')), '予期しないエラーが発生しました。');
  });
});
