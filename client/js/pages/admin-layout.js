// 管理画面の枠（ヘッダーとサイドメニュー）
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
    const menuOpen = ref(false); // 狭い画面でのメニュー

    watch(() => route.fullPath, () => {
      menuOpen.value = false;
    });

    async function doLogout() {
      await logout().catch(() => {});
      notify('ログアウトしました。', 'info');
      await router.push({ name: 'login' });
    }

    return { auth: authState, hasRole, roleLabels, menuOpen, doLogout };
  },
};
