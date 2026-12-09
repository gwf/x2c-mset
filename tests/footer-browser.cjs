// Pass a second origin to compare navigation pixels with the frozen prototype.
const {chromium} = require('playwright');
const assert = require('node:assert/strict');
const [candidate, baseline] = process.argv.slice(2);
if (!candidate) throw Error('Pass the viewer URL and an optional baseline URL.');

// Both viewers use the same colors for the navigation pixel comparisons.
async function comparisonPalette(frame) {
  await frame.evaluate(() => {
    if (window.mandelbrotPalette) {
      mandelbrotPalette.setPalette({seed:0,stops:12,cycles:1,phase:0,contrast:100});
      document.querySelector('canvas').style.filter = 'none';
    } else {
      for (const [id,n] of [['stops',12],['cycles',1],['phase',0],['saturation',100],['brightness',100],['contrast',100]]) {
        const input = document.getElementById(id);
        input.value = n;
        input.dispatchEvent(new Event('input'));
      }
    }
  });
  await frame.waitForFunction(isSettled, null, {timeout:120000});
}

function isSettled() {
  if (window.sharedViewer) return sharedViewer.stats().completed && !sharedViewer.stats().pendingWorkers;
  const d = window.mandelbrotPalette?.diagnostics();
  return d && !d.palettePending && !d.fading && performance.getEntriesByName('still-done').length;
}

async function readView() {
  const c = document.querySelector('canvas');
  const ctx = new OffscreenCanvas(c.width,c.height).getContext('2d');
  ctx.drawImage(c,0,0);
  const data = ctx.getImageData(0,0,c.width,c.height).data;
  const camera = new URLSearchParams(location.hash.slice(1)).get('view').split(',').map(Number);
  const packed = await new Response(new Blob([data]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer();
  const pixels = await new Promise(resolve => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result.split(',')[1]);
    reader.readAsDataURL(new Blob([packed]));
  });
  return {camera,pixels};
}

function compareView(candidate, frozen, label) {
  for (let i = 0; i < 3; i++)
    assert(Math.abs(candidate.camera[i] - frozen.camera[i]) <= 1e-12 * Math.max(1,Math.abs(frozen.camera[i])), label + ' camera ' + candidate.camera + ' vs ' + frozen.camera);
  const unpack = s => require('node:zlib').gunzipSync(Buffer.from(s,'base64'));
  const a = unpack(candidate.pixels), b = unpack(frozen.pixels);
  assert.equal(a.length,b.length);
  let changed = 0, sum = 0, max = 0;
  for (let i = 0; i < a.length; i += 4) {
    let peak = 0;
    for (let c = i; c < i+3; c++) {
      const delta = Math.abs(b[c]-a[c]);
      sum += delta;
      peak = Math.max(peak,delta);
    }
    if (peak) changed++;
    max = Math.max(max,peak);
  }
  console.log(label, changed, 'changed pixels of', a.length/4, 'max', max, 'mean channel difference', sum/(a.length*.75));
  // Small camera rounding differences can change long orbits near the boundary.
  // The fixed-camera native RGBA checks in viewer.cjs require exact equality.
  assert(changed < .005 * (a.length/4), label + ' differs in at least 0.5% of pixels');
  assert(sum/(a.length*.75) < .1,label + ' mean exceeds 0.1 channel levels');
}

async function probe(browser, origin, ratio, newControls) {
  const page = await browser.newPage({viewport:{width:1140,height:760}, deviceScaleFactor:ratio});
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  try {
    const hash = '#view=-0.6789885087176368,0.3422573003072447,12.67636563576087&palette=0,0,4,3,100,100,100';
    await page.goto(origin + '/still-embed.html?test' + hash);
    await page.locator('main').evaluate(main => {
      main.style.cssText='width:1096px;margin:0';
      main.querySelector('iframe').style.height='690px';
    });
    const frame = page.frames().find(f => f.parentFrame());
    const settled = () => frame.waitForFunction(isSettled, null, {timeout:120000});
    await settled();
    const canvas = await frame.locator('canvas').first().boundingBox();
    assert.equal(canvas.width,1094);
    assert.equal(canvas.height,688);
    const state = () => frame.evaluate(readView);
    const initial = await state();
    async function point(name) {
      await frame.waitForFunction(n => {
        const b = mandelbrotControls.bounds(n);
        // Wait until a toolbar button has slid fully into the viewport.
        return b.w && (!['previous','next','rotation','tray','fullscreen'].includes(n) ||
          b.y + b.h <= innerHeight - 3);
      },name);
      const r = await frame.evaluate(name => mandelbrotControls.bounds(name), name);
      assert(r.w && r.h, name + ' must be visible');
      return [canvas.x+r.x+r.w/2,canvas.y+r.y+r.h/2];
    }
    const click = async name => {
      if (name === 'tray') await page.mouse.move(400,canvas.y+canvas.height-3);
      await page.mouse.click(...await point(name));
      // The stock popover animates its placement before child hit boxes settle.
      await page.waitForTimeout(220);
    };
    if (newControls) {
      await frame.waitForFunction(() => window.mandelbrotControls);
      await page.mouse.move(400,canvas.y+canvas.height-3);
      await click('tray');
      await frame.waitForFunction(() => !document.getElementById('knobs').hidden);
      const cycles = frame.locator('#cycles');
      assert.equal(await cycles.inputValue(),'3');
      assert.equal(await frame.locator('#stops').inputValue(),'4');
      const jobs = () => frame.evaluate(() => sharedViewer.stats().transfers);
      const originalJobs = await jobs();
      for (const count of [1,2,10,3]) {
        await cycles.fill(String(count));
        await settled();
        const recolored = await state();
        assert.equal(recolored.pixels === initial.pixels,count === 3);
        assert.equal(await jobs(),originalJobs,'Cycles recolors saved escape samples');
      }
      const value = async () => Number(await frame.locator('#phase').inputValue());
      const cursor = () => frame.locator('canvas').first().evaluate(c => getComputedStyle(c).cursor);
      const dragPhase = async (dx,dy) => {
        const [x,y] = await point('phase');
        await page.mouse.move(x,y); assert.equal(await cursor(),'ns-resize');
        await page.mouse.down(); assert.equal(await cursor(),'ns-resize');
        await page.mouse.move(x+dx,y+dy,{steps:4}); await page.mouse.up();
      };
      const beforeDrag = await value();
      await dragPhase(32,0);
      assert.equal(await value(), beforeDrag);
      await page.keyboard.down('Shift');
      await dragPhase(0,-32);
      await page.keyboard.up('Shift');
      const fine = await value();
      assert(fine > beforeDrag);
      await page.keyboard.press('Backspace');
      assert.equal(await value(), beforeDrag);
      await dragPhase(0,-32);
      const accepted = await value();
      assert(accepted > fine);
      await page.keyboard.press('Shift+ArrowUp');
      assert.equal(await value(), accepted + 10);
      await page.keyboard.press('PageDown');
      assert.equal(await value(), accepted);
      await click('accept-palette');
      assert.equal(await frame.locator('#knobs').isHidden(),true);
      await click('tray');
      await dragPhase(0,-22);
      assert(await value() > accepted);
      const dials = ['stops','cycles','phase','saturation','contrast','brightness'];
      const centers = await Promise.all(dials.map(point));
      const [,stripY] = await point('rotation');
      const [actionX,acceptY] = await point('accept-palette');
      const [,resetY] = await point('reset-palette');
      assert((await point('cancel-palette'))[1] < resetY && resetY < acceptY);
      assert(actionX > centers.at(-1)[0]);
      assert(stripY-acceptY > 25 && stripY-acceptY < 58, 'Tray sits directly above the palette strip');
      for (let i=1;i<centers.length;i++) {
        assert.equal(centers[i][1],centers[0][1]);
        const gap = centers[2][0]-centers[1][0];
        assert.equal(centers[i][0]-centers[i-1][0],gap + (i === 3 ? 5 : 0));
      }
      for (const name of dials.filter(name => name !== 'phase')) {
        const old = await frame.locator('#'+name).inputValue();
        await page.mouse.move(...await point(name));
        await page.mouse.wheel(0,-100);
        assert.equal(await frame.locator('#'+name).inputValue(),old, 'Hover alone cannot turn a CUI dial');
        await click(name); await page.mouse.wheel(0,-100);
        await frame.waitForFunction(([id,value]) => document.getElementById(id).value !== value,[name,old]);
      }
      await click('reset-palette');
      for (const [id,expected] of [['stops','4'],['cycles','3'],['saturation','100'],['contrast','100'],['brightness','100']])
        assert.equal(await frame.locator('#'+id).inputValue(),expected);
      assert.equal(await value(),accepted);
      assert.equal(await frame.locator('#knobs').isHidden(),false);
      await click('phase'); await page.mouse.wheel(0,-100);
      await frame.waitForFunction(v => +document.getElementById('phase').value > v,accepted);
      await click('cancel-palette');
      assert.equal(await value(),accepted);
      assert.equal(await frame.locator('#knobs').isHidden(),true);
      await click('tray'); await dragPhase(0,14); await page.keyboard.press('Escape');
      assert.equal(await value(),accepted);
      await click('tray'); await dragPhase(0,12);
      await click('tray');
      assert.equal(await frame.locator('#knobs').isHidden(),true);
      assert.equal(await value(),accepted);
      await click('tray'); await dragPhase(0,12);
      const dismissed = await value();
      assert.notEqual(dismissed,accepted);
      await page.mouse.click(45,115);
      await frame.waitForFunction(() => document.getElementById('knobs').hidden);
      assert.equal(await value(),dismissed);
      assert.equal(await cursor(),'crosshair');
      await click('tray'); await dragPhase(0,-12);
      await click('reset-palette'); assert.equal(await value(),dismissed);
      await dragPhase(0,-15);
      const outside = await value();
      assert.notEqual(outside,dismissed);
      await page.mouse.click(canvas.x+canvas.width+14,200);
      await frame.waitForFunction(() => document.getElementById('knobs').hidden);
      assert.equal(await value(),outside);
      await click('info');
      const card = frame.locator('#about');
      assert.equal(await card.getByRole('button').count(),4);
      await frame.locator('#repo-link').evaluate(link => link.addEventListener('click', event => {
        event.preventDefault();
        window.repositoryLink = link.href;
      }, {once:true}));
      await click('repo-link');
      assert.equal(await frame.evaluate(() => window.repositoryLink),'https://github.com/gwf/x2c-mset');
      assert.equal(await frame.locator('#author-link').getAttribute('href'),'https://flake.org');
      assert.equal(await frame.locator('#x2c-link').getAttribute('href'),'https://x2c-lang.dev');
      await page.mouse.move(...await point('copy-link')); assert.equal(await cursor(),'pointer');
      await page.keyboard.press('Escape');
      await frame.waitForFunction(() => document.getElementById('about').hidden);
      await page.mouse.move(300,canvas.y+canvas.height-3);
      await page.mouse.move(...await point('next')); assert.equal(await cursor(),'pointer');
      await click('next'); await click('previous');
      const [rx,ry] = await point('rotation');
      await page.mouse.move(rx,ry); assert.equal(await cursor(),'ew-resize'); await page.mouse.down(); await page.mouse.move(rx+75,ry); await page.mouse.up();
      assert.notEqual(await frame.locator('#rotation').inputValue(),'0');
      await page.keyboard.press('Home');
      assert.equal(await frame.locator('#rotation').inputValue(),'0');
      await settled();
      assert.deepEqual(await state(), initial);
    }
    if (newControls) await click('tray');
    await comparisonPalette(frame);
    const launch = await state();
    await page.mouse.move(300,300);
    await page.mouse.down(); await page.mouse.move(335,310,{steps:5}); await page.mouse.up();
    if (newControls) assert(await frame.locator('#knobs').isHidden());
    await settled(); const pan = await state();
    await page.mouse.wheel(0,-100);
    await frame.waitForFunction(old => +new URLSearchParams(location.hash.slice(1)).get('view').split(',')[2] !== old, pan.camera[2]);
    await settled(); const wheel = await state();
    if (newControls) {
      await page.mouse.move(300,canvas.y+canvas.height-3);
      await click('fullscreen');
      await page.waitForFunction(() => !!document.fullscreenElement);
      await page.evaluate(() => document.exitFullscreen());
      await settled();
    }
    assert.notDeepEqual(initial.camera,pan.camera);
    assert.deepEqual(errors,[]);
    return {initial:launch,pan,wheel};
  } finally { await page.close(); }
}

async function footerMotion(browser, origin) {
  const page = await browser.newPage({viewport:{width:480,height:320},reducedMotion:'no-preference'});
  try {
    await page.clock.install();
    await page.goto(origin + '/still.html?test&fullscreen#view=-0.72,0.12,3');
    await page.waitForFunction(() => window.mandelbrotControls?.bounds('depth').w > 0);
    await page.clock.pauseAt(await page.evaluate(() => Date.now()+100));
    const y = () => page.evaluate(() => mandelbrotControls.bounds('depth').y);
    const closed = await y();
    await page.mouse.move(200,318);
    await page.clock.runFor(96);
    const entering = await y();
    await page.clock.runFor(160);
    const open = await y();
    assert.equal(closed-open,34);
    assert(entering > open && entering < (open+closed)/2, 'Ease out on entry');
    await page.mouse.move(200,120);
    await page.clock.runFor(250+96);
    const leaving = await y();
    assert(leaving > open && leaving < (open+closed)/2, 'Ease in on exit');
    await page.mouse.move(200,318);
    // Hit bounds lag the painted row by one layout. The reversal can
    // expose that frame, but must keep the row partway through its travel.
    const reversed = await y();
    assert(reversed > open && reversed < closed && Math.abs(reversed-leaving) < 8);
    await page.clock.runFor(48);
    assert(await y() < reversed, 'The row opens from its intermediate position');
    await page.clock.runFor(240);
    assert.equal(await y(),open);
    await page.emulateMedia({reducedMotion:'reduce'});
    await page.mouse.move(200,120);
    await page.clock.runFor(340);
    assert.equal(await y(),closed);
    await page.mouse.move(200,318);
    await page.clock.runFor(32);
    assert.equal(await y(),open, 'Reduced motion jumps to the final layout');
  } finally { await page.close(); }
}

async function pinch(browser, origin, testFooter) {
  const page = await browser.newPage({viewport:{width:480,height:320},deviceScaleFactor:2,hasTouch:true});
  try {
    await page.goto(origin + '/still.html?test&fullscreen#view=-0.72,0.12,3');
    const settled = () => page.waitForFunction(isSettled, null, {timeout:120000});
    await settled();
    if (testFooter) {
      await page.waitForFunction(() => window.mandelbrotControls);
      await page.touchscreen.tap(460,315);
      assert.equal(await page.evaluate(() => !!document.fullscreenElement),false);
      await page.waitForFunction(() => mandelbrotControls.bounds('next').w > 0);
      await page.waitForFunction(() => mandelbrotControls.bounds('next').w === 0);
    }
    await page.goto(origin + '/still.html?test&fullscreen#view=-0.72,0.12,3&palette=0,0,12,1,100,100,100');
    await settled();
    await comparisonPalette(page);
    const cdp = await page.context().newCDPSession(page);
    for (const [type,xs] of [['touchStart',[170,310]],['touchMove',[155,325]],
                              ['touchMove',[145,335]],['touchEnd',[]]]) {
      await cdp.send('Input.dispatchTouchEvent',{type,touchPoints:xs.map((x,id) => ({x,y:140,id}))});
    }
    await settled();
    return await page.evaluate(readView);
  } finally { await page.close(); }
}

(async () => {
  const browser = await chromium.launch({channel:'chrome'});
  try {
    for (const ratio of [1,2]) {
      const before = baseline && await probe(browser,baseline,ratio,false);
      const after = await probe(browser,candidate,ratio,true);
      if (before) for (const name of ['initial','pan','wheel']) compareView(after[name],before[name],name+' DPR '+ratio);
      console.log('Checked launch, footer, pan and wheel at DPR',ratio);
    }
    await footerMotion(browser,candidate);
    console.log('Verified eased entry, exit, reversal and reduced motion.');
    const touch = await pinch(browser,candidate,true);
    if (baseline) compareView(touch,await pinch(browser,baseline,false),'pinch');
    console.log('Checked touch pinch at the default iteration ceiling.');
  } finally { await browser.close(); }
})().catch(error => {console.error(error);process.exitCode=1;});
