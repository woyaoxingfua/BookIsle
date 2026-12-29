(function publisherLayout() {
  const body = document.body;
  if (!body || !document.head || window.__lrPublisherLayout) return;
  // The first DOM snapshot can precede external CSS. Inspect fonts, margins
  // and bleed declarations together, before Readium measures the spread.
  if (document.readyState !== 'complete' &&
      Array.from(document.querySelectorAll('link[rel~="stylesheet" i]')).some(l => !l.sheet && !l.disabled)) {
    window.addEventListener('load', publisherLayout, {once:true});
    return;
  }
  window.__lrPublisherLayout = true;
  const isBlank = s => !s || !s.replace(/[\s\u00a0\u200b-\u200d\ufeff\u3000]+/g, '');
  const firstVisibleChild = () => {
    for (const el of body.children) {
      if (getComputedStyle(el).display !== 'none') return el;
    }
    return null;
  };
  const create = tag => document.createElementNS('http://www.w3.org/1999/xhtml', tag);
  const normalize = css => css.replace(/(^|[;{]\s*)duokan-(bleed|text-indent)\s*:/gi,
    (_, prefix, key) => prefix + '--lr-' + key.toLowerCase() + ':');
  for (const node of document.querySelectorAll('style')) {
    const css = normalize(node.textContent);
    if (css !== node.textContent) node.textContent = css;
  }
  for (const node of body.querySelectorAll('[style*="duokan-" i]'))
    node.setAttribute('style', normalize(node.getAttribute('style').trimStart()));

  const horizontal = getComputedStyle(body).writingMode === 'horizontal-tb';
  const chinese = horizontal && (body.matches(':lang(zh)') ||
    (!body.closest('[lang],[*|lang]') && /[\u3400-\u9fff]{6}/.test(body.textContent.slice(0,1200))));
  const style = create('style');
  style.textContent = `
    @font-face { font-family:DK-SONGTI; src:local("Songti SC"),local("STSong"),local("Songti TC"); }
    @font-face { font-family:DK-FANGSONG; src:local("STFangsong"),local("FangSong"),local("Songti SC"); }
    @font-face { font-family:DK-KAITI; src:local("Kaiti SC"),local("STKaiti"),local("KaiTi"); }
    @font-face { font-family:DK-HEITI; src:local("PingFang SC"),local("Heiti SC"); }
    @font-face { font-family:DK-XIHEITI; src:local("PingFangSC-Light"),local("PingFang SC"); }
    @font-face { font-family:DK-XIAOBIAOSONG; src:local("Songti SC Bold"),local("Songti SC"); }
    @font-face { font-family:DK-SERIF; src:local("Georgia"),local("Times New Roman"); }
    @font-face { font-family:DK-CODE; src:local("Menlo"),local("Courier New"); }
    @font-face { font-family:DK-SYMBOL; src:local("Apple Symbols"),local("Arial"); }
    :where(.duokan-image-single, .duokan-image-gallery, .duokan-image-gallery-cell, figure) {
      break-inside:avoid; -webkit-column-break-inside:avoid;
    }
    :where(.duokan-image-maintitle,.duokan-image-subtitle,figcaption) {
      text-align:center; text-indent:0; font-size:.88em; line-height:1.45;
      margin:.4em 0; break-before:avoid;
    }
    .duokan-image-gallery[data-lr-gallery] { display:grid !important; grid-template-columns:minmax(0,1fr); }
    [data-lr-gallery] > .duokan-image-gallery-cell { grid-area:1 / 1; min-width:0; align-self:center; }
    [data-lr-gallery] > [aria-hidden="true"] { visibility:hidden !important; pointer-events:none; }
    [data-lr-gallery] > .duokan-image-gallery-cell img { max-height:65vh !important; object-fit:contain; }
    .duokan-image-single img { max-height:76vh !important; object-fit:contain; }
    @media (max-height:500px) {
      [data-lr-gallery] > .duokan-image-gallery-cell img { max-height:46vh !important; }
      .duokan-image-single img { max-height:60vh !important; }
    }
    [data-lr-controls] { grid-area:2 / 1; display:flex; justify-content:center; align-items:center;
      gap:1em; font:14px system-ui; text-indent:0; }
    [data-lr-controls] button { font:inherit; font-size:22px; color:inherit; background:transparent;
      border:none; min-width:44px; min-height:44px; padding:0; }
    [data-lr-controls] button:disabled { opacity:.3; }
    [data-lr-notes] { display:none !important; }
    a.duokan-footnote { white-space:nowrap; }
    a.duokan-footnote img { height:1em; width:auto; vertical-align:super; }
    :where(audio.duokan-audio,video.duokan-video) { max-width:100%; }
    :where(body:not([data-lr-art]) img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img)) {
      max-width:100%; object-fit:contain;
    }
    :where(body:not([data-lr-art]) table) { max-width:100%; box-sizing:border-box; border-collapse:collapse; }
    :where(body:not([data-lr-art]) tr) { break-inside:avoid; -webkit-column-break-inside:avoid; }
  `;
  if (chinese) {
    for (const title of body.querySelectorAll('h1,h2,h3,h4,h5,h6,.chapter-title,.biaoti,figcaption,.duokan-image-maintitle,.duokan-image-subtitle')) {
      if (!title.querySelector('p,section,article,table')) title.setAttribute('data-lr-ink','');
    }
  }
  if (chinese) style.textContent += `
    :where(body) { line-break:strict; word-break:normal; hanging-punctuation:allow-end; }
    :where(p) { orphans:2; widows:2; text-spacing-trim:trim-start; }
    :where(p:not(pre *,code *,figure *,table *,nav *,aside *,blockquote *,[data-lr-special] *)) {
      line-break:strict; word-break:normal; text-wrap:pretty;
      overflow-wrap:anywhere; hyphens:none; -webkit-hyphens:none;
    }
    :where(p a.duokan-footnote) { text-indent:0; }
    :where([data-lr-ink] .num) { display:inline-block; text-indent:0; line-height:1.2; }
    /* Keep chapter art, heading and opening lines together on short screens.
       Only constrain unsized decorative banners followed by a real heading. */
    [data-lr-opening="banner"] > img:only-child,
    [data-lr-opening=""] > img:only-child {
      max-height:min(42vh, max(22vh, calc(100vh - 11rem))) !important;
      object-position:center bottom;
      mix-blend-mode:normal !important;
    }
    [data-lr-opening="square"] > img:only-child {
      mix-blend-mode:normal !important;
    }
    @media (max-height:500px) {
      [data-lr-opening="square"] > img:only-child {
        max-height:min(42vh, max(22vh, calc(100vh - 11rem))) !important;
        object-position:center bottom;
      }
    }
    [data-lr-opening] { line-height:0; break-inside:avoid; break-after:avoid; }
    [data-lr-opening] + :is(h1,h2,h3,h4,h5,h6) { break-inside:avoid; }
    :where([data-lr-opening] + :is(h1,h2,h3,h4,h5,h6) > .num:has(+ br)) {
      margin-block-end:.45em;
    }
    :where(.biaoti,.chapter-title):has(+ :is(h1,h2,h3,h4,h5,h6)) {
      break-after:avoid; -webkit-column-break-after:avoid;
    }
    :where(p:not([class],[style],[align]):not(figure *,aside *,blockquote *,li *,table *,nav *,pre *,[class] p)) {
      text-align:justify; text-align-last:auto; text-justify:inter-character;
    }
    /* Replace browser paragraph margins, while letting all publisher rules win. */
    :where(p:not([class],[style],[align],:empty):not(figure *,aside *,blockquote *,li *,table *,nav *,pre *,[class] p):not(:has(img,svg,br))) {
      margin-block:0 .5em;
    }
    :where([data-lr-opening] + :is(h1,h2,h3,h4,h5,h6) + p:not([class],[style])) {
      margin-block-start:.5em;
    }
    :where(h1,h2,h3,h4,h5,h6,.biaoti,.chapter-title) {
      break-after:avoid; -webkit-column-break-after:avoid; text-wrap:balance;
    }
    :where(ruby,rt) { ruby-position:over; }
    :where(.poem,.poetry,.stanza,.shici,.verse,blockquote,.yinwen,.epigraph) {
      line-break:strict; orphans:2; widows:2;
    }
    :where(:is(.poem,.poetry,.stanza,.shici,.verse) p) { text-indent:0; text-align:start; }
  `;
  // Put fallbacks before publisher rules, including embedded fonts with the same names.
  document.head.prepend(style);
  if (getComputedStyle(body).backgroundImage !== 'none') {
    body.setAttribute('data-lr-bg', '');
  }
  // Keep themed text pages' background art above Readium's transparent override.
  const override = create('style');
  override.textContent = `
    :root[style*="--USER__backgroundColor"] body[data-lr-bg]:not([data-lr-art]),
    :root[style*="readium-sepia-on"] body[data-lr-bg]:not([data-lr-art]),
    :root[style*="readium-night-on"] body[data-lr-bg]:not([data-lr-art]) {
      background-color:var(--USER__backgroundColor, var(--RS__backgroundColor)) !important;
      background-blend-mode:multiply !important;
    }
    /* 正文页普通插图不参与背景底纹混合；脚注小图标与全屏插图页保持原样。 */
    :root[style*="readium-sepia-on"] body:not([data-lr-art]) img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img) { mix-blend-mode: normal !important; }
    [data-lr-tail-trim] { display:none !important; }
    [data-lr-tail-hr] { break-before:avoid; -webkit-column-break-before:avoid; margin-bottom:0 !important; }
    [data-lr-tail-flush] { margin-bottom:0 !important; }
    :root[style*="readium-night-on"] body:not([data-lr-art]) img[data-lr-dark-ink] {
      filter: invert(0.88) hue-rotate(180deg);
    }
    body:not([data-lr-art]) img[data-lr-aspect-fix] { height:auto !important; }
    body:not([data-lr-art]) table[data-lr-wide-table] {
      display:block !important; overflow-x:auto !important; -webkit-overflow-scrolling:touch;
      max-width:100% !important; break-inside:avoid; -webkit-column-break-inside:avoid;
    }
  `;
  document.head.appendChild(override);
  // Readium only injects the default sheet for chapters without publisher CSS.
  if (chinese && document.querySelector('link[href*="ReadiumCSS-default.css"]')) {
    const plain = create('style');
    plain.textContent = `
      body :is(h1,h2,h3) { line-height:1.4; margin:1.25em 0 .95em; break-after:avoid; }
      body h1 { font-size:1.7rem; }
      body h2 { font-size:1.45rem; }
      body h3 { font-size:1.25rem; }
      body :is(h1,h2,h3):first-child { margin-top:.55em; }
      body > p:not([class],[style],[align]):not(:has(img,svg,br,code)),
      body :is(section,article,div):not([class],[style]) > p:not([class],[style],[align]):not(:has(img,svg,br,code)) {
        font-size:1.125rem; line-height:1.75; text-align:justify; text-indent:2em;
        margin-block:0 .45em; line-break:strict; orphans:2; widows:2;
      }
    `;
    document.head.appendChild(plain);
  }
  const declared = document.querySelector('meta[name="lr-body-font"]')?.content;
  if (declared && horizontal) {
    const family = v => v.split(',')[0].trim().replace(/["']/g,'').toLowerCase();
    const base = family(declared);
    for (const p of body.querySelectorAll('p[class],p[style]')) {
      const font = family(getComputedStyle(p).fontFamily);
      if (font !== base && font !== family(getComputedStyle(body).fontFamily))
        p.setAttribute('data-lr-special','');
    }
  }

  // Read the winning declaration after the publisher's cascade. Skip ordinary paragraphs.
  const candidates = new Set(body.querySelectorAll('[style*="--lr-"]'));
  function collect(rules) {
    for (const rule of rules) {
      if (rule.cssRules) collect(rule.cssRules);
      if (!rule.selectorText || !rule.style) continue;
      if (!rule.style.getPropertyValue('--lr-bleed') && !rule.style.getPropertyValue('--lr-text-indent')) continue;
      for (const node of body.querySelectorAll(rule.selectorText)) candidates.add(node);
    }
  }
  for (const sheet of document.styleSheets) {
    try { collect(sheet.cssRules); } catch (_) {}
  }
  if (horizontal && candidates.size) {
    function gutters() {
      const computed = getComputedStyle(body);
      const outer = Math.max(0,parseFloat(computed.marginLeft) || 0);
      const right = Math.max(0,parseFloat(computed.marginRight) || 0);
      body.style.setProperty('--lr-left', (outer + parseFloat(computed.paddingLeft)) + 'px');
      body.style.setProperty('--lr-right', (right + parseFloat(computed.paddingRight)) + 'px');
    }
    gutters();
    window.addEventListener('resize', gutters);
    const firstVisible = firstVisibleChild();
    const sheets = Array.from(candidates, node => {
      const css = getComputedStyle(node);
      return [node, css.getPropertyValue('--lr-bleed').trim().toLowerCase(),
        css.getPropertyValue('--lr-text-indent').trim()];
    });
    for (const [node, edge, indent] of sheets) {
      if (indent && CSS.supports('text-indent', indent)) node.style.textIndent = indent;
      if (!/^(left|right|top|bottom|lefttop|topright|leftright|lefttopright)$/.test(edge)) continue;
      node.setAttribute('data-lr-special','');
      const left = edge.includes('left'), right = edge.includes('right');
      if (left) node.style.marginLeft = 'calc(0px - var(--lr-left))';
      if (right) node.style.marginRight = 'calc(0px - var(--lr-right))';
      if (edge.includes('top')) node.style.marginTop = '0px';
      if (edge === 'bottom') node.style.marginBottom = '0px';
      const page = getComputedStyle(body);
      const lineWidth = body.clientWidth - parseFloat(page.paddingLeft) - parseFloat(page.paddingRight);
      const smallImage = node.matches('img,svg') && node.getBoundingClientRect().width < lineWidth - 1;
      if (left && right && !smallImage) {
        node.style.maxWidth = 'none';
        node.style.width = 'calc(100% + var(--lr-left) + var(--lr-right))';
        node.style.boxSizing = 'border-box';
        // Decorative full-bleed chapter banners often have no image sizing.
        const isOpeningCandidate =
          (node.matches('.biaoti,.chapter-title') ||
            (node === firstVisible && node.nextElementSibling?.matches('h1,h2,h3,h4,h5,h6'))) &&
          isBlank(node.textContent);
        if (isOpeningCandidate) {
          const banner = node.querySelector(':scope > img:only-child:not([width],[height],[style])');
          if (banner) {
            banner.style.display = 'block';
            banner.style.width = '100%';
            banner.style.height = 'auto';
            banner.style.objectFit = 'contain';
            if (chinese && node.nextElementSibling?.matches('h1,h2,h3,h4,h5,h6')) {
              const classifyOpening = () => {
                const wide = banner.naturalWidth > 0 && banner.naturalHeight > 0 &&
                  banner.naturalWidth > banner.naturalHeight * 1.15;
                node.setAttribute('data-lr-opening',
                  (node.matches('.biaoti,.chapter-title') || wide) ? 'banner' : 'square');
              };
              classifyOpening();
              if (!banner.complete) banner.addEventListener('load', () => {
                classifyOpening();
                scheduleTailTrim();
              }, { once: true });
            }
          }
        }
      }
    }
  }
  if (horizontal && !body.hasAttribute('data-lr-art')) {
    const firstVisible = firstVisibleChild();
    if (firstVisible && parseFloat(getComputedStyle(firstVisible).marginTop) < 0) {
      firstVisible.style.marginTop = '0px';
    }
  }
  if (horizontal) {
    for (const el of body.querySelectorAll('.duokan-float-center')) {
      if (el.hasAttribute('style')) continue;
      const cs = getComputedStyle(el);
      if (cs.float === 'none' && cs.marginLeft !== cs.marginRight) {
        el.style.width = 'auto';
        el.style.marginLeft = 'auto';
        el.style.marginRight = 'auto';
      }
    }
  }

  // Only hide lists whose entries all have accessible in-document popovers.
  const linked = new Set();
  for (const a of body.querySelectorAll('a.duokan-footnote[href^="#"]')) {
    try { linked.add(decodeURIComponent(a.hash.slice(1))); } catch (_) {}
  }
  for (const list of body.querySelectorAll('ol.duokan-footnote-content,ul.duokan-footnote-content')) {
    if (list.children.length && Array.from(list.children).every(li =>
        li.id && linked.has(li.id) && li.textContent.trim() && !li.querySelector('img,svg,audio,video')))
      list.setAttribute('data-lr-notes','');
  }
  for (const media of body.querySelectorAll('audio.duokan-audio,video.duokan-video'))
    media.controls = true;
  for (const gallery of body.querySelectorAll('.duokan-image-gallery')) {
    const cells = Array.from(gallery.children).filter(el => el.classList.contains('duokan-image-gallery-cell'));
    if (cells.length < 2 || cells.length !== gallery.children.length) continue;
    gallery.setAttribute('data-lr-gallery','');
    const bar = create('div'), index = create('span');
    bar.setAttribute('data-lr-controls','');
    index.setAttribute('aria-live','polite');
    let current = 0;
    function button(text, label, delta) {
      const control = create('button');
      control.type = 'button';
      control.textContent = text;
      control.setAttribute('aria-label',label);
      control.onclick = event => {
        event.preventDefault();
        event.stopPropagation();
        current += delta;
        render();
      };
      return control;
    }
    const back = button('‹','上一张',-1), next = button('›','下一张',1);
    function render() {
      cells.forEach((cell,i) => cell.setAttribute('aria-hidden',String(i !== current)));
      back.disabled = current === 0;
      next.disabled = current === cells.length - 1;
      index.textContent = (current + 1) + ' / ' + cells.length;
    }
    bar.append(back,index,next);
    gallery.appendChild(bar);
    render();
  }

  // Hide trailing rules/blank blocks only when they alone occupy the last column.
  const mediaSel = 'img,svg,video,audio,canvas,object,iframe,table,math';
  function trimTrailingBlankPage() {
    for (const el of body.querySelectorAll('[data-lr-tail-trim]')) el.removeAttribute('data-lr-tail-trim');
    for (const el of body.querySelectorAll('[data-lr-tail-hr]')) el.removeAttribute('data-lr-tail-hr');
    for (const el of body.querySelectorAll('[data-lr-tail-flush]')) el.removeAttribute('data-lr-tail-flush');
    if (!horizontal || body.hasAttribute('data-lr-art')) return;
    const rootStyle = document.documentElement.style.cssText || '';
    if (rootStyle.includes('readium-scroll-on')) return;
    if (getComputedStyle(document.documentElement).direction === 'rtl') return;

    // Collect up to four consecutive trailing blank blocks or rules.
    const candidates = [];
    let node = body.lastElementChild;
    while (node && candidates.length < 4) {
      const isHr = node.localName === 'hr';
      const isEmptyBlock = !node.querySelector(mediaSel) &&
        !node.matches(mediaSel) && isBlank(node.textContent);
      if (!isHr && !isEmptyBlock) break;
      candidates.push(node);
      node = node.previousElementSibling;
    }
    if (!candidates.length) return;
    let hasHr = false;
    for (const c of candidates) {
      if (c.localName === 'hr') {
        c.setAttribute('data-lr-tail-hr', '');
        hasHr = true;
      }
    }
    if (!hasHr && !candidates.some(c => c.getBoundingClientRect().height > 0)) return;

    const cw = document.documentElement.clientWidth;
    const sw = document.documentElement.scrollWidth;
    if (cw <= 0 || sw <= cw + 1) return;
    const pages = Math.round(sw / cw);
    if (pages < 2) return;
    const lastLeft = (pages - 1) * cw;

    const tailNodes = candidates.filter(c => {
      const rects = c.getClientRects();
      for (let i = 0; i < rects.length; i++) {
        if (rects[i].height > 0 && rects[i].left >= lastLeft - 2) return true;
      }
      const r = c.getBoundingClientRect();
      return r.left >= lastLeft - 2;
    });
    if (!tailNodes.length) return;

    const inTail = target => tailNodes.some(t => t === target || t.contains(target));
    for (const m of body.querySelectorAll(mediaSel)) {
      if (inTail(m)) continue;
      const r = m.getBoundingClientRect();
      if (r.width > 0 && r.height > 0 && r.right > lastLeft + 1) return;
    }
    const walker = document.createTreeWalker(body, NodeFilter.SHOW_TEXT, {
      acceptNode(tn) {
        if (isBlank(tn.nodeValue)) return NodeFilter.FILTER_REJECT;
        const parent = tn.parentElement;
        if (!parent || inTail(parent)) return NodeFilter.FILTER_REJECT;
        const tag = parent.tagName ? parent.tagName.toUpperCase() : '';
        if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT') return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    const range = document.createRange();
    while (walker.nextNode()) {
      const tn = walker.currentNode;
      range.selectNodeContents(tn);
      const rects = range.getClientRects();
      for (let i = 0; i < rects.length; i++) {
        if (rects[i].width > 0 && rects[i].height > 0 && rects[i].right > lastLeft + 1) return;
      }
    }
    for (const c of tailNodes) c.setAttribute('data-lr-tail-trim', '');
    // A trailing margin-bottom on the last visible element can still hold the empty column open.
    if (document.documentElement.scrollWidth > lastLeft + 1) {
      let prev = body.lastElementChild;
      while (prev && (inTail(prev) || getComputedStyle(prev).display === 'none')) {
        prev = prev.previousElementSibling;
      }
      if (prev) {
        prev.setAttribute('data-lr-tail-flush', '');
        if (document.documentElement.scrollWidth > lastLeft + 1) {
          prev.removeAttribute('data-lr-tail-flush');
        }
      }
    }
  }
  function markDarkInkImages() {
    try {
      if (!body || body.hasAttribute('data-lr-art')) return;
      let imgs;
      try {
        imgs = body.querySelectorAll(
          'img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img)');
      } catch (_) {
        imgs = body.querySelectorAll('img:not(a.duokan-footnote img, a[role~="doc-noteref"] img)');
      }
      for (const img of imgs) {
        if (img.hasAttribute('data-lr-ink-checked')) continue;
        if (!img.complete || img.naturalWidth < 24 || img.naturalHeight < 24) continue;
        try {
          const maxSide = 64;
          const scale = Math.min(1, maxSide / Math.max(img.naturalWidth, img.naturalHeight));
          const width = Math.max(1, Math.round(img.naturalWidth * scale));
          const height = Math.max(1, Math.round(img.naturalHeight * scale));
          const canvas = document.createElement('canvas');
          canvas.width = width;
          canvas.height = height;
          const context = canvas.getContext('2d', { willReadFrequently: true });
          if (!context) { img.setAttribute('data-lr-ink-checked', '1'); continue; }
          context.drawImage(img, 0, 0, width, height);
          let data;
          try {
            data = context.getImageData(0, 0, width, height).data;
          } catch (_) {
            img.setAttribute('data-lr-ink-checked', '1');
            continue;
          }
          const total = width * height;
          let transparentCount = 0;
          let opaqueCount = 0;
          let colorfulCount = 0;
          let lumaSum = 0;
          for (let i = 0; i < data.length; i += 4) {
            const r = data[i], g = data[i + 1], b = data[i + 2], a = data[i + 3];
            if (a < 32) {
              transparentCount += 1;
              continue;
            }
            if (a >= 128) {
              opaqueCount += 1;
              lumaSum += 0.299 * r + 0.587 * g + 0.114 * b;
              if (Math.abs(r - g) + Math.abs(g - b) + Math.abs(b - r) > 45) {
                colorfulCount += 1;
              }
            }
          }
          const transparentRatio = transparentCount / total;
          const avgLuma = opaqueCount > 0 ? lumaSum / opaqueCount : 255;
          const colorfulRatio = opaqueCount > 0 ? colorfulCount / opaqueCount : 0;
          if (transparentRatio >= 0.20 && opaqueCount >= 8 && avgLuma < 90 && colorfulRatio < 0.15) {
            img.setAttribute('data-lr-dark-ink', '');
          } else {
            img.removeAttribute('data-lr-dark-ink');
          }
          img.setAttribute('data-lr-ink-checked', '1');
        } catch (_) {
          try { img.setAttribute('data-lr-ink-checked', '1'); } catch (_) {}
        }
      }
    } catch (_) {}
  }
  function fixMediaLayout() {
    if (!body || !document.head) return;
    markDarkInkImages();
    for (const img of body.querySelectorAll('img[data-lr-aspect-fix]')) {
      img.removeAttribute('data-lr-aspect-fix');
    }
    for (const table of body.querySelectorAll('table[data-lr-wide-table]')) {
      table.removeAttribute('data-lr-wide-table');
    }
    if (body.hasAttribute('data-lr-art')) return;
    let imgs;
    try {
      imgs = body.querySelectorAll(
        'img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img)');
    } catch (_) {
      imgs = body.querySelectorAll('img:not(a.duokan-footnote img, a[role~="doc-noteref"] img)');
    }
    for (const img of imgs) {
      if (!img.complete || img.naturalWidth <= 0 || img.naturalHeight <= 0) continue;
      const rect = img.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) continue;
      const displayed = rect.width / rect.height;
      const natural = img.naturalWidth / img.naturalHeight;
      if (Math.abs(displayed / natural - 1) > 0.1) {
        img.setAttribute('data-lr-aspect-fix', '');
      }
    }
    if (!horizontal) return;
    const rootStyle = document.documentElement.style.cssText || '';
    if (rootStyle.includes('readium-scroll-on')) return;
    const bodyStyle = getComputedStyle(body);
    let lineWidth = body.clientWidth -
      (parseFloat(bodyStyle.paddingLeft) || 0) - (parseFloat(bodyStyle.paddingRight) || 0);
    if (!(lineWidth > 0)) lineWidth = document.documentElement.clientWidth;
    if (!(lineWidth > 0)) return;
    for (const table of body.querySelectorAll('table')) {
      const cs = getComputedStyle(table);
      if (cs.display === 'none' || !table.rows.length) continue;
      if (table.parentElement && table.parentElement.closest('table[data-lr-wide-table]')) continue;
      const rect = table.getBoundingClientRect();
      if (rect.width <= 0 && rect.height <= 0) continue;
      if (Math.max(table.scrollWidth, rect.width) > lineWidth + 1) {
        table.setAttribute('data-lr-wide-table', '');
      }
    }
  }
  let tailRaf = 0;
  const scheduleTailTrim = () => {
    if (tailRaf) cancelAnimationFrame(tailRaf);
    tailRaf = requestAnimationFrame(() => {
      tailRaf = 0;
      trimTrailingBlankPage();
    });
  };
  // Some measurement paths read the DOM before the first animation frame.
  trimTrailingBlankPage();
  fixMediaLayout();
  requestAnimationFrame(trimTrailingBlankPage);
  requestAnimationFrame(fixMediaLayout);
  requestAnimationFrame(markDarkInkImages);
  window.addEventListener('resize', scheduleTailTrim);
  window.addEventListener('resize', fixMediaLayout);
  for (const image of body.querySelectorAll('img')) {
    if (!image.complete) {
      image.addEventListener('load', scheduleTailTrim, { once: true });
      image.addEventListener('load', fixMediaLayout, { once: true });
    }
  }
})();
