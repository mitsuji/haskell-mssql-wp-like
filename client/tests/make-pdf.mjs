// Combine the screenshots taken by the E2E tests into a single PDF
//
//   node tests/make-pdf.mjs <SCREENSHOT_DIR> <output.pdf> [test result text]
//
// Pages follow the order in SCREENSHOT_DIR/manifest.json (written by e2e.test.mjs), one screen per page.
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join } from 'node:path';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');

const [dir, out, summaryArg] = process.argv.slice(2);
if (!dir || !out) {
  console.error('usage: node tests/make-pdf.mjs <SCREENSHOT_DIR> <out.pdf> [summary]');
  process.exit(2);
}

const manifest = JSON.parse(readFileSync(join(dir, 'manifest.json'), 'utf8'));
const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const date = new Date().toLocaleString('en-US', { timeZone: 'Asia/Tokyo' });

const toc = manifest.shots
  .map((s, i) => `<li><span class="no">${i + 1}</span>${esc(s.title)}</li>`)
  .join('');

const pages = manifest.shots
  .map((s, i) => {
    const mobile = s.viewport && s.viewport.width < 600;
    return `
    <section class="shot ${mobile ? 'mobile' : ''}">
      <header>
        <h2><span class="no">${i + 1}</span>${esc(s.title)}</h2>
        <p>${esc(s.caption)}</p>
      </header>
      <figure><img src="data:image/png;base64,${readFileSync(join(dir, s.file)).toString('base64')}"></figure>
    </section>`;
  })
  .join('');

const html = `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><style>
  @page { size: A4 landscape; margin: 12mm; }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: 'IPAGothic', 'Noto Sans JP', sans-serif; color: #1f2328; }
  .cover { height: 182mm; display: flex; flex-direction: column; justify-content: center; page-break-after: always; }
  .cover h1 { font-size: 30pt; margin: 0 0 4mm; }
  .cover .sub { font-size: 13pt; color: #57606a; margin: 0 0 10mm; }
  .cover .summary { font-size: 11pt; background: #f6f8fa; border: 1px solid #d0d7de; border-radius: 3mm; padding: 4mm 6mm; white-space: pre-wrap; margin-bottom: 8mm; }
  .cover ol { columns: 2; list-style: none; padding: 0; margin: 0; font-size: 11pt; }
  .cover li { margin: 1.2mm 0; }
  .no { display: inline-block; min-width: 7mm; height: 7mm; line-height: 7mm; text-align: center; border-radius: 50%; background: #2457c5; color: #fff; font-size: 9pt; margin-right: 2.5mm; }
  .shot { height: 186mm; display: flex; flex-direction: column; page-break-after: always; overflow: hidden; }
  .shot:last-child { page-break-after: auto; }
  .shot header { flex: none; margin-bottom: 3mm; }
  .shot h2 { font-size: 15pt; margin: 0 0 1.5mm; display: flex; align-items: center; }
  .shot p { margin: 0; font-size: 10pt; color: #57606a; }
  figure { flex: 1; min-height: 0; margin: 0; display: flex; align-items: flex-start; justify-content: center; }
  figure img { max-width: 100%; max-height: 100%; object-fit: contain; border: 1px solid #d0d7de; border-radius: 2mm; box-shadow: 0 1mm 3mm rgba(0,0,0,.08); }
</style></head><body>
  <section class="cover">
    <h1>wp-like — Client screens</h1>
    <p class="sub">Captured while running the E2E tests (tests/e2e.test.mjs) · ${esc(date)} · ${esc(manifest.baseUrl)}</p>
    ${summaryArg ? `<div class="summary">${esc(summaryArg)}</div>` : ''}
    <ol>${toc}</ol>
  </section>
  ${pages}
</body></html>`;

const browser = await chromium.launch();
const page = await browser.newPage();
await page.setContent(html, { waitUntil: 'load' });
await page.pdf({ path: out, format: 'A4', landscape: true, printBackground: true, preferCSSPageSize: true });
await browser.close();
console.log(`wrote ${out} (${manifest.shots.length} screenshots)`);
