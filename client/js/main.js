// Entry point: routing and app startup
//
// Each component's template lives in a <template id="tpl-..."> in index.html and is
// referenced with template: '#tpl-...' (no build step; uses Vue's runtime compiler).
import { createApp } from 'vue';
import { createRouter, createWebHistory } from 'vue-router';
import { onApiError } from './api.js';
import { forgetUser, loadUser } from './auth.js';
import { AppPager, StatusBadge } from './components.js';
import { safeRedirect } from './format.js';
import { dismiss, notifications, notify } from './notify.js';
import { AdminCategoriesPage } from './pages/admin-categories.js';
import { AdminLayout } from './pages/admin-layout.js';
import { AdminPostEditPage, AdminPostsPage } from './pages/admin-posts.js';
import { AdminUserEditPage, AdminUsersPage, ProfilePage } from './pages/admin-users.js';
import { LoginPage } from './pages/login.js';
import { HomePage, NotFoundPage, PostPage, PublicLayout } from './pages/public.js';

const routes = [
  {
    path: '/',
    component: PublicLayout,
    children: [
      { path: '', name: 'home', component: HomePage },
      { path: 'category/:slug', name: 'category', component: HomePage, props: true },
      { path: 'posts/:slug', name: 'post', component: PostPage, props: true },
    ],
  },
  { path: '/login', name: 'login', component: LoginPage, meta: { title: 'Log in' } },
  {
    path: '/admin',
    component: AdminLayout,
    meta: { requiresAuth: true },
    children: [
      { path: '', redirect: { name: 'admin-posts' } },
      { path: 'posts', name: 'admin-posts', component: AdminPostsPage, meta: { title: 'Posts' } },
      { path: 'posts/new', name: 'admin-post-new', component: AdminPostEditPage },
      { path: 'posts/:id(\\d+)', name: 'admin-post-edit', component: AdminPostEditPage, props: true },
      { path: 'categories', name: 'admin-categories', component: AdminCategoriesPage, meta: { title: 'Categories' } },
      { path: 'users', name: 'admin-users', component: AdminUsersPage, meta: { title: 'Users', roles: ['admin'] } },
      { path: 'users/new', name: 'admin-user-new', component: AdminUserEditPage, meta: { roles: ['admin'] } },
      {
        path: 'users/:id(\\d+)',
        name: 'admin-user-edit',
        component: AdminUserEditPage,
        props: true,
        meta: { roles: ['admin'] },
      },
      { path: 'profile', name: 'profile', component: ProfilePage, meta: { title: 'Profile' } },
    ],
  },
  {
    path: '/:pathMatch(.*)*',
    component: PublicLayout,
    children: [{ path: '', name: 'not-found', component: NotFoundPage, meta: { title: 'Page not found' } }],
  },
];

const router = createRouter({
  history: createWebHistory(),
  routes,
  scrollBehavior: (to, from, saved) => saved ?? { top: 0 },
});

router.beforeEach(async (to) => {
  const needsAuth = to.matched.some((r) => r.meta.requiresAuth);
  if (!needsAuth && to.name !== 'login') return true;

  const user = await loadUser().catch(() => null);
  if (to.name === 'login') {
    return user ? safeRedirect(to.query.redirect) : true;
  }
  if (!user) {
    return { name: 'login', query: { redirect: to.fullPath } };
  }
  const roles = to.matched.flatMap((r) => r.meta.roles ?? []);
  if (roles.length > 0 && !roles.includes(user.role)) {
    notify('You do not have permission to open this screen.', 'error');
    return { name: 'admin-posts' };
  }
  return true;
});

router.afterEach((to) => {
  if (to.meta.title) document.title = `${to.meta.title} | wp-like`;
});

// When the session expires on an admin screen (401), return to the login screen
onApiError((err) => {
  const current = router.currentRoute.value;
  if (err.status === 401 && current.matched.some((r) => r.meta.requiresAuth)) {
    forgetUser();
    notify('Your session has expired. Please log in again.', 'error');
    router.push({ name: 'login', query: { redirect: current.fullPath } });
  }
});

const App = {
  name: 'App',
  template: '#tpl-app',
  setup() {
    loadUser().catch(() => {});
    return { notifications, dismiss };
  },
};

createApp(App)
  .component('app-pager', AppPager)
  .component('status-badge', StatusBadge)
  .use(router)
  .mount('#app');
