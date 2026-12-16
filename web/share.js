// WebKit limits history writes across the page and its frames. Keep only
// the latest view while blocked, and retry over one ten-second window.
let pending, retry = 0;
export function replaceViewURL(value, changed) {
  const url = new URL(value, pending?.url ?? location.href);
  pending = {url, changed};
  if (!retry) writeViewURL(0);
}

function writeViewURL(attempt) {
  retry = 0;
  const request = pending;
  pending = null;
  if (request.url.href === location.href) return;
  try { history.replaceState(null, '', request.url); }
  catch (error) {
    if (error.name !== 'SecurityError') throw error;
    if (attempt < 4) {
      pending = request;
      retry = setTimeout(() => writeViewURL(attempt + 1), (attempt + 1) * 1000);
    }
    return;
  }
  request.changed?.();
}

// A link opened in this tab supersedes any queued camera update.
window.addEventListener('hashchange', () => {
  clearTimeout(retry);
  retry = 0;
  pending = null;
});

// Use an absolute URL so the copied iframe also works on another site.
export function viewerURL(fragment, fullPage = false, base = import.meta.url) {
  const url = new URL(fullPage ? './' : 'still.html', base);
  if (fullPage) url.search = 'full';
  url.hash = fragment;
  return url.href;
}

export function embedMarkup(fragment, base) {
  const frame = document.createElement('iframe');
  frame.src = viewerURL(fragment, false, base);
  frame.title = 'Mandelbrot viewer';
  frame.width = '640';
  frame.height = '427';
  frame.style.border = '0';
  frame.allow = 'fullscreen; clipboard-write; web-share';
  frame.allowFullscreen = true;
  return frame.outerHTML;
}
