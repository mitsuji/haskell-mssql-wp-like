// Small components shared by several screens
import { computed } from 'vue';
import { useRoute } from 'vue-router';
import { pageCount, statusLabels } from './format.js';

/** Pagination. Renders links with ?page= rewritten */
export const AppPager = {
  name: 'AppPager',
  template: '#tpl-pager',
  props: {
    page: { type: Number, required: true },
    perPage: { type: Number, required: true },
    total: { type: Number, required: true },
  },
  setup(props) {
    const route = useRoute();
    const pages = computed(() => pageCount(props.total, props.perPage));
    const to = (page) => ({ query: { ...route.query, page: page === 1 ? undefined : page } });
    return { pages, to };
  },
};

/** Post status badge */
export const StatusBadge = {
  name: 'StatusBadge',
  template: '#tpl-status-badge',
  props: { status: { type: String, required: true } },
  setup(props) {
    const label = computed(() => statusLabels[props.status] ?? props.status);
    return { label };
  },
};
