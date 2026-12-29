window.__lrSetArtworkFill = fill => {
  window.__lrArtworkFill = fill;
  const body = document.body;
  if (!body?.hasAttribute('data-lr-art')) return;
  body.style.setProperty('--lr-art-fit', fill ? 'cover' : 'contain');
  const svg = body.querySelector('svg[data-lr-frame]');
  if (svg) svg.setAttribute('preserveAspectRatio', fill ? 'xMidYMid slice' : 'xMidYMid meet');
};
window.__lrArtworkFill = __LR_FILL__;
function notifyArtworkState(active) {
  try {
    window.webkit?.messageHandlers?.localReaderBridge?.postMessage({
      type: 'artworkState',
      active: Boolean(active)
    });
  } catch (_) {}
}
(function layoutArtwork() {
  const body = document.body;
  const specified = document.querySelector('meta[name="lr-page"]');
  const isBlank = s => !s || !s.replace(/[\s\u00a0\u200b-\u200d\ufeff\u3000]+/g, '');
  const analyzer = window.__lrPageAnalyzer;
  if (!analyzer || !body || body.hasAttribute('data-lr-art')) return;
  const writingMode = getComputedStyle(body).writingMode;
  if (writingMode !== 'horizontal-tb' && writingMode !== 'vertical-rl') return;
  if (document.readyState !== 'complete' &&
      Array.from(document.querySelectorAll('link[rel~="stylesheet" i]')).some(l => !l.sheet && !l.disabled)) {
    window.addEventListener('load', layoutArtwork, { once:true });
    return;
  }
  // Stop as soon as two visible images rule out standalone artwork.
  const images = [];
  for (const el of body.querySelectorAll('img,svg')) {
    if (!analyzer.displayed(el)) continue;
    images.push(el);
    if (images.length > 1) return;
  }
  const art = images[0];
  const background = getComputedStyle(body).backgroundImage;
  let candidate, bgHost;
  if (!art) {
    candidate = analyzer.standaloneBackground(body);
    if (!candidate) {
      if (document.readyState !== 'complete' && isBlank(body.innerText)) {
        window.addEventListener('load', layoutArtwork, { once:true });
      }
      return;
    }
    bgHost = candidate.host === body ? null : candidate.host;
  } else {
    if (body.querySelector('video,audio,canvas,object,iframe,math,nav,form,script') ||
        analyzer.hasTextOutsideArtwork(body)) return;
    if (background !== 'none') return;
    if (body.querySelector('table,hr')) return;
    if (art.localName === 'svg') {
      const svgChildren = Array.from(art.children);
      const svgImages = svgChildren.filter(el => el.localName === 'image');
      const allowedSvg = new Set(['title', 'desc', 'defs', 'metadata']);
      if (svgImages.length !== 1 ||
          svgChildren.some(el => el.localName !== 'image' && !allowedSvg.has(el.localName))) return;
    }
    for (let node = art; node !== body; node = node.parentElement) {
      if (node.parentElement.children.length !== 1 &&
          Array.from(node.parentElement.children).some(s => s !== node && analyzer.displayed(s))) return;
      if (!node.matches('img,svg,div,p,figure,a,span,section,main,center,picture,article')) return;
    }
    if (!specified && art.localName === 'img' && art.complete &&
        Math.max(art.naturalWidth, art.naturalHeight) < 300) return;
  }

  const style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
  style.textContent = [
    ':root[style] body[data-lr-art], :root body[data-lr-art],',
    ':root body[data-lr-art] [data-lr-frame] {',
    ' display:block !important; position:static !important; float:none !important;',
    ' box-sizing:border-box !important; margin:0 !important; padding:0 !important;',
    ' width:100vw !important; max-width:none !important; height:100vh !important;',
    ' max-height:100vh !important; min-height:0 !important; border:0 !important;',
    ' line-height:0 !important; text-indent:0 !important; object-fit:var(--lr-art-fit,contain) !important; object-position:center !important;',
    ' background-attachment:scroll !important; background-repeat:no-repeat !important;',
    ' background-position:center !important; background-size:var(--lr-art-fit,contain) !important;',
    ' break-inside:avoid !important; -webkit-column-break-inside:avoid !important;',
    ' mix-blend-mode:normal !important;',
    '}',
    'body[data-lr-art="background"] > :not([data-lr-frame]) { display:none !important; }',
    'body[data-lr-art="background"] { min-width:100vw !important; min-height:100vh !important;',
    ' background-attachment:scroll !important; background-size:var(--lr-art-fit,contain) !important;',
    ' background-repeat:no-repeat !important; background-position:center !important; }'
  ].join('\n');
  if (!art) {
    const makePlate = () => {
      const plate = document.createElementNS('http://www.w3.org/1999/xhtml', 'img');
      plate.alt = '';
      // Preserve tap-to-turn on what used to be a background.
      plate.style.setProperty('pointer-events', 'none', 'important');
      plate.setAttribute('data-lr-frame', '');
      plate.style.setProperty('mix-blend-mode', 'normal', 'important');
      return plate;
    };
    if (!bgHost) {
      document.head.appendChild(style);
      body.setAttribute('data-lr-art', 'background');
      window.__lrStyleEngine?.clear?.();
      notifyArtworkState(true);
      window.__lrSetArtworkFill(window.__lrArtworkFill);
      // Paint a real image in the column. Keep the CSS fallback until it loads.
      // Computed URLs already resolve relative to the external stylesheet.
      let url;
      try { url = new URL(candidate.url, document.baseURI); } catch (_) { return; }
      if (url.protocol !== 'data:' &&
          (url.protocol !== location.protocol || url.host !== location.host)) return;
      const plate = makePlate();
      plate.onload = () => {
        if (!plate.naturalWidth) return;
        body.style.setProperty('background-image', 'none', 'important');
        body.appendChild(plate);
      };
      plate.src = url.href;
      return;
    }
    // 单子元素承载整页背景图：确认图片尺寸达标后才接管，避免误伤小装饰。
    let url;
    try { url = new URL(candidate.url, document.baseURI); } catch (_) { return; }
    if (url.protocol !== 'data:' &&
        (url.protocol !== location.protocol || url.host !== location.host)) return;
    const plate = makePlate();
    plate.onload = () => {
      if (!plate.naturalWidth || !bgHost.isConnected || body.hasAttribute('data-lr-art') ||
          !isBlank(body.innerText)) return;
      // Recheck after decoding: newly visible links, captions or a changed
      // publisher background must not disappear under a stale classification.
      const current = analyzer.standaloneBackground(body);
      if (!current || current.host !== bgHost || current.url !== candidate.url) return;
      if (!specified && Math.max(plate.naturalWidth, plate.naturalHeight) < 300) return;
      if (!document.head.contains(style)) document.head.appendChild(style);
      body.setAttribute('data-lr-art', 'background');
      bgHost.style.setProperty('background-image', 'none', 'important');
      body.appendChild(plate);
      window.__lrStyleEngine?.clear?.();
      notifyArtworkState(true);
      window.__lrSetArtworkFill(window.__lrArtworkFill);
    };
    plate.src = url.href;
    return;
  }
  document.head.appendChild(style);
  body.setAttribute('data-lr-art', 'image');
  window.__lrStyleEngine?.clear?.();
  notifyArtworkState(true);
  for (let node = art; node !== body; node = node.parentElement)
    node.setAttribute('data-lr-frame', '');

  // A standalone page must leave the reader's tap zones accessible.
  // Linked images retain their publisher action.
  if (!art.closest('a')) art.style.setProperty('pointer-events', 'none', 'important');
  window.__lrSetArtworkFill(window.__lrArtworkFill);
  // Only substitute a sibling listed in this book, after it decodes successfully.
  const variants = __LR_VARIANTS__;
  if (!variants.length) return;
  const svg = art.localName === 'svg';
  const image = svg ? Array.from(art.children).find(el => el.localName === 'image') : art;
  if (!image) return;
  const original = svg ? image.href.baseVal : image.getAttribute('src');
  if (!original || !/\.(jpg|jpeg|png|webp)$/i.test(original)) return;
  const slim = new URL(original.replace(/\.(\w+)$/, '~slim.$1'), document.baseURI);
  let path;
  try { path = decodeURIComponent(slim.pathname); } catch (_) { return; }
  if (slim.protocol !== location.protocol || slim.host !== location.host ||
      !variants.some(entry => path.endsWith('/' + entry))) return;
  const box = svg && art.getAttribute('viewBox');
  if (svg && !box) return;
  const width = svg && image.getAttribute('width'), height = svg && image.getAttribute('height');
  if (svg && (!width || !height)) return;
  const probe = new Image();
  let active = false;
  function choose() {
    const use = innerHeight / innerWidth >= 1.65;
    if (active === use) return;
    active = use;
    if (svg) {
      art.setAttribute('viewBox', use ? '0 0 ' + probe.naturalWidth + ' ' + probe.naturalHeight : box);
      image.setAttribute('width', use ? probe.naturalWidth : width);
      image.setAttribute('height', use ? probe.naturalHeight : height);
      image.href.baseVal = use ? slim.href : original;
    } else image.src = use ? slim.href : original;
  }
  probe.onload = () => {
    if (probe.naturalHeight < 1.6 * probe.naturalWidth) return;
    choose();
    window.addEventListener('resize', choose);
  };
  probe.src = slim.href;
})();
