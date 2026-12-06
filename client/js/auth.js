// ログイン中のユーザー（アプリ全体で共有する状態）
import { reactive, readonly } from 'vue';
import { api } from './api.js';

const state = reactive({
  user: null, // GET /api/auth/me の結果。未ログインなら null
  loaded: false, // 一度でも確認したか
});

let pending = null;

/** ログイン中のユーザーを確認する（確認済みなら問い合わせない） */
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

/** セッション切れ（401）のとき */
export function forgetUser() {
  state.user = null;
  state.loaded = true;
}

/** プロフィールの変更などで、表示中のユーザー情報を差し替える */
export function setUser(user) {
  state.user = user;
}

export function hasRole(...roles) {
  return state.user !== null && roles.includes(state.user.role);
}

/** 記事を編集できるか（サーバーのストアドと同じ規則: 著者本人、editor、admin） */
export function canEditPost(post) {
  if (!state.user || !post) return false;
  return post.author_id === state.user.user_id || hasRole('admin', 'editor');
}

export const authState = readonly(state);

export function useAuth() {
  return { auth: authState, hasRole, canEditPost };
}
