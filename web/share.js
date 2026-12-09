// Use an absolute URL so the copied iframe also works on another site.
export function viewerURL(fragment, fullPage = false) {
  const url = new URL(fullPage ? './' : 'still.html', import.meta.url);
  if (fullPage) url.search = 'full';
  url.hash = fragment;
  return url.href;
}

export function embedMarkup(fragment) {
  const frame = document.createElement('iframe');
  frame.src = viewerURL(fragment);
  frame.title = 'Mandelbrot viewer';
  frame.width = '640';
  frame.height = '427';
  frame.style.border = '0';
  frame.allow = 'fullscreen; clipboard-write; web-share';
  frame.allowFullscreen = true;
  return frame.outerHTML;
}
