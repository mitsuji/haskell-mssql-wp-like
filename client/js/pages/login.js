// Login screen
import { reactive } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { errorMessage } from '../api.js';
import { login } from '../auth.js';
import { safeRedirect } from '../format.js';

export const LoginPage = {
  name: 'LoginPage',
  template: '#tpl-login',
  setup() {
    const route = useRoute();
    const router = useRouter();
    const form = reactive({ login: '', password: '' });
    const state = reactive({ submitting: false, error: '' });

    async function submit() {
      if (!form.login.trim() || !form.password) {
        state.error = 'Enter your username and password.';
        return;
      }
      state.submitting = true;
      state.error = '';
      try {
        await login(form.login.trim(), form.password);
        await router.replace(safeRedirect(route.query.redirect));
      } catch (err) {
        state.error = errorMessage(err);
        form.password = '';
      } finally {
        state.submitting = false;
      }
    }

    return { form, state, submit };
  },
};
