// Exercise the distributable site under a subdirectory on a fresh loopback port.
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const {createServer} = require('node:http');
const {createHash} = require('node:crypto');
const path = require('node:path');
const execFile = require('node:util').promisify(require('node:child_process').execFile);
const {chromium} = require('playwright');

const output = path.resolve('builds/viewer');
const prefix = '/demos/mset/';
const types = {'.css':'text/css','.js':'text/javascript','.html':'text/html','.wasm':'application/wasm',
  '.json':'application/json','.png':'image/png','.webmanifest':'application/manifest+json'};
const server = createServer(async (request, response) => {
  const url = new URL(request.url, 'http://localhost');
  if (url.pathname===prefix+'host.html') {
    response.writeHead(200, {'Content-Type':'text/html'}).end('<!doctype html><title>Embedding demo</title>');
    return;
  }
  const file = url.pathname.slice(prefix.length) || 'index.html';
  if (!url.pathname.startsWith(prefix) || !/^[\w.-]+$/.test(file)) {
    response.writeHead(404).end();
    return;
  }
  try {
    const data = await fs.readFile(path.join(output, file));
    response.writeHead(200, {'Content-Type':types[path.extname(file)] || 'text/plain'}).end(data);
  } catch { response.writeHead(404).end(); }
});

async function ready(page) {
  await page.waitForFunction(() => performance.getEntriesByName('shared-done').length &&
    document.querySelector('#rotation').value === '90' &&
    document.querySelector('#viewer-error').textContent === '');
  // A settled image can still be fading in.
  await page.waitForTimeout(650);
}

async function pixelHash(frame) {
  return frame.locator('canvas').first().evaluate(async canvas => {
    const ctx = new OffscreenCanvas(canvas.width,canvas.height).getContext('2d');
    ctx.drawImage(canvas,0,0);
    const bytes = ctx.getImageData(0,0,canvas.width,canvas.height).data;
    return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),
      x => x.toString(16).padStart(2,'0')).join('');
  });
}

(async () => {
  await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
  let browser;
  try {
    const root = 'http://127.0.0.1:' + server.address().port + prefix;
    browser = await chromium.launch({channel:'chrome'});
    const viewport = {width:320,height:240};
    const ctx = await browser.newContext({viewport});
    await ctx.addInitScript(() => {
      // Inspect the requested clipboard data without touching the desktop clipboard.
      Object.defineProperty(navigator, 'clipboard', {value:{
        writeText: async text => {window.copied = text;},
        write: async items => {window.postImage = await items[0].getType('image/png');},
      }});
      window.open = url => {window.compose = String(url); return null;};
    });
    const page = await ctx.newPage();
    // Open the embed without a fragment. Odd dimensions exercise half-pixel grid rounding.
    await page.goto(root+'still-embed.html?test');
    const home = page.frames().find(frame => frame.parentFrame());
    await home.waitForFunction(() => window.mandelbrotControls);
    await page.locator('iframe').evaluate(frame => {frame.style.width = '323px'; frame.style.height = '243px';});
    await home.waitForFunction(() => document.querySelector('canvas').width === 321 && performance.getEntriesByName('shared-done').length);
    const preset = '1740915533,0,3,3,67,144,118';
    const homeState = await home.evaluate(async () => {
      document.getElementById('copy-link').click();
      const canvas = document.querySelector('canvas');
      return {link: window.copied,
        filter: getComputedStyle(canvas).filter,
        depth: document.querySelector('.zoom-slider').valueAsNumber};
    });
    assert.equal(new URL(homeState.link).hash, '#view=-0.5,0,1&palette=' + preset);
    assert.equal(homeState.depth, 0);
    assert.equal(homeState.filter, 'none');
    await home.waitForTimeout(650);
    const homePixels = await home.evaluate(() => {
      const canvas = document.querySelector('canvas');
      const ctx = new OffscreenCanvas(canvas.width, canvas.height).getContext('2d');
      ctx.filter = canvas.style.filter;
      ctx.drawImage(canvas, 0, 0);
      return Array.from(ctx.getImageData(0, 0, canvas.width, canvas.height).data);
    });
    assert.deepEqual(Buffer.from(homePixels), await fs.readFile('builds/checks/home.rgba'), 'default home pixels');
    await page.goto(root+'still.html?page&test#view=-0.738,0.135,16&palette=42,90,6,4,100,100,100');
    await ready(page);
    const expected = await pixelHash(page);
    const native = await fs.readFile('builds/checks/native.rgba');
    assert.equal(expected, createHash('sha256').update(native).digest('hex'), 'native and Wasm settled RGBA');
    await page.locator('#info').press('Enter');
    await page.locator('#copy-link').press('Enter');
    const link = await page.evaluate(() => window.copied);
    assert.equal(new URL(link).pathname,prefix);
    assert(link.includes('?full#view=') && link.endsWith('&palette=42,90,6,4,100,100,100'));
    await page.locator('#copy-embed').press('Enter');
    const embed = await page.evaluate(() => window.copied);
    // Reopen in new storage at the same canvas size, including a cross-origin embed.
    const reopened = await browser.newPage({viewport});
    await reopened.goto(link);
    const full = await (await reopened.locator('#viewer').elementHandle()).contentFrame();
    await ready(full);
    for (const view of [reopened,full]) {
      assert.match(await view.title(), /^MSet /);
      assert.equal(await view.locator('link[rel=icon]').evaluate(link => link.href),root+'app-icon.png');
      assert.equal(await view.locator('link[rel=apple-touch-icon]').evaluate(link => link.href),root+'app-icon.png');
      assert.equal(await view.locator('link[rel=manifest]').evaluate(link => link.href),root+'app.webmanifest');
    }
    const manifest = await (await ctx.request.get(root+'app.webmanifest')).json();
    assert.equal(manifest.name,'MSet');
    assert.equal(manifest.icons[0].src,'app-icon.png');
    const icon = await ctx.request.get(root+'app-icon.png');
    assert((await icon.body()).equals(await fs.readFile(require('../app-release.json').icon)), 'MSet icon');
    // Apple applies its own corner mask to the square artwork.
    assert(await reopened.evaluate(async () => {
      const img = new Image();
      img.src = document.querySelector('link[rel=apple-touch-icon]').href;
      await img.decode();
      if (img.width !== 1024 || img.height !== 1024) return false;
      const ctx = new OffscreenCanvas(img.width,img.height).getContext('2d');
      ctx.drawImage(img,0,0);
      const rgba = ctx.getImageData(0,0,img.width,img.height).data;
      for (let i=3;i<rgba.length;i+=4) if (rgba[i] !== 255) return false;
      return true;
    }), 'The 1024px app icon must be opaque through all four corners');
    assert.equal(await pixelHash(full),expected);
    await reopened.goto(root.replace('127.0.0.1','localhost')+'host.html');
    await reopened.setContent('<style>body{margin:0}iframe{width:320px;height:240px}</style>'+embed);
    const frame = reopened.frames().find(f => f.parentFrame());
    await ready(frame);
    assert.equal(await pixelHash(frame),expected);
    // Change the palette adjustments before exporting the visible pixels.
    await page.evaluate(() => {
      for (const [id,value] of [['saturation',50],['brightness',120]]) {
        const input = document.getElementById(id);
        input.value = value; input.dispatchEvent(new Event('input'));
      }
    });
    assert.equal(new URLSearchParams(new URL(page.url()).hash.slice(1)).get('palette'), '42,90,6,4,50,100,120');
    const pending = page.waitForEvent('download');
    await page.locator('#download-image').press('Enter');
    const download = await pending;
    const png = await fs.readFile(await download.path());
    assert.match(download.suggestedFilename(),/\.png$/);
    const filteredHash = await page.evaluate(async bytes => {
      const image = await createImageBitmap(new Blob([Uint8Array.from(bytes)],{type:'image/png'}));
      const source=document.querySelector('canvas');
      const ctx=new OffscreenCanvas(source.width,source.height).getContext('2d');
      ctx.filter=source.style.filter;
      ctx.drawImage(source,0,0);
      const expected=ctx.getImageData(0,0,source.width,source.height).data;
      ctx.filter='none'; ctx.drawImage(image,0,0);
      const actual=ctx.getImageData(0,0,source.width,source.height).data;
      if (!expected.every((v,i) => actual[i]===v)) throw Error('PNG differs from the filtered canvas');
      return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', actual)),
        x => x.toString(16).padStart(2,'0')).join('');
    },Array.from(png));
    const filteredNative = await fs.readFile('builds/checks/native-filtered.rgba');
    assert.equal(filteredHash, createHash('sha256').update(filteredNative).digest('hex'), 'native and browser filtered RGBA');
    await page.locator('#post-view').press('Enter');
    await page.waitForFunction(() => window.compose && window.postImage?.type==='image/png');
    assert.equal(await page.evaluate(() => new URL(window.compose).host),'x.com');
    console.log('Matched native/Wasm RGBA, restored link and iframe, checked filtered PNG and desktop post payload.');
    await browser.close();
    browser = null;
    const args = ['tests/footer-browser.cjs',root.slice(0,-1)];
    const footer = await execFile(process.execPath,args);
    process.stdout.write(footer.stdout);
  } finally {
    if (browser) await browser.close();
    server.close();
  }
})().catch(error => {console.error(error); process.exitCode=1;});
