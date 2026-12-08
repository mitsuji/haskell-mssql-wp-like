// 表示用の変換（DOM を使わない純粋な関数。node:test で単体テストする）

const pad = (n) => String(n).padStart(2, '0');

/** ISO 8601 の日時 → "2026/12/06 09:30"（ブラウザのタイムゾーン） */
export function formatDateTime(iso) {
  if (!iso) return '';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return `${d.getFullYear()}/${pad(d.getMonth() + 1)}/${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** ISO 8601 の日時 → "2026/12/06" */
export function formatDate(iso) {
  return formatDateTime(iso).slice(0, 10);
}

/** ISO 8601 の日時 → <input type="datetime-local"> の値 "2026-12-06T09:30" */
export function toLocalInput(iso) {
  if (!iso) return '';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** <input type="datetime-local"> の値 → ISO 8601 (UTC)。空なら null */
export function fromLocalInput(value) {
  if (!value) return null;
  const d = new Date(value); // タイムゾーンなしの日時はローカル時刻として解釈される
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
}

/**
 * スラッグの候補を作る（英数字以外はハイフン）。DB の規則と同じく
 * [a-z0-9-]、先頭・末尾・連続のハイフンなし、200 文字まで。
 * 日本語だけのタイトルなら '' を返す（自分で入力してもらう）。
 */
export function slugify(text) {
  return (text ?? '')
    .normalize('NFKC')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 200)
    .replace(/-+$/, '');
}

/** DB の fn_is_valid_slug と同じ判定 */
export function isValidSlug(slug) {
  return typeof slug === 'string' && slug.length > 0 && slug.length <= 200 && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(slug);
}

/** HTML から本文のテキストを取り出して、先頭 length 文字にする（抜粋がない記事の一覧用） */
export function plainExcerpt(html, length = 120) {
  const text = (html ?? '')
    .replace(/<(script|style)[\s\S]*?<\/\1>/gi, ' ')
    .replace(/<[^>]*>/g, ' ')
    .replace(/&nbsp;/g, ' ')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&amp;/g, '&')
    .replace(/\s+/g, ' ')
    .trim();
  return text.length > length ? `${text.slice(0, length)}…` : text;
}

export const statusLabels = { draft: '下書き', published: '公開', private: '非公開' };
export const roleLabels = { admin: '管理者', editor: '編集者', author: '投稿者' };

/** ページ数（1 以上） */
export function pageCount(total, perPage) {
  return Math.max(1, Math.ceil(total / perPage));
}

/** ?page= の値 → 1 以上の整数 */
export function parsePage(value) {
  const n = Number.parseInt(value, 10);
  return Number.isFinite(n) && n >= 1 ? n : 1;
}

/** ログイン後の戻り先として安全か（同じサイト内のパスだけ） */
export function safeRedirect(value, fallback = '/admin') {
  return typeof value === 'string' && value.startsWith('/') && !value.startsWith('//') && !value.startsWith('/\\')
    ? value
    : fallback;
}
