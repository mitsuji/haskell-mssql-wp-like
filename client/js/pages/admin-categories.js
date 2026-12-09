// Admin: categories (created and edited on the same screen as the list)
import { computed, reactive, ref, watch } from 'vue';
import { api, errorMessage } from '../api.js';
import { hasRole } from '../auth.js';
import { isValidSlug, slugify } from '../format.js';
import { notify } from '../notify.js';

function emptyForm() {
  return { id: null, name: '', slug: '', description: '' };
}

export const AdminCategoriesPage = {
  name: 'AdminCategoriesPage',
  template: '#tpl-admin-categories',
  setup() {
    const list = ref([]);
    const state = reactive({ loading: true, saving: false, loadError: '', error: '' });
    const form = reactive(emptyForm());
    const errors = reactive({ name: '', slug: '' });
    const slugTouched = ref(false);
    const canManage = computed(() => hasRole('admin', 'editor'));
    // The "uncategorized" category is the default for posts. Its slug cannot be changed (the DB forbids it too)
    const isDefault = computed(() => form.id !== null && list.value.some((c) => c.category_id === form.id && c.slug === 'uncategorized'));

    async function load() {
      state.loading = true;
      state.loadError = '';
      try {
        list.value = await api.get('/api/admin/categories');
      } catch (err) {
        state.loadError = errorMessage(err);
      } finally {
        state.loading = false;
      }
    }
    load();

    watch(
      () => form.name,
      (name) => {
        if (!slugTouched.value) form.slug = slugify(name);
      },
    );

    function edit(c) {
      Object.assign(form, { id: c.category_id, name: c.name, slug: c.slug, description: c.description ?? '' });
      Object.assign(errors, { name: '', slug: '' });
      slugTouched.value = true;
      state.error = '';
    }

    function reset() {
      Object.assign(form, emptyForm());
      Object.assign(errors, { name: '', slug: '' });
      slugTouched.value = false;
      state.error = '';
    }

    async function save() {
      errors.name = form.name.trim() ? '' : 'Name is required.';
      errors.slug = isValidSlug(form.slug.trim()) ? '' : 'Slug may contain only lowercase letters, numbers and hyphens.';
      if (errors.name || errors.slug) return;
      state.saving = true;
      state.error = '';
      const body = { name: form.name.trim(), slug: form.slug.trim(), description: form.description.trim() || null };
      try {
        if (form.id === null) {
          await api.post('/api/admin/categories', body);
          notify(`Category "${body.name}" created.`);
        } else {
          await api.put(`/api/admin/categories/${form.id}`, body);
          notify(`Category "${body.name}" saved.`);
        }
        reset();
        await load();
      } catch (err) {
        state.error = errorMessage(err);
      } finally {
        state.saving = false;
      }
    }

    async function remove(c) {
      const note = c.post_count > 0 ? `\nIt will be removed from ${c.post_count} post(s).` : '';
      if (!window.confirm(`Delete the category "${c.name}"?${note}`)) return;
      try {
        await api.del(`/api/admin/categories/${c.category_id}`);
        notify(`Category "${c.name}" deleted.`);
        if (form.id === c.category_id) reset();
        await load();
      } catch (err) {
        notify(errorMessage(err), 'error');
      }
    }

    return { list, state, form, errors, slugTouched, canManage, isDefault, edit, reset, save, remove };
  },
};
