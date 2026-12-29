// 暗夜透明黑线图检测、图片纵横比修复与宽表格滚动，批量先读后写避免回流抖动。
(() => {
  if (window.__lrMediaFixer) return;

  let currentBody = null;
  let currentHorizontal = null;
  let mediaStyleInjected = false;

  function getContentImages(body) {
    const analyzer = window.__lrPageAnalyzer;
    if (analyzer && typeof analyzer.queryContentImages === 'function') {
      return analyzer.queryContentImages(body);
    }
    if (!body) return [];
    let images;
    try {
      images = body.querySelectorAll(
        'img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img)');
    } catch (_) {
      try {
        images = body.querySelectorAll(
          'img:not(a.duokan-footnote img, a[role~="doc-noteref"] img)');
      } catch (_) {
        images = body.querySelectorAll('img');
      }
    }
    return Array.from(images).filter(img => {
      try {
        if (img.closest('a.duokan-footnote')) return false;
        if (img.closest('a[role~="doc-noteref"]')) return false;
        try {
          if (img.closest('a[*|type~="noteref"]')) return false;
        } catch (_) {}
      } catch (_) {}
      return true;
    });
  }

  function run(ctx) {
    const context = ctx || {};
    const body = context.body || document.body;
    if (body) currentBody = body;
    currentHorizontal = context.horizontal !== undefined
      ? context.horizontal
      : body ? getComputedStyle(body).writingMode === 'horizontal-tb' : null;
    if (!document.head || mediaStyleInjected) return;
    mediaStyleInjected = true;
    if (document.head.querySelector('style[data-lr-media-fixer]')) return;
    const style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
    style.setAttribute('data-lr-media-fixer', '');
    style.textContent = `
      :root[style*="readium-night-on"] body:not([data-lr-art]) img[data-lr-dark-ink] {
        filter: invert(0.88) hue-rotate(180deg);
      }
      body:not([data-lr-art]) img[data-lr-aspect-fix] { height:auto !important; }
      body:not([data-lr-art]) table[data-lr-wide-table] {
        display:block !important; overflow-x:auto !important; -webkit-overflow-scrolling:touch;
        max-width:100% !important; break-inside:avoid; -webkit-column-break-inside:avoid;
      }
    `;
    document.head.appendChild(style);
  }

  function markDarkInkImages() {
    try {
      const body = currentBody || document.body;
      if (!body || body.hasAttribute('data-lr-art')) return;
      for (const img of getContentImages(body)) {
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
    const body = currentBody || document.body;
    if (!body || !document.head) return;
    markDarkInkImages();

    // 先批量清理旧标记以获得未修复前的真实布局，再统一读取。
    const oldAspect = Array.from(body.querySelectorAll('img[data-lr-aspect-fix]'));
    const oldTables = Array.from(body.querySelectorAll('table[data-lr-wide-table]'));
    for (const img of oldAspect) img.removeAttribute('data-lr-aspect-fix');
    for (const table of oldTables) table.removeAttribute('data-lr-wide-table');
    if (body.hasAttribute('data-lr-art')) return;

    const needAspectFix = new Set();
    for (const img of getContentImages(body)) {
      if (!img.complete || img.naturalWidth <= 0 || img.naturalHeight <= 0) continue;
      const rect = img.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) continue;
      const displayed = rect.width / rect.height;
      const natural = img.naturalWidth / img.naturalHeight;
      if (Math.abs(displayed / natural - 1) > 0.1) needAspectFix.add(img);
    }

    const horizontal = currentHorizontal !== null
      ? currentHorizontal
      : getComputedStyle(body).writingMode === 'horizontal-tb';
    const needWideTable = new Set();
    if (horizontal) {
      const rootStyle = document.documentElement.style.cssText || '';
      if (!rootStyle.includes('readium-scroll-on')) {
        const bodyStyle = getComputedStyle(body);
        let lineWidth = body.clientWidth -
          (parseFloat(bodyStyle.paddingLeft) || 0) - (parseFloat(bodyStyle.paddingRight) || 0);
        if (!(lineWidth > 0)) lineWidth = document.documentElement.clientWidth;
        if (lineWidth > 0) {
          for (const table of body.querySelectorAll('table')) {
            const cs = getComputedStyle(table);
            if (cs.display === 'none' || !table.rows.length) continue;
            let ancestor = table.parentElement ? table.parentElement.closest('table') : null;
            let nestedInWide = false;
            while (ancestor) {
              if (needWideTable.has(ancestor) || ancestor.hasAttribute('data-lr-wide-table')) {
                nestedInWide = true;
                break;
              }
              ancestor = ancestor.parentElement ? ancestor.parentElement.closest('table') : null;
            }
            if (nestedInWide) continue;
            const rect = table.getBoundingClientRect();
            if (rect.width <= 0 && rect.height <= 0) continue;
            if (Math.max(table.scrollWidth, rect.width) > lineWidth + 1) {
              needWideTable.add(table);
            }
          }
        }
      }
    }

    // 写阶段统一批量更新，避免读写交错触发 Layout Thrashing。
    for (const img of needAspectFix) img.setAttribute('data-lr-aspect-fix', '');
    for (const table of needWideTable) table.setAttribute('data-lr-wide-table', '');
  }

  window.__lrMediaFixer = Object.freeze({ run, markDarkInkImages, fixMediaLayout });
})();
