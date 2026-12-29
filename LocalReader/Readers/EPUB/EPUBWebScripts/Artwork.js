window.__lrSetArtworkFill = fill => {
  window.__lrArtworkFill = fill;
  const body = document.body;
  if (!body?.hasAttribute('data-lr-art')) return;
  body.style.setProperty('--lr-art-fit', fill ? 'cover' : 'contain');
  const svg = body.querySelector('svg[data-lr-frame]');
  if (svg) svg.setAttribute('preserveAspectRatio', fill ? 'xMidYMid slice' : 'xMidYMid meet');
};
window.__lrArtworkFill = __LR_FILL__;
(function layoutArtwork() {
  const body = document.body;
  const specified = document.querySelector('meta[name="lr-page"]');
  const isBlank = s => !s || !s.replace(/[\s\u00a0\u200b-\u200d\ufeff\u3000]+/g, '');
  const visibleText = root => {
    if (!root) return '';
    let text = '';
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        let el = node.parentElement;
        while (el && el !== root) {
          const tag = (el.localName || '').toLowerCase();
          if (tag === 'style' || tag === 'script') return NodeFilter.FILTER_REJECT;
          if (tag === 'title' || tag === 'desc' || tag === 'metadata' || tag === 'defs') {
            let parent = el.parentElement;
            while (parent && parent !== root) {
              if ((parent.localName || '').toLowerCase() === 'svg') return NodeFilter.FILTER_REJECT;
              parent = parent.parentElement;
            }
          }
          el = el.parentElement;
        }
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    while (walker.nextNode()) text += walker.currentNode.nodeValue || '';
    return text;
  };
  if (!body || body.hasAttribute('data-lr-art') || body.childElementCount > 12 ||
      body.querySelector('video,audio,canvas,object,iframe,math,nav,form,script') ||
      (!isBlank(visibleText(body)) && !(specified && isBlank(body.innerText))) ||
      getComputedStyle(body).writingMode !== 'horizontal-tb') return;
  const images = body.querySelectorAll('img,svg');
  const art = images[0];
  const background = getComputedStyle(body).backgroundImage;
  let bgMatch = background.match(/^url\(["']?([^"')]+)["']?\)$/);
  let bgHost = null;
  if (!art) {
    if (background === 'none') {
      const visibleChildren = Array.from(body.children).filter(el =>
        getComputedStyle(el).display !== 'none');
      if (visibleChildren.length === 1 &&
          visibleChildren[0].matches('div,section,main,figure,article')) {
        const hostBg = getComputedStyle(visibleChildren[0]).backgroundImage;
        const hostMatch = hostBg.match(/^url\(["']?([^"')]+)["']?\)$/);
        if (hostMatch) {
          bgHost = visibleChildren[0];
          bgMatch = hostMatch;
        }
      }
    }
    // WKUserScript.atDocumentEnd can precede the publisher stylesheet.
    // Readium measures the spread on the first animation frame after load.
    if (!bgMatch) {
      if (background === 'none' && !bgHost && document.readyState !== 'complete') {
        window.addEventListener('load', layoutArtwork, { once:true });
      }
      return;
    }
    const nodes = body.querySelectorAll('*');
    if (nodes.length > 48) return;
    const sides = ['Top', 'Right', 'Bottom', 'Left'];
    const hidden = new Set();
    for (const el of nodes) {
      if (el.parentElement && hidden.has(el.parentElement)) {
        hidden.add(el);
        continue;
      }
      if (el.matches('hr')) return;
      const cs = getComputedStyle(el);
      if (cs.display === 'none') {
        hidden.add(el);
        continue;
      }
      if (el !== bgHost && cs.backgroundImage !== 'none') return;
      for (const side of sides) {
        if (parseFloat(cs['border' + side + 'Width']) > 0 && cs['border' + side + 'Style'] !== 'none') return;
      }
    }
  } else {
    if (images.length !== 1 || background !== 'none') return;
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
          !(specified && Array.from(node.parentElement.children).every(s =>
            s === node || getComputedStyle(s).display === 'none'))) return;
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
    ' width:100% !important; max-width:none !important; height:100vh !important;',
    ' max-height:100vh !important; min-height:0 !important; border:0 !important;',
    ' line-height:0 !important; text-indent:0 !important; object-fit:var(--lr-art-fit,contain) !important; object-position:center !important;',
    ' background-attachment:scroll !important; background-repeat:no-repeat !important;',
    ' background-position:center !important; background-size:var(--lr-art-fit,contain) !important;',
    ' break-inside:avoid !important; -webkit-column-break-inside:avoid !important;',
    ' mix-blend-mode:normal !important;',
    '}',
    'body[data-lr-art="background"] > :not([data-lr-frame]) { display:none !important; }',
    'body[data-lr-art="background"] { min-height:100vh !important;',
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
      window.__lrSetArtworkFill(window.__lrArtworkFill);
      // Paint a real image in the column. Keep the CSS fallback until it loads.
      // Computed URLs already resolve relative to the external stylesheet.
      let url;
      try { url = new URL(bgMatch[1], document.baseURI); } catch (_) { return; }
      if (url.protocol !== location.protocol || url.host !== location.host) return;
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
    try { url = new URL(bgMatch[1], document.baseURI); } catch (_) { return; }
    if (url.protocol !== 'data:' &&
        (url.protocol !== location.protocol || url.host !== location.host)) return;
    const plate = makePlate();
    plate.onload = () => {
      if (!plate.naturalWidth) return;
      if (!specified && Math.max(plate.naturalWidth, plate.naturalHeight) < 300) return;
      if (!document.head.contains(style)) document.head.appendChild(style);
      body.setAttribute('data-lr-art', 'background');
      bgHost.style.setProperty('background-image', 'none', 'important');
      body.appendChild(plate);
      window.__lrSetArtworkFill(window.__lrArtworkFill);
    };
    plate.src = url.href;
    return;
  }
  document.head.appendChild(style);
  body.setAttribute('data-lr-art', 'image');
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
