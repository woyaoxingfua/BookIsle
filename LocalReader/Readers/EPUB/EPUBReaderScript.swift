import Foundation

/// WebKit user script injected into every Readium EPUB spread. It handles:
/// 1. local Simplified/Traditional DOM conversion (non-destructive, restorable)
/// 2. footnote/endnote link interception with inline preview payloads
/// 3. body illustration taps for the native full-screen zoom viewer
enum EPUBReaderScript {
    static let messageHandlerName = "localReaderBridge"

    /// Interpret publisher extensions without modifying the source archive or replacing text nodes.
    static let publisherLayout = #"""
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
    """#

    /// Single-image XHTML and empty pages painted by a publisher's CSS background.
    static func artwork(variants: [String], fill: Bool = true) -> String {
        let paths = (try? JSONEncoder().encode(variants)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return #"""
        window.__lrSetArtworkFill = fill => {
          window.__lrArtworkFill = fill;
          const body = document.body;
          if (!body?.hasAttribute('data-lr-art')) return;
          body.style.setProperty('--lr-art-fit', fill ? 'cover' : 'contain');
          const svg = body.querySelector('svg[data-lr-frame]');
          if (svg) svg.setAttribute('preserveAspectRatio', fill ? 'xMidYMid slice' : 'xMidYMid meet');
        };
        window.__lrArtworkFill = \#(fill ? "true" : "false");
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
          const variants = \#(paths);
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
        """#
    }

    static func makeUserScript(initialConversion: ChineseConversionMode) -> String {
        let runtime = ChineseVariantConverter.javaScriptRuntime()
        return """
        (function() {
          if (window.__localReaderBridgeInstalled) { return; }
          window.__localReaderBridgeInstalled = true;
          \(runtime)

          function __lrModeCode(mode) {
            if (mode === 's2t' || mode === 'simplifiedToTraditional') { return 's2t'; }
            if (mode === 't2s' || mode === 'traditionalToSimplified') { return 't2s'; }
            return 'none';
          }
          var __lrInitialMode = __lrModeCode('\(escapeForJS(initialConversion.rawValue))');
          function __lrBuildMap(pairs) {
            var map = Object.create(null);
            var chars = Array.from(pairs || '');
            for (var i = 0; i + 1 < chars.length; i += 2) {
              map[chars[i]] = chars[i + 1];
            }
            return map;
          }
          var __lrS2TMap = __lrBuildMap(__lrS2T);
          var __lrT2SMap = __lrBuildMap(__lrT2S);
          var __lrPhraseIndex = Object.create(null);
          (__lrPhrases || []).forEach(function(pair) {
            var source = Array.from(pair[0]);
            if (!source.length) { return; }
            var key = source[0];
            (__lrPhraseIndex[key] || (__lrPhraseIndex[key] = [])).push([source, pair[1]]);
          });
          Object.keys(__lrPhraseIndex).forEach(function(key) {
            __lrPhraseIndex[key].sort(function(a, b) { return b[0].length - a[0].length; });
          });
          var __lrEmpty = [];
          function __lrConvertText(text, mode) {
            if (mode !== 's2t' && mode !== 't2s') { return text; }
            var map = mode === 's2t' ? __lrS2TMap : __lrT2SMap;
            var chars = Array.from(text);
            var output = '';
            var index = 0;
            while (index < chars.length) {
              var phrases = mode === 's2t' && __lrPhraseIndex[chars[index]] || __lrEmpty;
              var matched = false;
              for (var p = 0; p < phrases.length; p++) {
                var source = phrases[p][0];
                if (index + source.length > chars.length) { continue; }
                var okay = true;
                for (var k = 0; k < source.length; k++) {
                  if (chars[index + k] !== source[k]) { okay = false; break; }
                }
                if (okay) {
                  output += phrases[p][1];
                  index += source.length;
                  matched = true;
                  break;
                }
              }
              if (!matched) {
                var c = chars[index];
                output += (map[c] || c);
                index += 1;
              }
            }
            return output;
          }
          window.__lrApplyVariant = function(mode) {
            mode = __lrModeCode(mode);
            var root = document.body || document.documentElement;
            if (!root) { return; }
            if (window.__lrVariantMode === mode) { return; }
            var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
              acceptNode: function(node) {
                var parent = node.parentElement;
                if (!parent) { return NodeFilter.FILTER_REJECT; }
                var tag = parent.tagName ? parent.tagName.toUpperCase() : '';
                if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT' || tag === 'TEXTAREA') {
                  return NodeFilter.FILTER_REJECT;
                }
                return NodeFilter.FILTER_ACCEPT;
              }
            });
            var changed = false;
            while (walker.nextNode()) {
              var node = walker.currentNode;
              if (node.__lrOriginalText === undefined) {
                node.__lrOriginalText = node.nodeValue || '';
              }
              var original = node.__lrOriginalText;
              var value = mode === 'none' ? original : __lrConvertText(original, mode);
              if (value !== node.nodeValue) { node.nodeValue = value; changed = true; }
            }
            window.__lrVariantMode = mode;
            if (changed) { try { window.dispatchEvent(new Event('resize')); } catch (e) {} }
          };

          function __lrPost(message) {
            try {
              var handlers = window.webkit && window.webkit.messageHandlers;
              if (handlers && handlers.localReaderBridge) {
                handlers.localReaderBridge.postMessage(message);
              }
            } catch (e) {}
          }

          function __lrTypeString(element) {
            var type = '';
            try {
              type = element.getAttribute('epub:type') || '';
              if (!type && element.getAttributeNS) {
                type = element.getAttributeNS('http://www.idpf.org/2007/ops', 'type') || '';
              }
            } catch (e) {}
            var role = element.getAttribute('role') || '';
            var cls = typeof element.className === 'string' ? element.className : '';
            return (' ' + type + ' ' + role + ' ' + cls + ' ').toLowerCase();
          }
          function __lrIsNoteLink(anchor) {
            if (anchor.classList.contains('duokan-footnote')) return true;
            var descriptor = __lrTypeString(anchor);
            if (/(^|\\s)(noteref|doc-noteref|footnote|endnote)(\\s|$)/.test(descriptor)) { return true; }
            var href = anchor.getAttribute('href') || '';
            if (/#(fn|footnote|endnote|note|nt|en|n)[-_]?\\d+$/i.test(href)) { return true; }
            if (/#(?:注|注释|尾注|脚注)[-_]?\\d*$/.test(href)) { return true; }
            try {
              if (anchor.closest && anchor.closest('sup') && /^#/.test(href) && href.length > 1 && href.length < 14) {
                var label = (anchor.textContent || '').trim();
                if (/^[\\d*†‡§¶\\[\\]()（）一二三四五六七八九十]+$/.test(label)) { return true; }
              }
            } catch (e) {}
            return false;
          }
          async function __lrResolveNote(anchor) {
            try {
              var href = anchor.getAttribute('href') || '';
              var hashIndex = href.indexOf('#');
              if (hashIndex < 0 || hashIndex === href.length - 1) { return ''; }
              var rawId = href.slice(hashIndex + 1);
              var id = rawId;
              try { id = decodeURIComponent(rawId); } catch (e) {}
              var pathPart = href.slice(0, hashIndex);
              var doc = document;
              if (pathPart.length > 0) {
                var targetURL = new URL(href, document.baseURI);
                if (targetURL.protocol !== location.protocol || targetURL.host !== location.host) return '';
                var response = await fetch(targetURL.href, { redirect: 'error' });
                if (!response.ok) return '';
                var html = await response.text();
                doc = new DOMParser().parseFromString(html, 'text/html');
              }
              var target = doc.getElementById(id);
              if (!target) {
                try {
                  target = doc.querySelector('[name=\"' + id.replace(/"/g, '\\\\"') + '\"]');
                } catch (e) {}
              }
              if (!target) { return ''; }
              var clone = target.cloneNode(true);
              var backlinks = clone.querySelectorAll('a[href^="#"], a[role="doc-backlink"], .footnote-back, .backlink');
              for (var i = 0; i < backlinks.length; i++) {
                var link = backlinks[i];
                var text = (link.textContent || '').trim();
                if (link.getAttribute('role') === 'doc-backlink' || /^[\\[\\]()（）\\s↩↑←]*$/.test(text) || text.length <= 3) {
                  link.remove();
                }
              }
              // Only pass text and a small set of semantic styles to native UI.
              var runs = [];
              function visit(node, bold, italic) {
                if (node.nodeType === 3) {
                  const text = node.nodeValue.replace(/\\s+/g, ' ');
                  if (text !== ' ' || runs.length && !runs[runs.length-1].text.endsWith('\\n'))
                    runs.push({ text, bold, italic });
                  return;
                }
                if (node.nodeType !== 1 || node.matches('script,style,noscript,[hidden]')) return;
                for (const child of node.childNodes)
                  visit(child, bold || node.matches('b,strong'), italic || node.matches('i,em'));
                if (node.matches('br,p,li,div,blockquote') && runs.length &&
                    !runs[runs.length-1].text.endsWith('\\n')) runs.push({text:'\\n'});
              }
              visit(clone, false, false);
              if (runs.length && runs[runs.length-1].text === '\\n') runs.pop();
              return { runs, text:runs.map(run => run.text).join('').trim() };
            } catch (e) {
              return '';
            }
          }
          function __lrIsFootnoteImage(img) {
            try {
              if (img.closest('a.duokan-footnote')) { return true; }
              if (img.closest('a[role~="doc-noteref"]')) { return true; }
              try {
                if (img.closest('a[*|type~="noteref"]')) { return true; }
              } catch (e) {}
            } catch (e) {}
            return false;
          }
          function __lrImageCaption(img) {
            try {
              var host = img.closest('.duokan-image-single,.duokan-image-gallery-cell,figure');
              if (!host) { return ''; }
              return Array.from(host.querySelectorAll(
                '.duokan-image-maintitle,.duokan-image-subtitle,figcaption'
              ), function(node) {
                return (node.textContent || '').trim();
              }).filter(Boolean).join('\\n');
            } catch (e) {
              return '';
            }
          }
          function __lrGalleryItems(clicked) {
            var items = [];
            var clickedIndex = -1;
            try {
              var nodes = document.body ? document.body.querySelectorAll('img') : [];
              for (var i = 0; i < nodes.length && items.length < 30; i++) {
                var img = nodes[i];
                try {
                  if (__lrIsFootnoteImage(img)) { continue; }
                  var rect = img.getBoundingClientRect();
                  var width = img.naturalWidth || img.width || rect.width;
                  var height = img.naturalHeight || img.height || rect.height;
                  if (width < 48 || height < 48) { continue; }
                  var style = getComputedStyle(img);
                  if (style.display === 'none' || style.visibility === 'hidden') { continue; }
                  var src = img.currentSrc || img.src || '';
                  if (!src) { continue; }
                  if (img === clicked) { clickedIndex = items.length; }
                  items.push({
                    src: src,
                    caption: __lrImageCaption(img),
                    alt: img.getAttribute('alt') || ''
                  });
                } catch (e) {}
              }
            } catch (e) {}
            return { items: items, index: clickedIndex >= 0 ? clickedIndex : 0 };
          }
          function __lrImagePayload(image) {
            try {
              var width = image.naturalWidth || image.width || 0;
              var height = image.naturalHeight || image.height || 0;
              if (width < 48 || height < 48) { return null; }
              var maxSide = 1800;
              var scale = Math.min(1, maxSide / Math.max(width, height));
              var canvasWidth = Math.max(1, Math.round(width * scale));
              var canvasHeight = Math.max(1, Math.round(height * scale));
              var canvas = document.createElement('canvas');
              canvas.width = canvasWidth;
              canvas.height = canvasHeight;
              var context = canvas.getContext('2d');
              context.drawImage(image, 0, 0, canvasWidth, canvasHeight);
              var data = canvas.toDataURL('image/png');
              if (data.length > 2200000) {
                context.globalCompositeOperation = 'destination-over';
                context.fillStyle = '#ffffff';
                context.fillRect(0, 0, canvasWidth, canvasHeight);
                data = canvas.toDataURL('image/jpeg', 0.88);
              }
              return { type: 'image', dataURL: data, src: image.currentSrc || image.src || '', alt: image.getAttribute('alt') || '' };
            } catch (e) {
              return { type: 'image', dataURL: '', src: image.currentSrc || image.src || '', alt: image.getAttribute('alt') || '' };
            }
          }
          document.addEventListener('click', function(event) {
            var target = event.target;
            if (!target) { return; }
            if (target.nodeType !== 1) { target = target.parentElement; }
            if (!target) { return; }
            var anchor = target.closest ? target.closest('a[href]') : null;
            if (anchor && __lrIsNoteLink(anchor)) {
              event.preventDefault();
              event.stopImmediatePropagation();
              event.stopPropagation();
              var href = anchor.getAttribute('href') || '';
              Promise.resolve(__lrResolveNote(anchor)).then(function(note) {
                __lrPost({
                  type: 'footnote',
                  label: (anchor.textContent || '').replace(/\\s+/g, ' ').trim(),
                  href: href,
                  text: note.text || anchor.getAttribute('alt') || anchor.title || '',
                  runs: note.runs || []
                });
              });
              return;
            }
            if (anchor) return;
            var image = target.closest('img');
            const figure = target.closest('.duokan-image-single,.duokan-image-gallery-cell');
            if (!image && figure) image = figure.querySelector('img');
            if (image) {
              var payload = __lrImagePayload(image);
              if (payload) {
                if (figure) payload.caption = Array.from(figure.querySelectorAll(
                  '.duokan-image-maintitle,.duokan-image-subtitle,figcaption'
                ), node => node.textContent.trim()).join('\\n');
                var gallery = __lrGalleryItems(image);
                payload.items = gallery.items;
                payload.index = gallery.index;
                event.preventDefault();
                event.stopImmediatePropagation();
                event.stopPropagation();
                __lrPost(payload);
              }
            }
          }, true);

          function __lrReady() {
            __lrPost({ type: 'ready', href: location.href || '', title: document.title || '' });
          }
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', __lrReady);
          } else {
            __lrReady();
          }
          window.addEventListener('load', __lrReady, { once: true });
          setTimeout(__lrReady, 250);
          try {
            if (__lrInitialMode !== 'none') { window.__lrApplyVariant(__lrInitialMode); }
          } catch (e) {}
        })();
        """
    }

    private static func escapeForJS(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
