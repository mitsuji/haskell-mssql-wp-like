// The logged-in user (state shared across the app)
import { reactive, readonly } from 'vue';
import { api } from './api.js';

const state = reactive({
  user: null, // Result of GET /api/auth/me; null when not logged in
  loaded: false, // Whether it has been checked at least once
});

let pending = null;

/** Check the logged-in user (no request if already checked) */
export async function loadUser({ force = false } = {}) {
  if (state.loaded && !force) return state.user;
  pending ??= api
    .get('/api/auth/me')
    .then((user) => {
      state.user = user;
    })
    .catch((err) => {
      if (err.status === 401) state.user = null;
      else throw err;
    })
    .finally(() => {
      state.loaded = true;
      pending = null;
    });
  await pending;
  return state.user;
}

export async function login(loginName, password) {
  state.user = await api.post('/api/auth/login', { login: loginName, password });
  state.loaded = true;
  return state.user;
}

export async function logout() {
  try {
    await api.post('/api/auth/logout');
  } finally {
    state.user = null;
  }
}

/** Called when the session has expired (401) */
export function forgetUser() {
  state.user = null;
  state.loaded = true;
}

/** Replace the displayed user info (e.g. after a profile change) */
export function setUser(user) {
  state.user = user;
}

export function hasRole(...roles) {
  return state.user !== null && roles.includes(state.user.role);
}

/** Whether the user can edit the post (same rule as the server's stored procedures: the author, editor, admin) */
export function canEditPost(post) {
  if (!state.user || !post) return false;
  return post.author_id === state.user.user_id || hasRole('admin', 'editor');
}

export const authState = readonly(state);

export function useAuth() {
  return { auth: authState, hasRole, canEditPost };
}
