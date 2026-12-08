// Public screens: layout, post list, post, 404
import { computed, reactive, ref, watch } from 'vue';
import { useRoute } from 'vue-router';
import { api, errorMessage } from '../api.js';
import { authState } from '../auth.js';
import { formatDate, parsePage, plainExcerpt } from '../format.js';
import { sanitizeHtml } from '../sanitize.js';

// Public category list (shared by the sidebar and the post list heading)
const publicCategories = ref([]);
let categoriesLoaded = null;

function loadPublicCategories() {
  categoriesLoaded ??= api
    .get('/api/categories')
    .then((list) => {
      publicCategories.value = list;
    })
    .catch(() => {
      categoriesLoaded = null;
    });
  return categoriesLoaded;
}

export const PublicLayout = {
  name: 'PublicLayout',
  template: '#tpl-public-layout',
  setup() {
    loadPublicCategories();
    const categories = computed(() => publicCategories.value.filter((c) => c.published_post_count > 0));
    const year = new Date().getFullYear();
    return { auth: authState, categories, year };
  },
};

export const HomePage = {
  name: 'HomePage',
  template: '#tpl-home',
  props: { slug: { type: String, default: null } }, // category slug
  setup(props) {
    const route = useRoute();
    const state = reactive({ loading: true, error: '', items: [], total: 0, page: 1, perPage: 10 });

    const category = computed(() => publicCategories.value.find((c) => c.slug === props.slug) ?? null);

    async function load() {
      state.loading = true;
      state.error = '';
      try {
        const res = await api.get('/api/posts', { category: props.slug, page: parsePage(route.query.page) });
        Object.assign(state, { items: res.items, total: res.total, page: res.page, perPage: res.per_page });
      } catch (err) {
        state.items = [];
        state.error = errorMessage(err);
      } finally {
        state.loading = false;
      }
    }

    watch(() => [props.slug, route.query.page], load, { immediate: true });
    watch(
      () => (props.slug ? category.value?.name ?? props.slug : null),
      (name) => {
        document.title = name ? `${name} | wp-like` : 'wp-like';
      },
      { immediate: true },
    );

    const summary = (post) => post.excerpt || plainExcerpt(post.content);
    return { state, category, formatDate, summary };
  },
};

export const PostPage = {
  name: 'PostPage',
  template: '#tpl-post',
  props: { slug: { type: String, required: true } },
  setup(props) {
    const state = reactive({ loading: true, error: '', notFound: false, post: null });
    const safeContent = computed(() => (state.post ? sanitizeHtml(state.post.content) : ''));

    async function load() {
      Object.assign(state, { loading: true, error: '', notFound: false, post: null });
      try {
        state.post = await api.get(`/api/posts/${encodeURIComponent(props.slug)}`);
        document.title = `${state.post.title} | wp-like`;
      } catch (err) {
        if (err.status === 404) {
          state.notFound = true;
          document.title = 'Post not found | wp-like';
        } else {
          state.error = errorMessage(err);
        }
      } finally {
        state.loading = false;
      }
    }

    watch(() => props.slug, load, { immediate: true });
    return { state, safeContent, formatDate };
  },
};

export const NotFoundPage = {
  name: 'NotFoundPage',
  template: '#tpl-not-found',
};
