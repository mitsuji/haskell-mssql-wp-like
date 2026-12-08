# client — Vue 3 client (no build)

The public blog and the admin panel. Served as static files by the server (`../server`).

- ES modules that load Vue 3 + vue-router via an **importmap**. No compiling or bundling.
- Components use the Composition API (`setup()`).
- Templates are written in `<template id="tpl-...">` elements in `index.html` and referenced from components with `template: '#tpl-...'`
  (uses the Vue build with the runtime compiler, `vue.esm-browser.prod.js`).
- Vue and vue-router are bundled in `vendor/` (no CDN dependency). To replace them, copy
  `dist/vue.esm-browser.prod.js` and `dist/vue-router.esm-browser.prod.js` from the npm packages.

## Layout

```
index.html              importmap and all templates
css/style.css
js/main.js              routing, login check (navigation guard), startup
js/api.js               fetch wrapper (errors are ApiError; Japanese localization of messages)
js/auth.js              logged-in user (shared reactive state)
js/format.js            date/time, slug, etc. conversions (pure functions, no DOM)
js/sanitize.js          sanitizing post body HTML (XSS protection)
js/notify.js            notifications in the top-right corner of the screen
js/components.js        pager, status badge
js/pages/*.js           pages
vendor/                 Vue, vue-router (MIT)
tests/                  tests
```

### Caveats of in-DOM templates

Templates are parsed by the browser as HTML, so they are written slightly differently from single-file components.

- Attribute names are lowercased → pass props in kebab-case (`:per-page="..."`)
- Self-closing tags cannot be used → `<app-pager ...></app-pager>`
- Do not place custom components directly inside `<table>` (HTML parsing moves them outside)

## Pages

| URL | Page | Permission |
|---|---|---|
| `/` | List of published posts | |
| `/category/:slug` | Published posts by category | |
| `/posts/:slug` | Post | |
| `/login` | Login (`?redirect=` sets the return destination) | |
| `/admin/posts` | List of posts (filter by status, category, own posts, keyword) | Logged in |
| `/admin/posts/new`, `/admin/posts/:id` | Create / edit / delete posts (other users' posts are view-only) | Logged in |
| `/admin/categories` | List / create / edit / delete categories | Changes require editor / admin |
| `/admin/users`, `/admin/users/new`, `/admin/users/:id` | User management | admin |
| `/admin/profile` | Own profile and password change | Logged in |

- Permission checks on the client only toggle what is displayed. The actual checks are done by the server (and the stored procedures).
- If the admin panel gets a 401 (session expired), it returns to the login page.
- Post bodies are HTML. Since authors can write them too, `sanitizeHtml` keeps only allowed tags and attributes before display
  (removing script, iframe, on* attributes, style attributes, `javascript:` URLs, etc.).

## Development

Once the server is running, the client works at `http://localhost:3000/` (`../server/README.md`). Just save a file and reload the browser to see changes.

## Tests

```bash
cd client

# Unit tests (pure functions in format.js, api.js)
node --test tests/unit.test.mjs

# E2E tests (drive a running server in a browser; requires Playwright)
#   Run against a DB freshly recreated with ../sql/setup.sh. Data created is deleted at the end.
BASE_URL=http://localhost:3000 node --test tests/e2e.test.mjs

# Take screenshots of the main pages and combine them into a PDF
SCREENSHOT_DIR=/tmp/shots node --test tests/e2e.test.mjs
node tests/make-pdf.mjs /tmp/shots screens.pdf
```

What the E2E tests cover: public site display and 404, login (failure, return destination), creating categories and posts, input validation, duplicate errors,
filtering, reflection on the public site, body sanitization (XSS), user creation, protection of the last admin, author permissions (view-only,
restricted screens), password change, session expiry, smartphone layout, post reassignment and user deletion.
