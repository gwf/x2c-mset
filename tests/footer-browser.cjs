// Exercise the footer and navigation at desktop and touch sizes.
const {chromium} = require('playwright');
const assert = require('node:assert/strict');
const [origin] = process.argv.slice(2);
if (!origin) throw Error('Pass the viewer URL.');

function isSettled() {
  return window.sharedViewer?.stats().completed && !sharedViewer.stats().pendingWorkers;
}

async function readView() {
  const c = document.querySelector('canvas');
  const ctx = new OffscreenCanvas(c.width,c.height).getContext('2d');
  ctx.drawImage(c,0,0);
  const data = ctx.getImageData(0,0,c.width,c.height).data;
  const camera = new URLSearchParams(location.hash.slice(1)).get('view').split(',').map(Number);
  const bytes = await crypto.subtle.digest('SHA-256',data);
  const pixels = Array.from(new Uint8Array(bytes), x => x.toString(16).padStart(2,'0')).join('');
  return {camera,pixels};
}

async function probe(browser, origin, ratio) {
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
    await frame.waitForFunction(() => window.mandelbrotControls);
    // Drive the HTML controls through keyboard focus, independently of canvas hit testing.
    const rotation = frame.getByRole('slider',{name:'Rotate palette'});
    await rotation.focus();
    await rotation.press('ArrowRight');
    assert.equal(await rotation.inputValue(),'5');
    await rotation.press('Home');
    assert.equal(await rotation.inputValue(),'0');
    const tray = frame.getByRole('button',{name:'Palette settings'});
    await tray.press('Enter');
    assert.equal(await tray.getAttribute('aria-expanded'),'true');
    const phase = frame.getByRole('slider',{name:'Phase',exact:true});
    await phase.press('ArrowUp');
    assert.equal(await phase.inputValue(),'1');
    await frame.getByRole('button',{name:'Cancel palette changes'}).press('Enter');
    assert.equal(await tray.getAttribute('aria-expanded'),'false');
    assert.equal(await rotation.inputValue(),'0');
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
    // A dial keeps the drag when the pointer leaves the tray for the fractal.
    const dialCamera = (await state()).camera;
    const [dialX,dialY] = await point('phase');
    await page.mouse.move(dialX,dialY); await page.mouse.down();
    await page.mouse.move(dialX,dialY-120,{steps:6});
    assert.notEqual(await value(),accepted);
    await page.mouse.move(dialX,dialY,{steps:6}); await page.mouse.up();
    assert.deepEqual((await state()).camera,dialCamera);
    assert.equal(await value(),accepted);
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
    const zoom = () => frame.locator('.zoom-slider').inputValue();
    const dialZoom = await zoom();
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
    assert.equal(await zoom(),dialZoom,'Focused and unfocused dials leave the camera in place');
    await click('cancel-palette');
    await page.mouse.move(400,canvas.y+canvas.height-3);
    const [arrowX,arrowY] = await point('next');
    await page.mouse.move(arrowX,arrowY); await page.mouse.wheel(0,-100);
    await page.mouse.move(canvas.x+2,arrowY); await page.mouse.wheel(0,-100);
    await frame.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    assert.equal(await zoom(),dialZoom,'The palette arrow and the toolbar padding protect the fractal');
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
    const card = frame.getByRole('region', {name:'Help & Share'});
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
    await frame.waitForFunction(() => document.getElementById('help-share').hidden);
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
    await click('tray');
    await page.mouse.move(300,300);
    await page.mouse.down(); await page.mouse.move(335,310,{steps:5}); await page.mouse.up();
    assert(await frame.locator('#knobs').isHidden());
    await settled(); const pan = await state();
    await page.mouse.wheel(0,-100);
    await frame.waitForFunction(old => +new URLSearchParams(location.hash.slice(1)).get('view').split(',')[2] !== old, pan.camera[2]);
    await settled();
    await page.mouse.move(300,canvas.y+canvas.height-3);
    await click('fullscreen');
    await page.waitForFunction(() => !!document.fullscreenElement);
    await page.evaluate(() => document.exitFullscreen());
    await settled();
    assert.notDeepEqual(initial.camera,pan.camera);
    assert.deepEqual(errors,[]);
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

async function historyLimit(browser, origin) {
  const page = await browser.newPage({viewport:{width:480,height:320}});
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  try {
    await page.goto(origin + '/?full#view=-0.72,0.12,3');
    const frame = page.frames().find(f => f.parentFrame());
    await page.waitForFunction(() => {
      const viewer = document.getElementById('viewer').contentWindow;
      return viewer.performance.getEntriesByName('shared-done').length &&
        viewer.location.hash === location.hash && !document.getElementById('snapshot').disabled;
    });
    const before = await frame.evaluate(readView);
    // Either document can hit WebKit's page-wide limit first.
    for (const context of [frame,page]) await context.evaluate(() => {
      const replace = history.replaceState;
      history.replaceState = function() {
        history.replaceState = replace;
        throw new DOMException('History limit', 'SecurityError');
      };
    });
    await page.mouse.move(120,110);
    await page.mouse.down();
    await page.mouse.move(184,110,{steps:4});
    await page.mouse.up();
    const expected = await frame.evaluate(() => {
      let link;
      Object.defineProperty(navigator,'clipboard',{value:{writeText:async text => { link = text; }}});
      document.getElementById('copy-link').click();
      return link;
    });
    assert.notEqual(new URL(expected).hash,new URL(page.url()).hash);
    assert.notEqual((await frame.evaluate(readView)).pixels,before.pixels);
    await page.waitForFunction(link => location.href === link,expected,{timeout:5000});
    assert.equal(new URL(frame.url()).hash,new URL(expected).hash);
    assert.deepEqual(errors,[]);
  } finally { await page.close(); }
}

async function pinch(browser, origin) {
  const page = await browser.newPage({viewport:{width:480,height:320},deviceScaleFactor:2,hasTouch:true});
  try {
    await page.goto(origin + '/still.html?test&fullscreen#view=-0.72,0.12,3');
    const settled = () => page.waitForFunction(isSettled, null, {timeout:120000});
    await settled();
    await page.waitForFunction(() => window.mandelbrotControls);
    await page.touchscreen.tap(460,315);
    assert.equal(await page.evaluate(() => !!document.fullscreenElement),false);
    await page.waitForFunction(() => mandelbrotControls.bounds('next').w > 0);
    await page.waitForFunction(() => mandelbrotControls.bounds('next').w === 0);
    await page.goto(origin + '/still.html?test&fullscreen#view=-0.72,0.12,3&palette=0,0,12,1,100,100,100');
    await settled();
    const before = await page.evaluate(readView);
    await page.mouse.move(120,110); await page.mouse.down();
    await page.mouse.move(140,260,{steps:5});
    const middle = (await page.evaluate(readView)).camera;
    await page.mouse.move(140,315,{steps:5}); await settled();
    const edge = (await page.evaluate(readView)).camera;
    assert.ok(edge[1] > middle[1], 'A plot drag must continue through the footer');
    await page.mouse.move(120,110,{steps:5}); await page.mouse.up(); await settled();
    assert.equal((await page.evaluate(readView)).pixels,before.pixels,'Returning to the start restores the image');
    // Losing DOM capture ends the drag even if the button stays down.
    await page.evaluate(() => document.querySelector('canvas').addEventListener('gotpointercapture',
      e => { window.capturedPointer = e.pointerId; }, {once:true}));
    await page.mouse.down(); await page.mouse.move(140,130);
    await page.evaluate(() => document.querySelector('canvas').releasePointerCapture(window.capturedPointer));
    await settled();
    const released = (await page.evaluate(readView)).camera;
    await page.mouse.move(170,180); await page.mouse.up(); await settled();
    assert.deepEqual((await page.evaluate(readView)).camera,released);
    const cdp = await page.context().newCDPSession(page);
    const touch = (type,xs,y) => cdp.send('Input.dispatchTouchEvent',{
      type,touchPoints:xs.map((x,id) => ({x,y,id}))
    });
    // WebKit limits history writes across the viewer and its embedding page.
    // The picture must follow a drag without a URL change for each frame.
    const panStart = await page.evaluate(readView);
    const links = new Set();
    await touch('touchStart',[120],110);
    for (const x of [136,152,168,184]) {
      await touch('touchMove',[x],110);
      links.add(await page.evaluate(() => new Promise(resolve =>
        requestAnimationFrame(() => resolve(location.hash)))));
    }
    const moving = await page.evaluate(readView);
    await touch('touchEnd',[]);
    await settled();
    const start = await page.evaluate(readView);
    assert.notEqual(moving.pixels,panStart.pixels,'The canvas must move before release');
    assert.equal(links.size,1,'A continuous drag must not rewrite the link each frame');
    // At 1x the 480-by-320 viewport spans three units vertically.
    const shift = 64 * 3 / (320 * panStart.camera[2]);
    assert(Math.abs(start.camera[0] - panStart.camera[0] + shift) < 1e-12,
      'The final link must include the full drag of 64 CSS pixels');

    // Each finger gets its own pointermove. The camera published for the frame
    // must include both fingers, even when they cross the footer.
    await page.evaluate(() => {
      let previous;
      window.pinchDispatches = [];
      addEventListener('pointermove', e => {
        if (e.pointerType === 'touch') previous = location.hash;
      }, true);
      addEventListener('pointermove', e => {
        if (e.pointerType === 'touch') pinchDispatches.push(previous !== location.hash);
      });
    });
    await touch('touchStart',[170,310],140);
    await touch('touchMove',[155,325],220);
    await touch('touchMove',[145,335],310);
    await page.waitForFunction(z => Number(new URLSearchParams(location.hash.slice(1))
      .get('view').split(',')[2]) > z, start.camera[2]);
    await touch('touchMove',[170,310],140);
    await touch('touchEnd',[]);
    await settled();
    const dispatches = await page.evaluate(() => window.pinchDispatches);
    assert(dispatches.length >= 2, 'Chrome delivered moves from the two contacts');
    assert(!dispatches.includes(true), 'Each contact must wait for the combined pinch frame');
    assert.deepEqual(await page.evaluate(readView),start,'Reversing the pinch restores the starting view');

    await page.emulateMedia({reducedMotion:'reduce'});
    await page.getByRole('button',{name:'Palette settings'}).press('Enter');
    const phase = page.getByRole('slider',{name:'Phase',exact:true});
    await page.waitForFunction(async () => {
      const b = mandelbrotControls.bounds('phase');
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      return b.w > 0 && b.y === mandelbrotControls.bounds('phase').y;
    });
    const {x,y,w,h} = await page.evaluate(() => mandelbrotControls.bounds('phase'));
    const dial = {id:1,x:x+w/2,y:y+h/2}, outside = {id:2,x:80,y:70};
    const contacts = (type,...touchPoints) => cdp.send('Input.dispatchTouchEvent',{type,touchPoints});
    const initial = await phase.inputValue();
    await contacts('touchStart',dial);
    await contacts('touchStart',dial,outside);
    await contacts('touchMove',dial,{...outside,x:100,y:85});
    assert.equal(await phase.inputValue(),initial,'Second contact must leave the held dial alone');
    await contacts('touchMove',{...dial,y:dial.y-110},{...outside,x:100,y:85});
    await page.waitForFunction(v => document.getElementById('phase').value !== v,initial,{timeout:3000});
    await contacts('touchEnd');
    assert.deepEqual((await page.evaluate(readView)).camera,start.camera,'A second contact cannot start a plot drag');

  } finally { await page.close(); }
}

(async () => {
  const browser = await chromium.launch({channel:'chrome'});
  try {
    for (const ratio of [1,2]) {
      await probe(browser,origin,ratio);
      console.log('Checked launch, footer, pan and wheel at DPR',ratio);
    }
    await footerMotion(browser,origin);
    console.log('Verified eased entry, exit, reversal and reduced motion.');
    await pinch(browser,origin);
    console.log('Checked touch pinch at the default iteration ceiling.');
    await historyLimit(browser,origin);
    console.log('Verified dragging and link recovery after refused history updates.');
  } finally { await browser.close(); }
})().catch(error => {console.error(error);process.exitCode=1;});
