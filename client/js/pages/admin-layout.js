// Admin frame (header and side menu)
import { ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { authState, hasRole, logout } from '../auth.js';
import { roleLabels } from '../format.js';
import { notify } from '../notify.js';

export const AdminLayout = {
  name: 'AdminLayout',
  template: '#tpl-admin-layout',
  setup() {
    const router = useRouter();
    const route = useRoute();
    const menuOpen = ref(false); // menu on narrow screens

    watch(() => route.fullPath, () => {
      menuOpen.value = false;
    });

    async function doLogout() {
      await logout().catch(() => {});
      notify('You have been logged out.', 'info');
      await router.push({ name: 'login' });
    }

    return { auth: authState, hasRole, roleLabels, menuOpen, doLogout };
  },
};
