// Sanitizing post content (HTML) before display
//
// Authors can write content too, so passing it to v-html as-is would allow
// script injection (XSS). Only allowed tags and attributes are kept.
//
// * script / style / iframe etc. are removed along with their contents
// * disallowed tags are unwrapped, keeping their contents
// * on* and style attributes are removed; href / src allow only http(s), mailto and relative URLs

const ALLOWED_TAGS = new Set([
  'a', 'abbr', 'b', 'blockquote', 'br', 'caption', 'cite', 'code', 'del', 'div', 'em', 'figcaption',
  'figure', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hr', 'i', 'img', 'ins', 'kbd', 'li', 'mark', 'ol',
  'p', 'pre', 's', 'small', 'span', 'strong', 'sub', 'sup', 'table', 'tbody', 'td', 'tfoot', 'th',
  'thead', 'tr', 'u', 'ul',
]);

const DROP_WITH_CONTENT = new Set([
  'script', 'style', 'iframe', 'object', 'embed', 'template', 'noscript', 'svg', 'math', 'form',
  'input', 'button', 'textarea', 'select', 'link', 'meta', 'base', 'frame', 'frameset',
]);

const ALLOWED_ATTRS = {
  '*': ['title', 'class', 'lang', 'dir'],
  a: ['href', 'name'],
  img: ['src', 'alt', 'width', 'height'],
  td: ['colspan', 'rowspan'],
  th: ['colspan', 'rowspan', 'scope'],
  ol: ['start', 'reversed'],
  blockquote: ['cite'],
};

const URL_ATTRS = new Set(['href', 'src', 'cite']);

/** Allow only http(s), mailto and relative URLs (no scheme) */
export function isSafeUrl(value) {
  const v = value.replace(/[\u0000- \u007f-\u009f]/g, '');
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(v);
  return scheme === null || ['http', 'https', 'mailto'].includes(scheme[1].toLowerCase());
}

function cleanNode(node) {
  for (const child of [...node.childNodes]) {
    if (child.nodeType === Node.ELEMENT_NODE) {
      const tag = child.localName;
      if (DROP_WITH_CONTENT.has(tag)) {
        child.remove();
        continue;
      }
      cleanNode(child);
      if (!ALLOWED_TAGS.has(tag)) {
        child.replaceWith(...child.childNodes);
        continue;
      }
      const allowed = new Set([...(ALLOWED_ATTRS['*'] ?? []), ...(ALLOWED_ATTRS[tag] ?? [])]);
      for (const attr of [...child.attributes]) {
        const name = attr.name.toLowerCase();
        if (!allowed.has(name) || (URL_ATTRS.has(name) && !isSafeUrl(attr.value))) {
          child.removeAttribute(attr.name);
        }
      }
      if (tag === 'a' && child.hasAttribute('href')) {
        child.setAttribute('rel', 'noopener noreferrer nofollow');
      }
    } else if (child.nodeType !== Node.TEXT_NODE) {
      child.remove(); // comments etc.
    }
  }
}

/** Return the sanitized HTML string */
export function sanitizeHtml(html) {
  // <template> content is inert (scripts do not run and images are not loaded)
  const tpl = document.createElement('template');
  tpl.innerHTML = html ?? '';
  cleanNode(tpl.content);
  return tpl.innerHTML;
}
