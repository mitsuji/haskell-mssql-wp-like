// Display formatting (pure functions without the DOM; unit-tested with node:test)

const pad = (n) => String(n).padStart(2, '0');

/** ISO 8601 datetime -> "2026/12/06 09:30" (browser time zone) */
export function formatDateTime(iso) {
  if (!iso) return '';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return `${d.getFullYear()}/${pad(d.getMonth() + 1)}/${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** ISO 8601 datetime -> "2026/12/06" */
export function formatDate(iso) {
  return formatDateTime(iso).slice(0, 10);
}

/** ISO 8601 datetime -> <input type="datetime-local"> value "2026-12-06T09:30" */
export function toLocalInput(iso) {
  if (!iso) return '';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** <input type="datetime-local"> value -> ISO 8601 (UTC); null if empty */
export function fromLocalInput(value) {
  if (!value) return null;
  const d = new Date(value); // A datetime without a time zone is parsed as local time
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
}

/**
 * Suggest a slug (non-alphanumerics become hyphens). Same rule as the DB:
 * [a-z0-9-], no leading, trailing or consecutive hyphens, at most 200 characters.
 * Returns '' for a Japanese-only title (the user enters one manually).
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

/** Same check as the DB's fn_is_valid_slug */
export function isValidSlug(slug) {
  return typeof slug === 'string' && slug.length > 0 && slug.length <= 200 && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(slug);
}

/** Extract the text from HTML and truncate it to length characters (for listing posts without an excerpt) */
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

/** Number of pages (at least 1) */
export function pageCount(total, perPage) {
  return Math.max(1, Math.ceil(total / perPage));
}

/** ?page= value -> integer >= 1 */
export function parsePage(value) {
  const n = Number.parseInt(value, 10);
  return Number.isFinite(n) && n >= 1 ? n : 1;
}

/** Whether it is safe as the post-login redirect target (same-site paths only) */
export function safeRedirect(value, fallback = '/admin') {
  return typeof value === 'string' && value.startsWith('/') && !value.startsWith('//') && !value.startsWith('/\\')
    ? value
    : fallback;
}
