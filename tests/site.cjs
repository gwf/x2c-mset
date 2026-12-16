// Check the assembled site at its real URL, using only the published browser interface.
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const {createServer} = require('node:http');
const {chromium} = require('playwright');

async function settled(frame, after = 0) {
  await frame.waitForFunction(n => performance.getEntriesByName('shared-done').length > n,
    after, {timeout:60000});
  assert.equal(await frame.locator('#viewer-error').textContent(), '');
}

async function image(frame, png) {
  return frame.evaluate(async bytes => {
    const canvas = document.querySelector('canvas');
    const ctx = new OffscreenCanvas(canvas.width,canvas.height).getContext('2d');
    if (bytes) {
      const img = await createImageBitmap(new Blob([Uint8Array.from(bytes)], {type:'image/png'}));
      if (img.width !== canvas.width || img.height !== canvas.height) throw Error('PNG size mismatch');
      ctx.drawImage(img,0,0);
    } else {
      ctx.filter = getComputedStyle(canvas).filter;
      ctx.drawImage(canvas,0,0);
    }
    const pixels = ctx.getImageData(0,0,canvas.width,canvas.height).data;
    const hash = await crypto.subtle.digest('SHA-256',pixels);
    return Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2,'0')).join('');
  }, png && [...png]);
}

async function run() {
  const root = new URL(process.argv[2]);
  const browser = await chromium.launch({channel:'chrome'});
  let embed;
  const host = createServer((req,res) => res.writeHead(200,{'Content-Type':'text/html'}).end(embed));
  const errors = [];
  try {
    const ctx = await browser.newContext({viewport:{width:1100,height:850}});
    await ctx.grantPermissions(['clipboard-read','clipboard-write'],{origin:root.origin});
    const landing = await ctx.newPage();
    landing.on('pageerror', e => errors.push(e.message));
    landing.on('response', r => {if (r.status() >= 400) errors.push(r.status()+' '+r.url());});
    assert.equal((await landing.goto(root.href)).status(),200);
    assert.equal(await landing.locator('h1').innerText(),'MSet');
    assert.match(await landing.locator('#back-view').textContent(),/Back to MSet/);
    assert.equal(await landing.locator('#mac-install code').innerText(),'MSet.app');
    assert.equal(await landing.locator('#guide h3').count(),3);
    assert(await landing.locator('.intro + #stage > #viewer').isVisible());
    const install = landing.locator('#guide + #install');
    for (const [heading,file] of [['Install on macOS','mset-macos-arm64.zip'],['Install on Ubuntu','mset-linux-amd64.deb']]) {
      const platform = install.locator('section').filter({has:landing.getByRole('heading',{name:heading})});
      const download = platform.locator(`a[download][href="https://flake.org/downloads/mset/${file}"]`);
      assert(await download.isVisible(), file);
      const steps = platform.locator('ol');
      assert.equal(await download.getAttribute('aria-describedby'),await steps.getAttribute('id'));
      assert.equal(await steps.locator('li').count(),3);
    }
    const source = install.locator('section').filter({has:landing.getByRole('heading',{name:'Get the source'})});
    assert.equal(await source.getByRole('link').getAttribute('href'),'https://github.com/gwf/x2c-mset');
    const frame = await (await landing.locator('#viewer').elementHandle()).contentFrame();
    await settled(frame);
    assert.equal(new URL('./',frame.url()).href,new URL('./',root).href,'viewer stays in the guide directory');
    assert.match(frame.url(), /#view=-0\.5,0,1&palette=/);
    const box = await landing.locator('#viewer').boundingBox();
    const count = await frame.evaluate(() => performance.getEntriesByName('shared-done').length);
    await landing.mouse.move(box.x + box.width * .65, box.y + box.height * .42);
    await landing.mouse.wheel(0,-120);
    await frame.waitForFunction(() => Number(new URLSearchParams(location.hash.slice(1)).get('view').split(',')[2]) > 1);
    await settled(frame,count);
    const oldPalette = new URL(frame.url()).hash.split('&palette=')[1];
    await frame.locator('#next').press('Enter');
    await frame.waitForFunction(old => location.hash.split('&palette=')[1] !== old,oldPalette);
    await frame.waitForTimeout(650);
    const state = new URL(frame.url()).hash;
    const expected = await image(frame);
    const viewport = await frame.locator('canvas').first().evaluate(c => ({width:c.width,height:c.height}));
    const copied = () => landing.evaluate(() => navigator.clipboard.readText());
    const snapshotEvent = landing.waitForEvent('download');
    await landing.getByRole('button',{name:'Download snapshot'}).click();
    const snapshot = await snapshotEvent;
    assert.match(snapshot.suggestedFilename(), /^mandelbrot-.*\.png$/);
    assert.equal(await image(frame,await fs.readFile(await snapshot.path())),expected,'snapshot pixels');
    await frame.locator('#info').press('Enter');
    await frame.locator('#copy-link').press('Enter');
    const link = await copied();
    assert.equal(link,new URL('?full'+state,root).href);
    await frame.locator('#copy-embed').press('Enter');
    const markup = await copied();
    const src = await landing.evaluate(html => new DOMParser().parseFromString(html,'text/html').querySelector('iframe').src, markup);
    assert.equal(src,new URL('still.html'+state,root).href);
    const pending = landing.waitForEvent('download');
    await frame.locator('#download-image').press('Enter');
    const download = await pending;
    assert.equal(await image(frame,await fs.readFile(await download.path())),expected,'PNG pixels');

    // The recipient already has a different camera and palette in the installed app.
    const key = 'mset:' + new URL('../mset-offline/',root).pathname;
    const prior = '#view=-0.72,0.12,3&palette=36678085,0,3,3,67,144,118';
    const fresh = await browser.newPage({viewport, storageState:{cookies:[], origins:[
      {origin:root.origin, localStorage:[{name:key, value:prior}]}
    ]}});
    assert.equal((await fresh.goto(link)).status(),200);
    const full = await (await fresh.locator('#viewer').elementHandle()).contentFrame();
    await settled(full);
    assert.equal(new URL(fresh.url()).hash,state);
    assert.equal(await image(full),expected,'shared link pixels');
    assert(await fresh.locator('#back-view').isVisible());
    assert(await fresh.locator('#install').isHidden());
    const originalDocument = await full.evaluateHandle(() => document);
    for (const exit of ['button','escape']) {
      const before = new URL(full.url()).hash;
      await fresh.mouse.move(viewport.width/2, viewport.height/2);
      await fresh.mouse.wheel(0,-120);
      await full.waitForFunction(old => location.hash.split('&')[0] !== old.split('&')[0],before);
      await full.locator('#next').press('Enter');
      await full.waitForFunction(old => location.hash.split('&')[1] !== old.split('&')[1],before);
      const changed = new URL(full.url()).hash;
      if (exit === 'button') await fresh.locator('#back-view').click();
      else {
        await full.locator('#tray').press('Enter');
        await full.waitForFunction(() => !document.querySelector('#knobs').hidden);
        await full.locator('canvas').first().press('Escape');
        await full.waitForFunction(() => document.querySelector('#knobs').hidden);
        assert(await fresh.locator('#back-view').isVisible(), 'first Escape closes the dials');
        await full.locator('canvas').first().press('Escape');
      }
      await fresh.waitForFunction(() => document.activeElement.id === 'guide-title');
      assert.equal(new URL(fresh.url()).search,'');
      assert.equal(new URL(fresh.url()).hash,changed);
      assert.equal(new URL(full.url()).hash,changed);
      assert(await originalDocument.evaluate(previous => previous === document), 'same viewer document');
      await fresh.locator('#open-view').click();
      assert.equal(new URL(fresh.url()).hash,changed);
    }
    // Open on a different size display. The raster must fit its new pixel grid
    // without replacing the shared coordinates when the guide reappears.
    await fresh.setViewportSize({width:390,height:844});
    await fresh.goto(link);
    await fresh.waitForFunction(hash => {
      const child = document.getElementById('viewer')?.contentWindow;
      return child?.location.hash === hash && child.performance.getEntriesByName('shared-done').length;
    },state);
    const phone = await (await fresh.locator('#viewer').elementHandle()).contentFrame();
    await settled(phone);
    assert.equal(await phone.evaluate(() => innerWidth),390);
    assert.equal(await phone.evaluate(() => innerHeight),844);
    assert.equal(new URL(phone.url()).hash,state);
    await fresh.locator('#back-view').click();
    await fresh.waitForFunction(() => document.activeElement.id === 'guide-title');
    await phone.waitForFunction(() => innerWidth < 390);
    assert.equal(new URL(phone.url()).hash,state);
    assert.equal(await fresh.evaluate(k => localStorage.getItem(k),key),prior,'saved offline view');
    await fresh.setViewportSize(viewport);
    await fresh.goto(new URL('still.html?page'+state,root).href);
    await fresh.waitForURL(link);
    const legacy = await (await fresh.locator('#viewer').elementHandle()).contentFrame();
    await settled(legacy);
    assert.equal(await image(legacy),expected,'old link pixels');
    await fresh.locator('#back-view').press('Escape');
    await fresh.waitForFunction(() => document.activeElement.id === 'guide-title');
    assert.equal(new URL(fresh.url()).hash,state);
    embed = '<!doctype html><style>body{margin:0}iframe{width:100vw;height:100vh}</style>'+markup;
    await new Promise(resolve => host.listen(0,'127.0.0.1',resolve));
    await fresh.goto('http://127.0.0.1:'+host.address().port);
    const child = await (await fresh.locator('iframe').elementHandle()).contentFrame();
    await settled(child);
    assert.notEqual(new URL(fresh.url()).origin,new URL(child.url()).origin);
    assert.equal(await image(child),expected,'cross-origin iframe pixels');
    await fresh.mouse.move(viewport.width/2,viewport.height/2);
    await fresh.mouse.wheel(0,-120);
    await child.waitForFunction(old => location.hash !== old,state);
    // A native window can share a center between pixels on the embed's display.
    const nativeView = [-0.70725305960611051, 0.06968010439469069, 1.681792830507429];
    const nativePalette = '1740915533,0,3,3,67,144,118';
    const nativeURL = new URL('still.html', root);
    nativeURL.hash = 'view='+nativeView.join(',')+'&palette='+nativePalette;
    embed = '<iframe title="MSet" width="640" height="427" src="'+nativeURL.href.replaceAll('&','&amp;')+'"></iframe>';
    await fresh.reload();
    const nativeEmbed = await (await fresh.locator('iframe').elementHandle()).contentFrame();
    await settled(nativeEmbed);
    const restored = new URLSearchParams(new URL(nativeEmbed.url()).hash.slice(1));
    assert.deepEqual(restored.get('view').split(',').map(Number), nativeView);
    assert.equal(restored.get('palette'), nativePalette);
    await fresh.close();

    await landing.locator('#open-view').click();
    assert(await landing.locator('#back-view').isVisible());
    await landing.locator('#back-view').click();
    await landing.reload();
    const overview = await (await landing.locator('#viewer').elementHandle()).contentFrame();
    await settled(overview);
    for (const width of [1100,390]) {
      await landing.setViewportSize({width,height:850});
      await overview.waitForFunction(() => document.querySelector('canvas').clientWidth === innerWidth);
      await landing.waitForTimeout(650);
      assert(await landing.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
      if (process.env.MSET_SCREENSHOTS) await landing.screenshot({path:process.env.MSET_SCREENSHOTS+'/'+width+'.png',fullPage:true});
    }
    assert.deepEqual(errors,[]);
    console.log('Verified '+root.href+' — restored camera and palette, identical share/iframe/PNG pixels '+expected+', interactive cross-origin embed, legacy links, Back to MSet, Escape, and responsive guide.');
  } finally {
    host.close();
    await browser.close();
  }
}
run().catch(e => {console.error(e);process.exitCode=1;});
