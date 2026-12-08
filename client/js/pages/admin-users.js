// Admin: users (admin only) and profile (everyone)
import { computed, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, errorMessage } from '../api.js';
import { authState, setUser } from '../auth.js';
import { formatDateTime, parsePage, roleLabels } from '../format.js';
import { notify } from '../notify.js';

const MIN_PASSWORD = 8;

export const AdminUsersPage = {
  name: 'AdminUsersPage',
  template: '#tpl-admin-users',
  setup() {
    const route = useRoute();
    const state = reactive({ loading: true, error: '', items: [], total: 0, page: 1, perPage: 20 });

    async function load() {
      state.loading = true;
      state.error = '';
      try {
        const res = await api.get('/api/admin/users', { page: parsePage(route.query.page) });
        Object.assign(state, { items: res.items, total: res.total, page: res.page, perPage: res.per_page });
      } catch (err) {
        state.error = errorMessage(err);
      } finally {
        state.loading = false;
      }
    }

    watch(() => route.query.page, load, { immediate: true });
    return { state, roleLabels, formatDateTime, auth: authState };
  },
};

function emptyForm() {
  return { login_name: '', email: '', display_name: '', password: '', role: 'author', is_active: true };
}

export const AdminUserEditPage = {
  name: 'AdminUserEditPage',
  template: '#tpl-admin-user-edit',
  props: { id: { type: String, default: null } },
  setup(props) {
    const router = useRouter();
    const form = reactive(emptyForm());
    const errors = reactive({ login_name: '', email: '', display_name: '', password: '' });
    const state = reactive({ loading: true, saving: false, loadError: '', error: '' });
    const user = ref(null);
    const others = ref([]); // candidates to reassign posts to
    const reset = reactive({ password: '', error: '', saving: false });
    const removal = reactive({ reassignTo: '', error: '' });

    const isNew = computed(() => !props.id);
    const isSelf = computed(() => user.value !== null && user.value.user_id === authState.user?.user_id);

    async function load() {
      Object.assign(state, { loading: true, loadError: '', error: '' });
      Object.assign(errors, { login_name: '', email: '', display_name: '', password: '' });
      try {
        if (props.id) {
          const [u, all] = await Promise.all([
            api.get(`/api/admin/users/${props.id}`),
            api.get('/api/admin/users', { per_page: 100 }),
          ]);
          user.value = u;
          others.value = all.items.filter((x) => x.user_id !== u.user_id && x.is_active);
          Object.assign(form, { ...emptyForm(), ...u, password: '' });
          document.title = `${u.display_name} の編集 | wp-like`;
        } else {
          user.value = null;
          Object.assign(form, emptyForm());
          document.title = '新しいユーザー | wp-like';
        }
      } catch (err) {
        state.loadError = err.status === 404 ? 'ユーザーが見つかりません。' : errorMessage(err);
      } finally {
        state.loading = false;
      }
    }

    watch(() => props.id, load, { immediate: true });

    function validate() {
      errors.login_name = !isNew.value || form.login_name.trim() ? '' : 'ログイン名を入力してください。';
      errors.email = /^[^\s@]+@[^\s@]+$/.test(form.email.trim()) ? '' : 'メールアドレスを入力してください。';
      errors.display_name = form.display_name.trim() ? '' : '表示名を入力してください。';
      errors.password =
        !isNew.value || form.password.length >= MIN_PASSWORD ? '' : `パスワードは ${MIN_PASSWORD} 文字以上にしてください。`;
      return !errors.login_name && !errors.email && !errors.display_name && !errors.password;
    }

    async function save() {
      if (!validate()) return;
      state.saving = true;
      state.error = '';
      try {
        if (isNew.value) {
          const created = await api.post('/api/admin/users', {
            login_name: form.login_name.trim(),
            email: form.email.trim(),
            display_name: form.display_name.trim(),
            password: form.password,
            role: form.role,
          });
          notify(`ユーザー「${created.display_name}」を作成しました。`);
          await router.replace({ name: 'admin-user-edit', params: { id: String(created.user_id) } });
        } else {
          const saved = await api.put(`/api/admin/users/${props.id}`, {
            email: form.email.trim(),
            display_name: form.display_name.trim(),
            role: form.role,
            is_active: form.is_active,
          });
          user.value = saved;
          Object.assign(form, { ...saved, password: '' });
          if (isSelf.value) setUser(saved);
          notify('ユーザーを保存しました。');
        }
      } catch (err) {
        state.error = errorMessage(err);
      } finally {
        state.saving = false;
      }
    }

    async function resetPassword() {
      if (reset.password.length < MIN_PASSWORD) {
        reset.error = `パスワードは ${MIN_PASSWORD} 文字以上にしてください。`;
        return;
      }
      reset.saving = true;
      reset.error = '';
      try {
        await api.put(`/api/admin/users/${props.id}/password`, { password: reset.password });
        reset.password = '';
        notify('パスワードを再設定しました。このユーザーのログイン中のセッションは無効になりました。');
      } catch (err) {
        reset.error = errorMessage(err);
      } finally {
        reset.saving = false;
      }
    }

    async function remove() {
      if (!window.confirm(`ユーザー「${user.value.display_name}」を削除しますか？ この操作は元に戻せません。`)) return;
      removal.error = '';
      try {
        await api.del(`/api/admin/users/${props.id}`, { reassign_to: removal.reassignTo });
        notify(`ユーザー「${user.value.display_name}」を削除しました。`);
        await router.push({ name: 'admin-users' });
      } catch (err) {
        removal.error = errorMessage(err);
      }
    }

    return { form, errors, state, user, others, reset, removal, isNew, isSelf, roleLabels, save, resetPassword, remove, formatDateTime };
  },
};

export const ProfilePage = {
  name: 'ProfilePage',
  template: '#tpl-profile',
  setup() {
    const form = reactive({ current: '', next: '', confirm: '' });
    const state = reactive({ saving: false, error: '' });

    async function changePassword() {
      if (!form.current) {
        state.error = '現在のパスワードを入力してください。';
        return;
      }
      if (form.next.length < MIN_PASSWORD) {
        state.error = `新しいパスワードは ${MIN_PASSWORD} 文字以上にしてください。`;
        return;
      }
      if (form.next !== form.confirm) {
        state.error = '新しいパスワード（確認）が一致しません。';
        return;
      }
      state.saving = true;
      state.error = '';
      try {
        await api.put('/api/auth/password', { current_password: form.current, new_password: form.next });
        Object.assign(form, { current: '', next: '', confirm: '' });
        notify('パスワードを変更しました。ほかの端末ではログアウトされました。');
      } catch (err) {
        state.error = errorMessage(err);
      } finally {
        state.saving = false;
      }
    }

    return { auth: authState, form, state, roleLabels, changePassword, formatDateTime };
  },
};
