// Admin: post list and editor
import { computed, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, errorMessage } from '../api.js';
import { authState, canEditPost } from '../auth.js';
import { formatDateTime, fromLocalInput, isValidSlug, parsePage, slugify, toLocalInput } from '../format.js';
import { notify } from '../notify.js';

export const AdminPostsPage = {
  name: 'AdminPostsPage',
  template: '#tpl-admin-posts',
  setup() {
    const route = useRoute();
    const router = useRouter();
    const filters = reactive({ status: '', search: '', category_id: '', mine: false });
    const state = reactive({ loading: true, error: '', items: [], total: 0, page: 1, perPage: 20 });
    const categories = ref([]);

    api
      .get('/api/admin/categories')
      .then((list) => {
        categories.value = list;
      })
      .catch(() => {}); // only the filter options are missing (401 goes to the login screen via the shared handler)

    async function load() {
      const q = route.query;
      Object.assign(filters, {
        status: q.status ?? '',
        search: q.search ?? '',
        category_id: q.category_id ?? '',
        mine: q.mine === '1',
      });
      state.loading = true;
      state.error = '';
      try {
        const res = await api.get('/api/admin/posts', {
          status: filters.status,
          search: filters.search,
          category_id: filters.category_id,
          author_id: filters.mine ? authState.user?.user_id : undefined,
          page: parsePage(q.page),
        });
        Object.assign(state, { items: res.items, total: res.total, page: res.page, perPage: res.per_page });
      } catch (err) {
        state.items = [];
        state.error = errorMessage(err);
      } finally {
        state.loading = false;
      }
    }

    function applyFilters() {
      const query = {};
      if (filters.status) query.status = filters.status;
      if (filters.search.trim()) query.search = filters.search.trim();
      if (filters.category_id) query.category_id = filters.category_id;
      if (filters.mine) query.mine = '1';
      router.push({ query });
    }

    function resetFilters() {
      router.push({ query: {} });
    }

    watch(() => route.query, load, { immediate: true });

    const hasFilters = computed(() => Object.keys(route.query).some((k) => k !== 'page'));
    return { filters, state, categories, applyFilters, resetFilters, hasFilters, canEditPost, formatDateTime };
  },
};

function emptyForm() {
  return { title: '', slug: '', excerpt: '', content: '', status: 'draft', published_at: '', category_ids: [] };
}

export const AdminPostEditPage = {
  name: 'AdminPostEditPage',
  template: '#tpl-admin-post-edit',
  props: { id: { type: String, default: null } },
  setup(props) {
    const router = useRouter();
    const form = reactive(emptyForm());
    const errors = reactive({ title: '', slug: '' });
    const state = reactive({ loading: true, saving: false, loadError: '', error: '' });
    const post = ref(null);
    const categories = ref([]);
    const slugTouched = ref(false);

    const isNew = computed(() => !props.id);
    const readOnly = computed(() => post.value !== null && !canEditPost(post.value));

    function fill(p) {
      post.value = p;
      Object.assign(form, {
        title: p.title,
        slug: p.slug,
        excerpt: p.excerpt ?? '',
        content: p.content,
        status: p.status,
        published_at: toLocalInput(p.published_at),
        category_ids: p.categories.map((c) => c.category_id),
      });
      slugTouched.value = true;
    }

    async function load() {
      Object.assign(state, { loading: true, loadError: '', error: '' });
      Object.assign(errors, { title: '', slug: '' });
      try {
        const [cats, p] = await Promise.all([
          api.get('/api/admin/categories'),
          props.id ? api.get(`/api/admin/posts/${props.id}`) : Promise.resolve(null),
        ]);
        categories.value = cats;
        if (p) {
          fill(p);
          document.title = `Edit "${p.title}" | wp-like`;
        } else {
          post.value = null;
          Object.assign(form, emptyForm());
          slugTouched.value = false;
          document.title = 'Add New Post | wp-like';
        }
      } catch (err) {
        state.loadError = err.status === 404 ? 'Post not found.' : errorMessage(err);
      } finally {
        state.loading = false;
      }
    }

    watch(() => props.id, load, { immediate: true });

    // For a new post, generate the slug from the title until it is edited manually
    watch(
      () => form.title,
      (title) => {
        if (!slugTouched.value) form.slug = slugify(title);
      },
    );

    function validate() {
      errors.title = form.title.trim() ? '' : 'Title is required.';
      errors.slug = isValidSlug(form.slug.trim())
        ? ''
        : 'Slug may contain only lowercase letters, numbers and hyphens (e.g. my-first-post).';
      return !errors.title && !errors.slug;
    }

    async function save() {
      if (!validate()) return;
      state.saving = true;
      state.error = '';
      const body = {
        title: form.title.trim(),
        slug: form.slug.trim(),
        excerpt: form.excerpt.trim() || null,
        content: form.content,
        status: form.status,
        published_at: fromLocalInput(form.published_at),
        category_ids: form.category_ids,
      };
      try {
        if (isNew.value) {
          const created = await api.post('/api/admin/posts', body);
          notify('Post created.');
          await router.replace({ name: 'admin-post-edit', params: { id: String(created.post_id) } });
        } else {
          fill(await api.put(`/api/admin/posts/${props.id}`, body));
          notify('Post saved.');
        }
      } catch (err) {
        state.error = errorMessage(err);
      } finally {
        state.saving = false;
      }
    }

    async function remove() {
      if (!window.confirm(`Delete the post "${post.value.title}"? This cannot be undone.`)) return;
      try {
        await api.del(`/api/admin/posts/${props.id}`);
        notify('Post deleted.');
        await router.push({ name: 'admin-posts' });
      } catch (err) {
        state.error = errorMessage(err);
      }
    }

    return { form, errors, state, post, categories, isNew, readOnly, slugTouched, save, remove, formatDateTime };
  },
};
