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
    throw new ApiError(0, 'network_error', 'Cannot connect to the server.');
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

/** Error message to show in the UI (maps the server's terse English messages to friendlier wording) */
export function errorMessage(err) {
  if (!(err instanceof ApiError)) return 'An unexpected error occurred.';
  const known = {
    'login or password is incorrect.': 'Incorrect username or password.',
    'login required.': 'Please log in.',
    'permission denied.': 'You do not have permission to do that.',
    'current password is incorrect.': 'The current password is incorrect.',
    'slug already exists.': 'This slug is already in use.',
    'slug is invalid.':
      'Slug may contain only lowercase letters, numbers and hyphens (no leading, trailing or consecutive hyphens).',
    'category name already exists.': 'A category with this name already exists.',
    'category slug already exists.': 'This slug is already in use.',
    'title is required.': 'Title is required.',
    'name is required.': 'Name is required.',
    'email is invalid.': 'The email address is not valid.',
    'email already exists.': 'This email address is already in use.',
    'login_name already exists.': 'This username is already in use.',
    'reassign_to_user_id must be a different user.': 'Choose a different user to reassign the posts to.',
    'cannot demote or deactivate the last active admin.': 'The last administrator cannot be demoted or deactivated.',
    'the default category cannot be deleted.': 'The "Uncategorized" category cannot be deleted.',
    'the slug of the default category cannot be changed.': 'The slug of the "Uncategorized" category cannot be changed.',
    'cannot delete the last active admin.': 'The last administrator cannot be deleted.',
    'user has posts. specify reassign_to_user_id.': 'This user has posts. Choose a user to reassign them to.',
  };
  if (known[err.message]) return known[err.message];
  switch (err.code) {
    case 'network_error':
      return err.message;
    case 'not_found':
      return 'Not found.';
    case 'conflict':
      return `Conflict (${err.message})`;
    case 'bad_request':
      return `Please check your input (${err.message})`;
    case 'forbidden':
      return 'You do not have permission to do that.';
    case 'unauthorized':
      return 'Please log in.';
    default:
      return `An error occurred (${err.message})`;
  }
}
