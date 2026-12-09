// Notifications shown briefly in the top-right corner
import { reactive, readonly } from 'vue';

const state = reactive({ items: [] });
let nextId = 1;

/** kind: 'success' | 'error' | 'info' */
export function notify(message, kind = 'success', timeout = 4000) {
  const id = nextId++;
  state.items.push({ id, message, kind });
  if (timeout > 0) setTimeout(() => dismiss(id), timeout);
}

export function dismiss(id) {
  const i = state.items.findIndex((x) => x.id === id);
  if (i >= 0) state.items.splice(i, 1);
}

export const notifications = readonly(state);
