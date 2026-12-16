import {appIdentity} from './app-identity.js';
import {viewerURL, embedMarkup} from './share.js';
import defaultPalette from './default-palette.json' with {type: 'json'};
import createFooter from './footer-ui.js';

// Order matches the x2cui action IDs in footer-ui.x. Native inputs supply
// browser accessibility and invoke the viewer's existing navigation handlers.
const names = [null, 'previous', 'next', 'rotation', 'tray', 'fullscreen',
  'depth', 'info', 'copy-link', 'copy-embed', 'author-link', 'x2c-link', 'download-image', 'post-view',
  'stops', 'cycles', 'phase', 'saturation', 'contrast', 'brightness', 'accept-palette', 'reset-palette', 'cancel-palette', 'repo-link', 'reset-view', 'home-link'];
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

export function initialColors() { return initialValues.join(','); }

export async function mountFooter(viewport, setPalette, readRamp, setDepth, viewFragment, zoomView, beginMove, moveView, gpuSnapshot) {
  const byId = id => document.getElementById(id);
  const overlay = byId('controls-overlay'), canvas = viewport.querySelector('canvas');
  const elements = names.map(name => name === 'depth' ? viewport.querySelector('.zoom-slider') : byId(name));
  const wasm = await createFooter({canvas: overlay});
  const app = window.frameElement?.hasAttribute('data-mset-app');
  // Share the ordinary site. Opening the installed app saves the incoming view.
  const shareBase = app ? new URL('../mset/', import.meta.url) : import.meta.url;
  if (app) {
    byId('info').textContent = 'MSet menu';
    byId('help-share').setAttribute('aria-label', 'MSet');
    byId('help-share').querySelector('h2').textContent = 'MSet';
    byId('home-link').href = appIdentity.homepage;
    byId('home-link').hidden = false;
    byId('reset-view').hidden = false;
    byId('reset-view').onclick = () => location.replace(location.pathname);
  }
  if (!wasm._footer_init(Number(!!app))) throw Error('Could not initialize the WebGL 2 controls.');
  const test = new URLSearchParams(location.search).has('test');
  let lastView, paletteKey, popup = 0;
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  let layoutFrames = 0;
  let raf, wakeup, slider, previousTime = performance.now();
  let rect = overlay.getBoundingClientRect(), frames = 0;
  let mouse;
  const paletteNames = ['rotation', 'stops', 'cycles', 'phase', 'saturation', 'contrast', 'brightness'];
  const depth = elements[names.indexOf('depth')];

  function refreshPalette() {
    const settings = paletteSettings(wasm);
    const [seed, angle, stops, saturation, contrast, brightness, index, cycles] = settings;
    setPalette(paletteFields.map(([i]) => settings[i]).join(','));
    const key = [seed, stops, contrast].join('/');
    if (key !== paletteKey) {
      const {colors, positions} = readRamp(stops);
      wasm.HEAPU8.set(colors, Number(wasm._footer_colors()));
      new Float32Array(wasm.HEAPU8.buffer, Number(wasm._footer_positions()), positions.length).set(positions);
      wasm._footer_set_ramp_count(positions.length);
      paletteKey = key;
    }
    byId('previous').disabled = index === 0;
    const dialValues = [angle, stops, cycles, angle, saturation, contrast, brightness];
    paletteNames.forEach((name,i) => { byId(name).value = dialValues[i]; });
  }
  function refresh() {
    const view = [depth.valueAsNumber,
      byId('fullscreen').getAttribute('aria-pressed') === 'true'];
    if (lastView && view.every((value, i) => value === lastView[i])) return;
    lastView = view;
    wasm._footer_set_view(...view);
    schedule();
  }
  // Copy the displayed fractal at its canvas resolution.
  // Encoding synchronously keeps sharing and clipboard writes inside the
  // click, which Safari requires.
  function encode(canvas) {
    const bytes = atob(canvas.toDataURL('image/png').split(',')[1]);
    const data = new Uint8Array(bytes.length);
    for (let i = 0; i < bytes.length; i++) data[i] = bytes.charCodeAt(i);
    const name = 'mandelbrot-' + new Date().toISOString().slice(0, 19).replace(/[T:]/g, '-') + '.png';
    return new File([data], name, {type: 'image/png'});
  }
  function snapshot() {
    const copy = document.createElement('canvas');
    copy.width = canvas.width; copy.height = canvas.height;
    const ctx = copy.getContext('2d');
    const pixels = gpuSnapshot?.();
    if (pixels) return pixels.then(image => {
      copy.width = image.width;
      copy.height = image.height;
      ctx.putImageData(image, 0, 0);
      return encode(copy);
    });
    ctx.drawImage(canvas, 0, 0);
    return encode(copy);
  }
  function sendDownload(file) {
    const link = document.createElement('a');
    link.href = URL.createObjectURL(file);
    link.download = file.name;
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
  }
  function snapshotError(error) {
    document.getElementById('viewer-error').textContent = error.message;
  }
  function downloadImage() {
    const file = snapshot();
    if (file instanceof File) sendDownload(file);
    else file.then(sendDownload).catch(snapshotError);
  }
  // Phones and tablets share the image and link through the system share
  // sheet. Desktop share sheets do not offer X, so copy the image and open
  // X's compose window, where the person pastes it.
  const postText = 'A corner of the Mandelbrot set I found. Make your own:';
  function postView() {
    const file = snapshot(), link = viewerURL(viewFragment(), true, shareBase);
    if (matchMedia('(pointer: coarse)').matches && navigator.canShare) {
      const share = image => {
        if (navigator.canShare({files: [image]}))
          navigator.share({files: [image], text: postText + ' ' + link}).catch(() => {});
        else postDesktop(image, link);
      };
      if (file instanceof File) share(file);
      else file.then(share).catch(snapshotError);
    } else postDesktop(file, link);
  }
  function postDesktop(file, link) {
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
  function emit(element, type) { element.dispatchEvent(new Event(type, {bubbles:true})); }
  function actions(bits) {
    if (wasm._footer_palette_changed(bits)) {refreshPalette(); schedule();}
    for (let id=1;id<names.length;id++) {
      if (!(bits & (1 << id))) continue;
      const el = elements[id], name = names[id];
      if (name === 'depth') {
        const previous = el.value;
        el.value = wasm._footer_depth();
        const position = el.valueAsNumber;
        if (el.value !== previous) {
          emit(el,'input');
          if (wasm._footer_held()) slider = el;
          else emit(el,'change');
        }
        setDepth(position);
      } else el.click();
    }
  }
  function seek() {
    wasm._footer_seek(depth.valueAsNumber);
    actions(wasm._footer_events());
  }
  depth.addEventListener('input',seek);
  function showPopupState(value) {
    popup = value;
    byId('knobs').hidden = !(value & 2);
    byId('help-share').hidden = !(value & 1);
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
    const next = wasm._footer_frame(rect.width,rect.height,ratio,Math.min(.1,(now-previousTime)/1000),
      now/1000,Number(reducedMotion.matches));
    previousTime = now; frames++;
    if (next === 0) schedule();
    else if (next > 0) wakeup = setTimeout(schedule, next * 1000);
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
  // Match the CanvasGesture routing results and CUI cursor constants.
  const route = {none:0, plot:1, footer:2, reveal:3, leave:4, redraw:5};
  const cursors = ['default','pointer','text','ew-resize','ns-resize'];
  function updateCursor() {
    const cursor = cursors[wasm._viewer_cursor(mouse.x,mouse.y,rect.height)] ?? 'crosshair';
    if (cursor !== viewport.style.getPropertyValue('--viewer-cursor'))
      viewport.style.setProperty('--viewer-cursor',cursor);
  }
  function reveal() { if (wasm._footer_reveal()) {draw(); schedule();} }
  const modifiers = e => Number(e.shiftKey) + 2*Number(e.ctrlKey) + 4*Number(e.altKey) + 8*Number(e.metaKey);
  function consume(e) { e.preventDefault(); e.stopImmediatePropagation(); }
  const phases = {pointerdown:0, pointermove:1, pointerup:2, pointercancel:3, lostpointercapture:3, pointerleave:4};
  function handlePointer(e) {
    // HTML buttons and ranges keep their native focus and activation.
    if (e.target !== canvas && e.target !== overlay && e.target !== viewport) return;
    const phase = phases[e.type];
    if (phase === 0 && e.button !== 0) return;
    rect = overlay.getBoundingClientRect();
    const x = e.clientX-rect.left, y = e.clientY-rect.top, isMouse = e.pointerType === 'mouse';
    const target = wasm._viewer_pointer(phase,e.pointerId,x,y,canvas.width,canvas.height,
      isMouse,e.isPrimary,!!e.buttons,modifiers(e),performance.now()/1000);
    if (phase === 4) {
      mouse = undefined;
      viewport.style.removeProperty('--viewer-cursor');
    } else if (isMouse && phase < 3) {
      mouse = {x,y};
      updateCursor();
    }
    if (target === route.none) return;
    if (target === route.redraw || target === route.leave) {schedule(); return;}
    if (phase === 0) {
      const owner = target === route.plot ? canvas : overlay;
      if (target === route.footer) overlay.focus({preventScroll:true});
      owner.setPointerCapture(e.pointerId);
    }
    if (target === route.plot) {
      if (phase === 1) moveView(...new Float64Array(wasm.HEAPU8.buffer,Number(wasm._plot_move()),5));
      else {
        const contacts = wasm._plot_contacts();
        if (contacts) beginMove(contacts);
        if (phase === 0 && popup) {draw(); schedule();}
      }
      e.preventDefault();
      return;
    }
    consume(e);
    if (target === route.footer || target === route.reveal) draw();
    if (phase >= 2 && slider) {emit(slider,'change'); slider=undefined;}
  }
  for (const type of Object.keys(phases)) {
    viewport.addEventListener(type,handlePointer,type !== 'pointerleave');
  }
  window.addEventListener('blur', () => {
    wasm._viewer_blur();
    if (slider) {emit(slider,'change'); slider=undefined;}
    schedule();
  });
  viewport.addEventListener('wheel', e => {
    const r=overlay.getBoundingClientRect(), x=e.clientX-r.left, y=e.clientY-r.top;
    e.preventDefault();
    const command = wasm._footer_wheel(x,y,e.deltaX,e.deltaY,e.deltaMode,modifiers(e),canvas.width,canvas.height);
    if (command) {
      const [px,py,octaves] = new Float64Array(wasm.HEAPU8.buffer, Number(command), 3);
      zoomView(px,py,octaves);
    } else {
      e.stopImmediatePropagation();
      draw();
    }
  }, {capture:true,passive:false});
  for (const type of ['keydown','keyup']) viewport.addEventListener(type,e => {
    if (e.key === 'Escape' ? !popup : e.target !== overlay) return;
    const key=keys.indexOf(e.key);
    if (key<=0 || e.key==='Tab') return;
    consume(e);
    wasm._footer_key(key,Number(type==='keydown'),modifiers(e));
    draw();
  },true);
  overlay.addEventListener('blur',()=>{wasm._footer_focus(0); schedule();});
  overlay.addEventListener('focus',()=>wasm._footer_focus(1));
  document.addEventListener('pointerdown',e=>{
    if (popup && !viewport.contains(e.target)) {wasm._footer_dismiss(); draw(); schedule();}
  },true);
  for (const name of ['previous','next','tray','info','accept-palette','reset-palette','cancel-palette']) {
    byId(name).addEventListener('click', () => {
      wasm._footer_adjust(names.indexOf(name),0); draw(); schedule();
    });
  }
  for (const name of paletteNames) byId(name).addEventListener('input', () => {
    wasm._footer_adjust(names.indexOf(name),byId(name).valueAsNumber); draw();
  });
  const rotation = byId('rotation'), rampId = names.indexOf('rotation');
  rotation.addEventListener('keydown', e => {
    if (!wasm._footer_ramp_key(keys.indexOf(e.key))) return;
    e.preventDefault();
    draw();
  });
  byId('download-image').addEventListener('click', downloadImage);
  byId('post-view').addEventListener('click', postView);
  for (const name of ['copy-link','copy-embed'])
    byId(name).addEventListener('click', () => {
      const fragment = viewFragment();
      const text = name === 'copy-link' ? viewerURL(fragment, true, shareBase) : embedMarkup(fragment, shareBase);
      navigator.clipboard?.writeText(text).catch(() => {});
    });
  const accessible = viewport.querySelector('.accessible');
  accessible.addEventListener('focusin',event => {
    wasm._footer_mirror_focus(elements.indexOf(event.target));
    wasm._footer_keyboard(true,performance.now()/1000); draw(); schedule();
  });
  accessible.addEventListener('focusout',event => {
    if (accessible.contains(event.relatedTarget)) return;
    wasm._footer_mirror_focus(0);
    wasm._footer_keyboard(false,performance.now()/1000); schedule();
  });
  reducedMotion.addEventListener('change',schedule);
  new ResizeObserver(()=>{rect=overlay.getBoundingClientRect(); draw(); schedule();}).observe(overlay);
  const settings = paletteSettings(wasm);
  paletteFields.forEach(([i], n) => { settings[i] = initialValues[n]; });
  refreshPalette(); refresh(); draw(); schedule();
  if (test) window.mandelbrotControls = {
    bounds: name => bounds(names.indexOf(name)), reveal, frames: () => frames,
    rotate: degrees => {wasm._footer_adjust(rampId,degrees); draw();},
  };
  return {refresh, cancelGesture: wasm._plot_cancel};
}
