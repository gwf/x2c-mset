import defaultPalette from './default-palette.json' with {type: 'json'};
import createFooter from './footer-ui.js';
import {paletteWithStops} from './palettes.js';

// Order matches the x2cui action IDs in footer-ui.x. Native inputs supply
// browser accessibility and invoke the viewer's existing navigation handlers.
const names = [null, 'home', 'previous', 'next', 'rotation', 'tray', 'fullscreen',
  'depth', 'info', 'copy-link', 'copy-embed', 'author-link', 'x2c-link', 'download-image', 'post-view',
  'stops', 'cycles', 'phase', 'saturation', 'contrast', 'brightness', 'accept-palette', 'reset-palette', 'cancel-palette'];
// A shared link stores the palette as seed,rotation,stops,cycles,saturation,
// contrast,brightness. Read it before the viewer rewrites the hash.
const paletteFields = [[0, 0, 0xffffffff], [1, 0, 359], [2, 2, 24], [7, 1, 10],
  [3, 0, 200], [4, 0, 200], [5, 0, 200]];
const sharedPalette = (() => {
  const values = new URLSearchParams(location.hash.slice(1)).get('palette')?.split(',');
  if (values?.length !== paletteFields.length || !values.every(v => /^\d+$/.test(v))) return;
  const numbers = values.map(Number);
  return numbers.every((v,i) => v >= paletteFields[i][1] && v <= paletteFields[i][2]) ? numbers : undefined;
})();
const keys = ['', 'Tab', 'Enter', 'Escape', 'Backspace', 'Delete', ' ', 'ArrowLeft',
  'ArrowRight', 'ArrowUp', 'ArrowDown', 'Home', 'End', 'PageUp', 'PageDown'];

function paletteSettings(wasm) {
  return new Uint32Array(wasm.HEAPU8.buffer, Number(wasm._mandelbrot_footer_state()), 8);
}

const initialValues = sharedPalette ?? [defaultPalette.seed, defaultPalette.rotation, defaultPalette.stops,
  defaultPalette.cycles, defaultPalette.saturation, defaultPalette.contrast, defaultPalette.brightness];

function renderPalette(values, canvas) {
  const [seed, angle, stops, cycles, saturation, contrast, brightness] = values;
  canvas.style.filter = saturation === 100 && brightness === 100 ? 'none'
    : 'saturate(' + saturation + '%) brightness(' + brightness + '%)';
  return {seed, stops, cycles, contrast, phase: (360 - angle) % 360};
}

export function initialColors(canvas) {
  return {palette: renderPalette(initialValues, canvas), fragment: initialValues.join(',')};
}

export async function mountFooter(viewport, setPalette, viewFragment, pageName = 'still.html') {
  const byId = id => document.getElementById(id);
  const overlay = byId('controls-overlay'), canvas = viewport.querySelector('canvas');
  const elements = names.map(name => name === 'depth' ? viewport.querySelector('.zoom-slider') : byId(name));
  const wasm = await createFooter({canvas: overlay});
  if (!wasm._footer_init()) throw Error('Could not initialize the WebGL 2 controls.');
  const test = new URLSearchParams(location.search).has('test');
  let lastView, paletteKey, expanded = false, popup = 0;
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  let revealPhase = 0, revealTarget = false;
  let layoutFrames = 0;
  let raf, wakeup, hideTimer, pointer, revealPointer, slider, hovering, previousTime = performance.now();
  let rect = overlay.getBoundingClientRect(), frames = 0;
  let mouse, drag, wheelDial, wheelSteps = 0;
  const paletteNames = ['rotation', 'stops', 'cycles', 'phase', 'saturation', 'contrast', 'brightness'];
  const depth = elements[names.indexOf('depth')];

  function refreshPalette() {
    const settings = paletteSettings(wasm);
    const [seed, angle, stops, saturation, contrast, brightness, index, cycles] = settings;
    const key = [seed, stops, contrast].join('/');
    if (key !== paletteKey) {
      const {colors, positions} = paletteWithStops(seed, stops, contrast);
      wasm.HEAPU8.set(colors, Number(wasm._footer_colors()));
      new Float32Array(wasm.HEAPU8.buffer, Number(wasm._footer_positions()), positions.length).set(positions);
      wasm._footer_set_ramp_count(positions.length);
      paletteKey = key;
    }
    byId('previous').disabled = index === 0;
    const dialValues = [angle, stops, cycles, angle, saturation, contrast, brightness];
    paletteNames.forEach((name,i) => { byId(name).value = dialValues[i]; });
    const values = paletteFields.map(([i]) => settings[i]);
    setPalette(renderPalette(values, canvas), values.join(','));
  }
  function refresh() {
    const view = [depth.valueAsNumber,
      byId('fullscreen').getAttribute('aria-pressed') === 'true',
      byId('home').getAttribute('aria-label') === 'Fly back to deepest view'];
    if (lastView && view.every((value, i) => value === lastView[i])) return;
    lastView = view;
    wasm._footer_set_view(...view);
    schedule();
  }
  // Both share forms carry the current view and palette. A link opens the
  // full-page viewer. Any page that frames still.html shows it in embedded mode.
  function shareText(name) {
    const hash = viewFragment();
    const page = new URL(pageName, location.href);
    page.search += (page.search ? '&' : '?') + 'page';
    page.hash = hash;
    if (name === 'copy-link') return page.href;
    const frame = new URL(pageName, page);
    frame.hash = page.hash;
    return '<iframe src="' + frame.href + '" title="Mandelbrot viewer" width="640" height="427"' +
      ' style="border:0" allow="fullscreen; clipboard-write; web-share" allowfullscreen></iframe>';
  }
  // A PNG of the visible image at its canvas resolution. Saturation and
  // brightness are a CSS filter on the canvas, so apply them to the copy.
  // Encoding synchronously keeps sharing and clipboard writes inside the
  // click, which Safari requires.
  function snapshot() {
    const copy = document.createElement('canvas');
    copy.width = canvas.width; copy.height = canvas.height;
    const ctx = copy.getContext('2d');
    ctx.filter = canvas.style.filter || 'none';
    ctx.drawImage(canvas, 0, 0);
    const bytes = atob(copy.toDataURL('image/png').split(',')[1]);
    const data = new Uint8Array(bytes.length);
    for (let i = 0; i < bytes.length; i++) data[i] = bytes.charCodeAt(i);
    const name = 'mandelbrot-' + new Date().toISOString().slice(0, 19).replace(/[T:]/g, '-') + '.png';
    return new File([data], name, {type: 'image/png'});
  }
  function downloadImage() {
    const file = snapshot(), link = document.createElement('a');
    link.href = URL.createObjectURL(file);
    link.download = file.name;
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
  }
  // Phones and tablets share the image and link through the system share
  // sheet. Desktop share sheets do not offer X, so copy the image and open
  // X's compose window, where the person pastes it.
  const postText = 'A corner of the Mandelbrot set I found. Make your own:';
  function postView() {
    const file = snapshot(), link = shareText('copy-link');
    if (matchMedia('(pointer: coarse)').matches && navigator.canShare?.({files: [file]})) {
      navigator.share({files: [file], text: postText + ' ' + link}).catch(() => {});
      return;
    }
    let copied = false;
    try {
      navigator.clipboard.write([new ClipboardItem({'image/png': file})]).catch(() => {
        wasm._footer_post_notice(2); schedule();
      });
      copied = true;
    } catch {}
    wasm._footer_post_notice(copied ? 1 : 2); schedule();
    const intent = new URL('https://x.com/intent/tweet');
    intent.searchParams.set('text', postText);
    intent.searchParams.set('url', link);
    window.open(intent.href, '_blank', 'noopener');
  }
  function step(direction) {
    if (popup & 2) {
      wasm._footer_adjust(names.indexOf('cancel-palette'),0);
      draw();
    }
    wasm._mandelbrot_footer_step(direction, crypto.getRandomValues(new Uint32Array(1))[0]);
    refreshPalette();
    schedule();
  }
  function emit(element, type) { element.dispatchEvent(new Event(type, {bubbles:true})); }
  function actions(bits) {
    for (let id=1;id<names.length;id++) {
      if (!(bits & (1 << id))) continue;
      const el = elements[id], name = names[id];
      if (name === 'previous' || name === 'next') step(name === 'previous' ? -1 : 1);
      else if (paletteNames.includes(name) || name === 'reset-palette') {refreshPalette(); schedule();}
      else if (name === 'depth') {
        // CUI can normalize a float to its step on a layout-only frame.
        // A seek must originate from a change to the browser control value.
        const previous = el.value;
        el.value = wasm._footer_depth();
        if (el.value === previous) continue;
        emit(el,'input');
        if (pointer !== undefined) slider = el;
        else emit(el,'change');
      } else el.click();
    }
  }
  function showPopupState(value) {
    popup = value;
    byId('knobs').hidden = !(value & 2);
    byId('about').hidden = !(value & 1);
    for (const [name,bit] of [['tray',2],['info',1]])
      byId(name).setAttribute('aria-expanded', !!(value & bit));
  }
  function schedule() { if (!raf) raf = requestAnimationFrame(draw); }
  function draw() {
    cancelAnimationFrame(raf); raf = 0;
    clearTimeout(wakeup);
    const now = performance.now(), ratio = devicePixelRatio;
    const w = Math.max(1,Math.round(rect.width*ratio)), h = Math.max(1,Math.round(rect.height*ratio));
    if (overlay.width !== w || overlay.height !== h) {overlay.width = w; overlay.height = h;}
    const openFooter = expanded || !!(popup & 2);
    const target = Number(openFooter);
    const moving = revealPhase !== target;
    // Traverse the same curve backwards when the pointer leaves. Reversing
    // a transition partway keeps the row at its current position.
    const elapsed = openFooter === revealTarget ? now - previousTime : 0;
    revealTarget = openFooter;
    if (reducedMotion.matches) revealPhase = target;
    else if (openFooter) revealPhase = Math.min(1,revealPhase + elapsed / 180);
    else revealPhase = Math.max(0,revealPhase - elapsed / 140);
    const reveal = 1 - (1 - revealPhase) ** 3;
    const next = wasm._footer_frame(rect.width,rect.height,ratio,Math.min(.1,(now-previousTime)/1000),
      reveal,Number(reducedMotion.matches));
    // CUI exposes hit rectangles from the last completed layout.
    if (moving) schedule();
    previousTime = now; frames++;
    if (next >= 0) wakeup = setTimeout(schedule, next * 1000);
    const open = wasm._footer_popup();
    if (open !== popup) {
      showPopupState(open);
      // Popover placement uses the measured contents of the preceding frame.
      // Allow the anchor, then the child hit boxes, to acquire their final bounds.
      layoutFrames = 3;
    }
    if (layoutFrames > 0) { layoutFrames--; schedule(); }
    actions(wasm._footer_events());
    if (mouse) updateCursor();
  }
  function bounds(id) {
    const values = new Float32Array(wasm.HEAPU8.buffer, Number(wasm._footer_bounds()) + 16*id, 4);
    const [x,y,w,h] = values;
    return {x,y,w,h};
  }
  function controlAt(x,y) {
    for (let i=1;i<elements.length;i++) {
      const b = bounds(i);
      if (b.w && x >= b.x && x < b.x+b.w && y >= b.y && y < b.y+b.h) return names[i];
    }
  }
  function isDial(name) {return name && name !== 'rotation' && paletteNames.includes(name);}
  function updateCursor() {
    const {x,y} = mouse;
    const name = drag?.name ?? controlAt(x,y);
    let cursor = 'crosshair';
    if (isDial(name)) cursor = drag ? 'grabbing' : 'grab';
    else if (name === 'rotation' || name === 'depth') cursor = 'ew-resize';
    else if (name) cursor = byId(name)?.disabled ? 'default' : 'pointer';
    else if (y >= rect.height-(expanded ? 56 : 22) || (popup && wasm._footer_over_panel(x,y))) cursor = 'default';
    if (cursor !== viewport.style.getPropertyValue('--viewer-cursor'))
      viewport.style.setProperty('--viewer-cursor',cursor);
  }
  function reveal() {
    clearTimeout(hideTimer); hideTimer = 0;
    if (!expanded) {expanded = true; draw(); schedule();}
  }
  function hide(delay) {
    if (!expanded || hideTimer || viewport.querySelector('.accessible').contains(document.activeElement)) return;
    hideTimer = setTimeout(() => {hideTimer=0; expanded=false; schedule();}, delay);
  }
  function consume(e) { e.preventDefault(); e.stopImmediatePropagation(); }
  function handlePointer(e) {
    if (!e.isPrimary || (e.type==='pointerdown' && e.button!==0)) return;
    // A drag that started on the fractal belongs to its existing gesture handler.
    if (pointer === undefined && e.buttons && e.type !== 'pointerdown') return;
    if (pointer === undefined && (e.type==='pointerup' || e.type==='pointercancel')) return;
    rect = overlay.getBoundingClientRect();
    const x=e.clientX-rect.left, y=e.clientY-rect.top;
    if (e.pointerType === 'mouse') {mouse = {x,y}; updateCursor();}
    const down=e.type==='pointerdown', move=e.type==='pointermove';
    const zone=y >= rect.height-(expanded ? 64 : 24);
    if (down && zone && !expanded && e.pointerType !== 'mouse') {
      // The row moves into the original touch location. This first tap
      // reveals it without activating a button that was hidden on contact.
      reveal();
      revealPointer = pointer = e.pointerId;
      overlay.setPointerCapture(pointer);
    }
    if (e.pointerId === revealPointer) {
      consume(e);
      if (!down && !move) { revealPointer = pointer = undefined; hide(2200); }
      return;
    }
    if (zone && (down || (move && e.pointerType==='mouse'))) reveal();
    else if (move && !e.buttons) hide(250);
    const name = controlAt(x,y);
    const over = zone || name || (popup && wasm._footer_over_panel(x,y)) ||
      (move && wasm._footer_over_info(x,y));
    const probeOutside = down && popup && !over;
    if (down && (popup & 2) && !name && !wasm._footer_over_panel(x,y)) {
      byId('accept-palette').click();
      if (!zone) return;
    } else if (probeOutside) {
      // CUI dismisses an open card on an outside press. Let that same
      // press start a pan when it landed on the fractal.
      wasm._footer_pointer(x,y,1); draw();
      if (!popup) { wasm._footer_pointer(x,y,0); draw(); return; }
    }
    if (pointer !== e.pointerId && !over && !popup) {
      if (hovering) {hovering=false; wasm._footer_leave(); schedule();}
      return;
    }
    if (!move && !down && pointer !== e.pointerId) return;
    consume(e); hovering=true;
    if (down) {
      pointer=e.pointerId;
      drag = {name,x,y};
      overlay.focus({preventScroll:true});
      overlay.setPointerCapture(pointer);
    }
    if (!probeOutside) {
      const cancelled = e.type === 'pointercancel';
      // The stock knob consumes vertical displacement. Project both axes
      // onto that displacement while the knob owns the pointer.
      const inputY = move && isDial(drag?.name) ? y - (x-drag.x) : y;
      wasm._footer_pointer(cancelled ? -1 : x,cancelled ? -1 : inputY,move ? -1 : Number(down));
      draw();
    }
    if (!move && !down) {
      pointer=undefined; drag=undefined;
      if (mouse) updateCursor();
      if (slider) {emit(slider,'change'); slider=undefined;}
      if (e.pointerType !== 'mouse') hide(2200);
    }
  }
  for (const type of ['pointerdown','pointermove','pointerup','pointercancel'])
    viewport.addEventListener(type,handlePointer,true);
  viewport.addEventListener('pointerleave', () => {
    if (pointer === undefined) {
      mouse = undefined;
      viewport.style.removeProperty('--viewer-cursor');
      wasm._footer_leave();
      hide(250);
      if (hovering) schedule();
      hovering=false;
    }
  });
  viewport.addEventListener('wheel', e => {
    const r=overlay.getBoundingClientRect(), x=e.clientX-r.left, y=e.clientY-r.top;
    const name = controlAt(x,y);
    if (name !== wheelDial) {wheelDial=name; wheelSteps=0;}
    if (!name && !(popup && wasm._footer_over_panel(x,y))) return;
    // CUI scrolls 44 logical pixels per wheel unit.
    const unit = e.deltaMode === WheelEvent.DOM_DELTA_LINE ? 16 :
      e.deltaMode === WheelEvent.DOM_DELTA_PAGE ? r.height : 1;
    consume(e);
    if (isDial(name)) {
      wheelSteps -= (e.deltaY || -e.deltaX) * unit / 44;
      const steps = Math.trunc(wheelSteps);
      if (steps) {
        const input = byId(name);
        const value = Math.max(+input.min,Math.min(+input.max,input.valueAsNumber + steps));
        wasm._footer_adjust(names.indexOf(name),value);
        wheelSteps -= steps;
        draw();
      }
      return;
    }
    wasm._footer_pointer(x,y,-1);
    wasm._footer_scroll(-e.deltaX*unit/44,-e.deltaY*unit/44);
    draw();
  }, {capture:true,passive:false});
  for (const type of ['keydown','keyup']) viewport.addEventListener(type,e => {
    if (e.target !== overlay && !(popup && e.key==='Escape')) return;
    const key=keys.indexOf(e.key);
    if (key<=0 || e.key==='Tab') return;
    consume(e);
    wasm._footer_key(key,Number(type==='keydown'),Number(e.shiftKey)+2*Number(e.ctrlKey)+4*Number(e.altKey));
    draw();
  },true);
  overlay.addEventListener('blur',()=>{wasm._footer_focus(0); schedule();});
  overlay.addEventListener('focus',()=>wasm._footer_focus(1));
  document.addEventListener('pointerdown',e=>{
    if (popup && !viewport.contains(e.target)) {
      if (popup & 2) byId('accept-palette').click();
      else { wasm._footer_key(3,1,0); draw(); wasm._footer_key(3,0,0); draw(); }
    }
  },true);
  for (const name of ['previous','next','tray','info','accept-palette','reset-palette','cancel-palette']) {
    byId(name).addEventListener('click', () => {
      if (name === 'previous' || name === 'next') step(name === 'previous' ? -1 : 1);
      else {wasm._footer_adjust(names.indexOf(name),0); draw(); schedule();}
    });
  }
  for (const name of paletteNames) byId(name).addEventListener('input', () => {
    wasm._footer_adjust(names.indexOf(name),byId(name).valueAsNumber); draw();
  });
  const rotation = byId('rotation'), rampId = names.indexOf('rotation');
  rotation.addEventListener('keydown', e => {
    if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
    e.preventDefault();
    wasm._footer_adjust(rampId,rotation.valueAsNumber + (e.key === 'ArrowLeft' ? -5 : 5)); draw();
  });
  byId('download-image').addEventListener('click', downloadImage);
  byId('post-view').addEventListener('click', postView);
  for (const name of ['copy-link','copy-embed'])
    byId(name).addEventListener('click', () => navigator.clipboard?.writeText(shareText(name)).catch(() => {}));
  const accessible = viewport.querySelector('.accessible');
  accessible.addEventListener('focusin',event => {
    wasm._footer_mirror_focus(elements.indexOf(event.target)); reveal(); schedule();
  });
  accessible.addEventListener('focusout',event => {
    if (accessible.contains(event.relatedTarget)) return;
    wasm._footer_mirror_focus(0); hide(250); schedule();
  });
  reducedMotion.addEventListener('change',schedule);
  new ResizeObserver(()=>{rect=overlay.getBoundingClientRect(); draw(); schedule();}).observe(overlay);
  const settings = paletteSettings(wasm);
  paletteFields.forEach(([i], n) => { settings[i] = initialValues[n]; });
  refreshPalette(); refresh(); draw(); schedule();
  if (test) window.mandelbrotControls = {
    bounds: name => bounds(names.indexOf(name)), reveal, frames: () => frames,
    rotate: degrees => {wasm._footer_adjust(rampId,degrees); draw();}, home: () => byId('home').click(),
  };
  return {refresh};
}
