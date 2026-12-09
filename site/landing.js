import {embedMarkup, viewerURL} from './share.js';

const frame = document.getElementById('viewer');
const openView = document.getElementById('open-view');
const status = document.getElementById('status');
const back = document.getElementById('back-view');
let fragment = location.hash.startsWith('#view=') ? location.hash : '';
let expanded = new URLSearchParams(location.search).has('full');
document.documentElement.classList.toggle('full-view', expanded);
openView.href = viewerURL(fragment, true);

function currentView() {
  return frame.contentWindow.location.hash || fragment;
}

function setMode(full) {
  expanded = full;
  fragment = currentView();
  document.documentElement.classList.toggle('full-view', full);
  const url = new URL(location.href);
  url.search = full ? 'full' : '';
  url.hash = fragment;
  history.replaceState(null, '', url);
  if (full) back.focus({preventScroll:true});
  else {
    if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
    document.getElementById('guide-title').focus();
  }
}

function escape(event) {
  if (expanded && event.key === 'Escape' && !event.defaultPrevented && !event.repeat) {
    event.preventDefault();
    setMode(false);
  }
}
document.addEventListener('keydown', escape);
// Keyboard events stay inside an iframe. Listen after the viewer's popup handlers.
frame.addEventListener('load', () => frame.contentDocument.addEventListener('keydown', escape));
frame.src = viewerURL(fragment);
window.addEventListener('hashchange', event => {
  const hash = new URL(event.newURL).hash;
  if (hash.startsWith('#view=') && hash !== currentView()) {
    // A different shared link in this tab starts a new viewer session.
    // Replacing iframe.src with another fragment can leave its old workers running.
    history.replaceState(null, '', event.newURL);
    location.reload();
  }
});
window.addEventListener('message', event => {
  if (event.source !== frame.contentWindow || event.origin !== location.origin ||
      typeof event.data?.view !== 'string' || !event.data.view.startsWith('#view=')) return;
  fragment = currentView();
  openView.href = viewerURL(fragment, true);
  if (expanded || location.hash.startsWith('#view=')) history.replaceState(null, '', fragment);
});
openView.addEventListener('click', event => {
  if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  setMode(true);
});
back.addEventListener('click', () => setMode(false));
document.getElementById('embed').addEventListener('click', async () => {
  // Read at click time as a wheel update can precede delivery of its message.
  const markup = embedMarkup(currentView());
  try {
    await navigator.clipboard.writeText(markup);
    document.getElementById('copy-fallback').hidden = true;
    status.textContent = 'Embed code copied.';
  } catch {
    const input = document.getElementById('markup');
    document.getElementById('copy-fallback').hidden = false;
    input.value = markup;
    input.select();
    status.textContent = 'Select and copy the embed code.';
  }
});
