// 多看私有扩展与画廊交互。由 PageCoordinator 统一调度，不自行注册 resize 监听。
(() => {
  if (window.__lrDuokanCompat) return;

  const defaultIsBlank = s => !s || !s.replace(/[\s\u00a0\u200b-\u200d\ufeff\u3000]+/g, '');
  let gutterBody = null;

  // 供 PageCoordinator 在统一 resize/重排调度中刷新正文左右留白变量。
  function updateGutters() {
    if (!gutterBody || !gutterBody.isConnected) return;
    const computed = getComputedStyle(gutterBody);
    const outer = Math.max(0, parseFloat(computed.marginLeft) || 0);
    const right = Math.max(0, parseFloat(computed.marginRight) || 0);
    gutterBody.style.setProperty(
      '--lr-left', (outer + (parseFloat(computed.paddingLeft) || 0)) + 'px');
    gutterBody.style.setProperty(
      '--lr-right', (right + (parseFloat(computed.paddingRight) || 0)) + 'px');
  }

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

    const normalize = css => css.replace(/(^|[;{]\s*)duokan-(bleed|text-indent)\s*:/gi,
      (_, prefix, key) => prefix + '--lr-' + key.toLowerCase() + ':');
    for (const node of document.querySelectorAll('style')) {
      const css = normalize(node.textContent);
      if (css !== node.textContent) node.textContent = css;
    }
    for (const node of body.querySelectorAll('[style*="duokan-" i]'))
      node.setAttribute('style', normalize(node.getAttribute('style').trimStart()));

    const style = create('style');
    style.setAttribute('data-lr-duokan-style', '');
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
    // 将回退规则置于出版方样式之前，同时覆盖同名内嵌字体。
    document.head.prepend(style);

    const candidates = new Set(body.querySelectorAll('[style*="--lr-"]'));
    function collect(rules) {
      for (const rule of rules) {
        if (rule.cssRules) collect(rule.cssRules);
        if (!rule.selectorText || !rule.style) continue;
        if (!rule.style.getPropertyValue('--lr-bleed') &&
            !rule.style.getPropertyValue('--lr-text-indent')) continue;
        for (const node of body.querySelectorAll(rule.selectorText)) candidates.add(node);
      }
    }
    for (const sheet of document.styleSheets) {
      try { collect(sheet.cssRules); } catch (_) {}
    }
    if (horizontal && candidates.size) {
      gutterBody = body;
      updateGutters();
      const firstVisible = firstVisibleChild();
      const sheets = Array.from(candidates, node => {
        const css = getComputedStyle(node);
        return [node, css.getPropertyValue('--lr-bleed').trim().toLowerCase(),
          css.getPropertyValue('--lr-text-indent').trim()];
      });
      for (const [node, edge, indent] of sheets) {
        if (indent && CSS.supports('text-indent', indent)) node.style.textIndent = indent;
        if (!/^(left|right|top|bottom|lefttop|topright|leftright|lefttopright)$/.test(edge)) continue;
        node.setAttribute('data-lr-special', '');
        const left = edge.includes('left'), right = edge.includes('right');
        if (left) node.style.marginLeft = 'calc(0px - var(--lr-left))';
        if (right) node.style.marginRight = 'calc(0px - var(--lr-right))';
        if (edge.includes('top')) node.style.marginTop = '0px';
        if (edge === 'bottom') node.style.marginBottom = '0px';
        const page = getComputedStyle(body);
        const lineWidth = body.clientWidth -
          parseFloat(page.paddingLeft) - parseFloat(page.paddingRight);
        const smallImage = node.matches('img,svg') && node.getBoundingClientRect().width < lineWidth - 1;
        if (left && right && !smallImage) {
          node.style.maxWidth = 'none';
          node.style.width = 'calc(100% + var(--lr-left) + var(--lr-right))';
          node.style.boxSizing = 'border-box';
          // 无尺寸装饰横幅常被用作章节卷首图。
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
                  window.__lrPageCoordinator?.scheduleLayout();
                }, { once: true });
              }
            }
          }
        }
      }
    } else {
      gutterBody = null;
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

    // 仅隐藏所有条目都指向文内可访问弹注的列表。
    const linked = new Set();
    for (const a of body.querySelectorAll('a.duokan-footnote[href^="#"]')) {
      try { linked.add(decodeURIComponent(a.hash.slice(1))); } catch (_) {}
    }
    for (const list of body.querySelectorAll('ol.duokan-footnote-content,ul.duokan-footnote-content')) {
      if (list.children.length && Array.from(list.children).every(li =>
          li.id && linked.has(li.id) && li.textContent.trim() && !li.querySelector('img,svg,audio,video')))
        list.setAttribute('data-lr-notes', '');
    }
    for (const media of body.querySelectorAll('audio.duokan-audio,video.duokan-video'))
      media.controls = true;
    for (const gallery of body.querySelectorAll('.duokan-image-gallery')) {
      const cells = Array.from(gallery.children).filter(el => el.classList.contains('duokan-image-gallery-cell'));
      if (cells.length < 2 || cells.length !== gallery.children.length) continue;
      gallery.setAttribute('data-lr-gallery', '');
      const bar = create('div'), index = create('span');
      bar.setAttribute('data-lr-controls', '');
      index.setAttribute('aria-live', 'polite');
      let current = 0;
      function button(text, label, delta) {
        const control = create('button');
        control.type = 'button';
        control.textContent = text;
        control.setAttribute('aria-label', label);
        control.onclick = event => {
          event.preventDefault();
          event.stopPropagation();
          current += delta;
          render();
        };
        return control;
      }
      const back = button('‹', '上一张', -1), next = button('›', '下一张', 1);
      function render() {
        cells.forEach((cell, i) => cell.setAttribute('aria-hidden', String(i !== current)));
        back.disabled = current === 0;
        next.disabled = current === cells.length - 1;
        index.textContent = (current + 1) + ' / ' + cells.length;
      }
      bar.append(back, index, next);
      gallery.appendChild(bar);
      render();
    }
  }

  window.__lrDuokanCompat = Object.freeze({ run, updateGutters });
})();
