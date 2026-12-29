// 通用 CJK 排版增强、标题护色、主题底纹混合与逆序 O(1) 尾页空白裁剪。
(() => {
  if (window.__lrTypographyEnhance) return;

  const defaultIsBlank = s => !s || !s.replace(/[\s\u00a0\u200b-\u200d\ufeff\u3000]+/g, '');
  let currentBody = null;
  let currentHorizontal = null;
  let currentIsBlank = null;

  function run(ctx) {
    const context = ctx || {};
    const body = context.body || document.body;
    if (!body || !document.head) return;
    const horizontal = context.horizontal !== undefined
      ? context.horizontal
      : getComputedStyle(body).writingMode === 'horizontal-tb';
    const vertical = context.vertical !== undefined
      ? context.vertical
      : getComputedStyle(body).writingMode === 'vertical-rl';
    const chinese = context.chinese !== undefined
      ? context.chinese
      : (horizontal || vertical) && (body.matches(':lang(zh)') ||
          (!body.closest('[lang],[*|lang]') &&
            /[\u3400-\u9fff]{6}/.test(body.textContent.slice(0, 1200))));
    const create = context.create ||
      (tag => document.createElementNS('http://www.w3.org/1999/xhtml', tag));
    const isBlank = context.isBlank || defaultIsBlank;
    const firstVisibleChild = context.firstVisibleChild || (() => {
      for (const el of body.children) {
        if (getComputedStyle(el).display !== 'none') return el;
      }
      return null;
    });
    currentBody = body;
    currentHorizontal = horizontal;
    currentIsBlank = isBlank;

    // 标题与图注护色标记与语言无关，需在中文专属排版之前处理。
    if (!body.hasAttribute('data-lr-art')) {
      for (const title of body.querySelectorAll('h1,h2,h3,h4,h5,h6,.chapter-title,.biaoti,figcaption,.duokan-image-maintitle,.duokan-image-subtitle')) {
        if (!title.querySelector('p,section,article,table')) title.setAttribute('data-lr-ink', '');
      }
    }

    if (chinese) {
      const typography = create('style');
      typography.setAttribute('data-lr-typography-style', '');
      typography.textContent = `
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
      // 紧随多看基础样式插入，保持在出版方规则之前。
      const base = document.head.querySelector('style[data-lr-duokan-style]');
      if (base && base.parentNode === document.head) {
        document.head.insertBefore(typography, base.nextSibling);
      } else {
        document.head.prepend(typography);
      }
    }

    if (getComputedStyle(body).backgroundImage !== 'none') {
      body.setAttribute('data-lr-bg', '');
    }
    // 主题文字页背景底纹保持在 Readium 透明覆盖之上。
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
    `;
    document.head.appendChild(override);

    // Readium 只为没有出版方 CSS 的章节注入默认样式表。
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
      const family = v => v.split(',')[0].trim().replace(/["']/g, '').toLowerCase();
      const base = family(declared);
      for (const p of body.querySelectorAll('p[class],p[style]')) {
        const font = family(getComputedStyle(p).fontFamily);
        if (font !== base && font !== family(getComputedStyle(body).fontFamily))
          p.setAttribute('data-lr-special', '');
      }
    }

    if (horizontal && !body.hasAttribute('data-lr-art')) {
      const firstVisible = firstVisibleChild();
      if (firstVisible && parseFloat(getComputedStyle(firstVisible).marginTop) < 0) {
        firstVisible.style.marginTop = '0px';
      }
    }
  }

  // 仅当尾部规则或空白块单独占据最后一栏时隐藏，使用逆序扫描减少长文测量。
  function trimTrailingBlankPage() {
    const body = currentBody || document.body;
    if (!body) return;
    const horizontal = currentHorizontal !== null
      ? currentHorizontal
      : getComputedStyle(body).writingMode === 'horizontal-tb';
    const isBlank = currentIsBlank || defaultIsBlank;

    for (const attr of ['data-lr-tail-trim', 'data-lr-tail-hr', 'data-lr-tail-flush']) {
      for (const el of body.querySelectorAll('[' + attr + ']')) el.removeAttribute(attr);
    }
    if (!horizontal || body.hasAttribute('data-lr-art')) return;
    const rootStyle = document.documentElement.style.cssText || '';
    if (rootStyle.includes('readium-scroll-on')) return;
    if (getComputedStyle(document.documentElement).direction === 'rtl') return;

    // 收集至多四个末尾连续空白块或分隔线。
    const mediaSel = 'img,svg,video,audio,canvas,object,iframe,table,math';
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
    const range = document.createRange();

    // 逆序检查最后一栏是否有真实内容，优先跳过完全位于左侧栏的子树。
    function hasContentInLastColumn(container) {
      const children = container.childNodes;
      for (let i = children.length - 1; i >= 0; i--) {
        const child = children[i];
        if (child.nodeType === 1) {
          if (inTail(child)) continue;
          const tag = child.tagName ? child.tagName.toUpperCase() : '';
          if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT') continue;
          const cs = getComputedStyle(child);
          if (cs.display === 'none') continue;
          const isMedia = child.matches(mediaSel);
          if (!isMedia) {
            // 非静态定位或带变换的元素可能跨栏，保守地继续检查其子树。
            const positioned = cs.position !== 'static';
            const transformed = Boolean(cs.transform) && cs.transform !== 'none';
            if (!positioned && !transformed && cs.display !== 'contents') {
              const r = child.getBoundingClientRect();
              if (r.width > 0 && r.height > 0 && r.right <= lastLeft - 2) continue;
            }
          }
          if (isMedia) {
            const r = child.getBoundingClientRect();
            if (r.width > 0 && r.height > 0 && r.right > lastLeft + 1) return true;
          }
          if (hasContentInLastColumn(child)) return true;
        } else if (child.nodeType === 3) {
          if (isBlank(child.nodeValue)) continue;
          const parent = child.parentElement;
          if (!parent || inTail(parent)) continue;
          const tag = parent.tagName ? parent.tagName.toUpperCase() : '';
          if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT') continue;
          range.selectNodeContents(child);
          const rects = range.getClientRects();
          for (let j = 0; j < rects.length; j++) {
            if (rects[j].width > 0 && rects[j].height > 0 && rects[j].right > lastLeft + 1) return true;
          }
        }
      }
      return false;
    }
    if (hasContentInLastColumn(body)) return;

    for (const c of tailNodes) c.setAttribute('data-lr-tail-trim', '');
    // 最后一个可见元素的尾边距仍可能撑开空栏。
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

  window.__lrTypographyEnhance = Object.freeze({ run, trimTrailingBlankPage });
})();
