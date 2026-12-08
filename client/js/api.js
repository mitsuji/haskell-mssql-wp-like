// Server API calls (a thin wrapper around fetch)
//
// Failed responses are thrown as ApiError. The server's error body has the form
// { "error": "not_found", "message": "post not found." }.

export class ApiError extends Error {
  constructor(status, code, message) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.code = code;
  }
}

const errorListeners = [];

/** Intercept API errors (e.g. return to the login screen on 401) */
export function onApiError(listener) {
  errorListeners.push(listener);
}

/** Build a query string. undefined / null / '' values are omitted */
export function buildQuery(query) {
  const params = new URLSearchParams();
  for (const [key, value] of Object.entries(query ?? {})) {
    if (value !== undefined && value !== null && value !== '') params.set(key, String(value));
  }
  const s = params.toString();
  return s ? `?${s}` : '';
}

async function request(method, path, { query, body } = {}) {
  const init = { method, credentials: 'same-origin', headers: { Accept: 'application/json' } };
  if (body !== undefined) {
    init.headers['Content-Type'] = 'application/json';
    init.body = JSON.stringify(body);
  }

  let res;
  try {
    res = await fetch(path + buildQuery(query), init);
  } catch {
    throw new ApiError(0, 'network_error', 'サーバーに接続できません。');
  }
  if (res.status === 204) return null;

  const text = await res.text();
  let data = null;
  if (text) {
    try {
      data = JSON.parse(text);
    } catch {
      data = null;
    }
  }
  if (!res.ok) {
    const err = new ApiError(res.status, data?.error ?? 'error', data?.message ?? res.statusText);
    for (const listener of errorListeners) listener(err);
    throw err;
  }
  return data;
}

export const api = {
  get: (path, query) => request('GET', path, { query }),
  post: (path, body) => request('POST', path, { body }),
  put: (path, body) => request('PUT', path, { body }),
  del: (path, query) => request('DELETE', path, { query }),
};

/** Error message to show in the UI (translates the server's English messages into Japanese) */
export function errorMessage(err) {
  if (!(err instanceof ApiError)) return '予期しないエラーが発生しました。';
  const known = {
    'login or password is incorrect.': 'ログイン名またはパスワードが違います。',
    'login required.': 'ログインしてください。',
    'permission denied.': 'この操作の権限がありません。',
    'current password is incorrect.': '現在のパスワードが違います。',
    'slug already exists.': 'このスラッグはすでに使われています。',
    'slug is invalid.': 'スラッグは英小文字・数字・ハイフンで入力してください（先頭・末尾・連続のハイフンは不可）。',
    'category name already exists.': 'このカテゴリ名はすでに使われています。',
    'category slug already exists.': 'このスラッグはすでに使われています。',
    'title is required.': 'タイトルを入力してください。',
    'name is required.': '名前を入力してください。',
    'email is invalid.': 'メールアドレスの形式が正しくありません。',
    'email already exists.': 'このメールアドレスはすでに使われています。',
    'login_name already exists.': 'このログイン名はすでに使われています。',
    'reassign_to_user_id must be a different user.': '記事の引き継ぎ先には別のユーザーを選んでください。',
    'cannot demote or deactivate the last active admin.': '最後の管理者は降格・無効化できません。',
    'the default category cannot be deleted.': '「未分類」カテゴリは削除できません。',
    'the slug of the default category cannot be changed.': '「未分類」カテゴリのスラッグは変更できません。',
    'cannot delete the last active admin.': '最後の管理者は削除できません。',
    'user has posts. specify reassign_to_user_id.': 'このユーザーには記事があります。記事の引き継ぎ先を選んでください。',
  };
  if (known[err.message]) return known[err.message];
  switch (err.code) {
    case 'network_error':
      return err.message;
    case 'not_found':
      return '見つかりません。';
    case 'conflict':
      return `競合しています（${err.message}）`;
    case 'bad_request':
      return `入力内容を確認してください（${err.message}）`;
    case 'forbidden':
      return 'この操作の権限がありません。';
    case 'unauthorized':
      return 'ログインしてください。';
    default:
      return `エラーが発生しました（${err.message}）`;
  }
}
