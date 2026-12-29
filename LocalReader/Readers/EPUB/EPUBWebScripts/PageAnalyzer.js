// Inspect the publisher's DOM before applying reader styles. No wrapping, reparenting or requests.
(() => {
  const hostSelector = 'div,section,main,figure,article,[role="img"]';
  const interactive = 'a,button,input,textarea,select,video,audio,canvas,object,iframe,math,nav,form,script,details,summary,area,[tabindex],[contenteditable],[onclick],[role="link"],[role="button"]';
  const blank = text => !/[^\s\u200b-\u200d\ufeff]/.test(text || '');
  const urlOf = css => {
    // Computed style serializes a URL in quotes. Do not guess at multiple layers or gradients.
    const match = /^url\((?:"([^"]+)"|'([^']+)'|([^"'()\s]+))\)$/.exec(css);
    return match && (match[1] || match[2] || match[3]);
  };
  const hasGeneratedContent = el => ['::before', '::after'].some(pseudo => {
    const value = getComputedStyle(el, pseudo).content;
    return value && !['none', 'normal', '""', "''"].includes(value);
  });

  // Visibility of ancestors matters for hidden placeholders. Treat visibility:hidden
  // conservatively because a descendant can explicitly restore visibility.
  function displayed(el) {
    for (let node = el; node; node = node.parentElement) {
      if (getComputedStyle(node).display === 'none') return false;
    }
    return true;
  }

  // A visible caption disqualifies a plate. Accessible SVG metadata does not.
  function hasTextOutsideArtwork(body) {
    const walker = document.createTreeWalker(body, NodeFilter.SHOW_TEXT);
    for (let node; (node = walker.nextNode()); ) {
      if (blank(node.nodeValue)) continue;
      const parent = node.parentElement;
      if (parent.closest('style,script,svg title,svg desc,svg metadata,svg defs')) continue;
      if (displayed(parent)) return true;
    }
    return false;
  }

  function standaloneBackground(body) {
    if (!body || body.hasAttribute('data-lr-art') || !blank(body.innerText)) return null;
    const writingMode = getComputedStyle(body).writingMode;
    if (writingMode !== 'horizontal-tb' && writingMode !== 'vertical-rl') return null;
    let found = null;
    const walker = document.createTreeWalker(body, NodeFilter.SHOW_ELEMENT, {
      acceptNode: el => getComputedStyle(el).display === 'none'
        ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    });
    // Bound style work for malformed empty documents. Skip hidden subtrees entirely.
    let budget = 128;
    for (let el = body; el; el = walker.nextNode()) {
      const style = getComputedStyle(el);
      if (--budget < 0 || style.visibility !== 'visible' || style.opacity === '0' ||
          el.matches(interactive + ',hr,img,svg,picture,figcaption,caption') ||
          hasGeneratedContent(el)) return null;
      if (el !== body && ['Top', 'Right', 'Bottom', 'Left'].some(side =>
          parseFloat(style['border' + side + 'Width']) > 0)) return null;
      if (style.backgroundImage === 'none') continue;
      const url = urlOf(style.backgroundImage);
      if (el.closest('[aria-hidden="true"]') || !url || found || (el !== body && !el.matches(hostSelector))) return null;
      found = { host: el, url };
    }
    return found;
  }

  // Only protect plausible content plates. A background behind ordinary prose
  // remains decoration. Read all geometry before marking to avoid layout thrashing.
  function markContentBackgrounds(body) {
    if (!body || body.hasAttribute('data-lr-art')) return;
    const keep = [];
    for (const el of body.querySelectorAll(hostSelector)) {
      const style = getComputedStyle(el);
      if (style.backgroundImage === 'none' || !urlOf(style.backgroundImage) ||
          el.closest('[aria-hidden="true"]') ||
          style.visibility !== 'visible' || !displayed(el) || !blank(el.innerText) ||
          el.querySelector('img,svg,picture,video,canvas')) continue;
      const box = el.getBoundingClientRect();
      if (el.matches('[role="img"],figure') || el.closest('figure') ||
          (style.backgroundRepeat === 'no-repeat' && box.width >= Math.min(160, innerWidth * 0.5) && box.height >= 100)) keep.push(el);
    }
    for (const el of keep) el.setAttribute('data-lr-content-bg', '');
  }

  // Unknown class names are common. Preserve short display lines when the
  // publisher also supplied a strong heading cue. Never infer from length alone.
  function markDisplayText(body) {
    if (!body || body.hasAttribute('data-lr-art')) return;
    const labels = [];
    for (const el of body.querySelectorAll('p[class],div[class],p[style],div[style]')) {
      if (el.childElementCount > 4 || el.querySelector('div,p,section,article,figure,table')) continue;
      const text = el.textContent.trim();
      if (!text || text.length > 64) continue;
      const cs = getComputedStyle(el);
      if (cs.textAlign === 'center' &&
          (parseInt(cs.fontWeight, 10) >= 600 ||
           parseFloat(cs.fontSize) >= 1.2 * parseFloat(getComputedStyle(el.parentElement).fontSize))) {
        labels.push(el);
      }
    }
    for (const el of labels) el.setAttribute('data-lr-display-text', '');
  }

  // 统一识别脚注图标，供图片分析与点击交互复用。
  function isFootnoteImage(img) {
    if (!img || !img.closest) return false;
    try {
      if (img.closest('a.duokan-footnote')) return true;
      if (img.closest('a[role~="doc-noteref"]')) return true;
      try {
        if (img.closest('a[*|type~="noteref"]')) return true;
      } catch (_) {}
    } catch (_) {}
    return false;
  }

  // 返回正文内容图片；命名空间选择器异常时降级选择器并过滤脚注图标。
  function queryContentImages(root) {
    if (!root) return [];
    let images;
    try {
      images = root.querySelectorAll(
        'img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img)');
    } catch (_) {
      try {
        images = root.querySelectorAll(
          'img:not(a.duokan-footnote img, a[role~="doc-noteref"] img)');
      } catch (_) {
        images = root.querySelectorAll('img');
      }
    }
    return Array.from(images).filter(img => !isFootnoteImage(img));
  }

  window.__lrPageAnalyzer = Object.freeze({
    hasTextOutsideArtwork,
    markDisplayText,
    displayed,
    standaloneBackground,
    markContentBackgrounds,
    isFootnoteImage,
    queryContentImages
  });
})();
