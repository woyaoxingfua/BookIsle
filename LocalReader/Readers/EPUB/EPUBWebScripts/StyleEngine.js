// In-place typography updater for the reader's EPUB documents.
// Kinds: prose (applyProse), fontOverride (applyFontOverride), pureLayout (applyPureLayout).
(() => {
  if (window.__lrStyleEngine) return;

  let styleEl = null;
  let pendingConfig = null;
  let loadBound = false;
  let activeKind = 'none';

  function setCompatHandles(kind, el) {
    window.__lrProseStyle = kind === 'prose' ? el : null;
    window.__lrFontOverrideStyle = kind === 'fontOverride' ? el : null;
    window.__lrPureLayoutStyle = kind === 'pureLayout' ? el : null;
  }

  function flushPending() {
    loadBound = false;
    const next = pendingConfig;
    pendingConfig = null;
    if (next) apply(next);
  }

  function schedulePending(config) {
    pendingConfig = config;
    if (!loadBound) {
      loadBound = true;
      window.addEventListener('load', flushPending, { once: true });
    }
  }

  function clear() {
    pendingConfig = null;
    const hadStyle = activeKind !== 'none' || Boolean(styleEl && styleEl.isConnected);
    if (styleEl && styleEl.parentNode) styleEl.remove();
    activeKind = 'none';
    setCompatHandles('none', null);
    document.body?.querySelectorAll('[data-lr-prose-div]').forEach(el => el.removeAttribute('data-lr-prose-div'));
    document.body?.querySelectorAll('[data-lr-content-bg]').forEach(el => el.removeAttribute('data-lr-content-bg'));
    if (hadStyle) {
      try { window.dispatchEvent(new Event('resize')); } catch (_) {}
    }
    return hadStyle;
  }

  function apply(config) {
    if (!config || config.kind === 'none' || !config.css) {
      return clear();
    }
    const body = document.body;
    if (!document.head || !body) {
      schedulePending(config);
      return false;
    }
    if (body.hasAttribute('data-lr-art')) {
      return clear();
    }
    const pure = config.kind === 'pureLayout';
    if (document.readyState !== 'complete' &&
        ((pure && !/[^\s\u200b-\u200d\ufeff]/.test(body.innerText || '')) ||
         Array.from(document.querySelectorAll('link[rel~="stylesheet" i]')).some(l => !l.sheet && !l.disabled))) {
      schedulePending(config);
      return false;
    }
    pendingConfig = null;

    for (const viewport of document.querySelectorAll('meta[name="viewport" i]')) {
      if (/(?:width|height)\s*=\s*[0-9]/i.test(viewport.content || '')) {
        return clear();
      }
    }
    if (getComputedStyle(body).writingMode !== 'horizontal-tb') {
      return clear();
    }
    window.__lrPageAnalyzer?.markDisplayText(body);
    if (pure) {
      // Do not erase an undecoded standalone plate while artwork waits for onload.
      if (window.__lrPageAnalyzer?.standaloneBackground(body)) {
        return clear();
      }
      window.__lrPageAnalyzer?.markContentBackgrounds(body);
    } else {
      for (const el of body.querySelectorAll('[data-lr-content-bg]')) el.removeAttribute('data-lr-content-bg');
    }

    for (const div of body.querySelectorAll('[data-lr-prose-div]')) div.removeAttribute('data-lr-prose-div');
    let excluded = config.excluded || '';
    let media = config.media || '';
    try { body.matches(excluded); }
    catch (_) { excluded = excluded.split(',').filter(s => !s.includes('[*|')).join(','); }
    try { body.matches(media); }
    catch (_) { media = media.replace(', a[*|type~="noteref"] img', ''); }
    const blocks = 'p,div,h1,h2,h3,h4,h5,h6,ul,ol,li,dl,table,blockquote,pre,hr,figure,section,article,aside,nav,header,footer,main,form,details';
    for (const div of body.querySelectorAll('div')) {
      if (div.closest('[data-lr-opening], a, button') || (excluded && div.closest(excluded))) continue;
      if (div.querySelector(blocks) || (media && div.querySelector(media))) continue;
      if (/[^\s\u200b-\u200d\ufeff]/.test(div.textContent || '')) div.setAttribute('data-lr-prose-div', '');
    }

    const wasConnected = Boolean(styleEl && styleEl.isConnected);
    if (!styleEl) {
      styleEl = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
      styleEl.id = 'lr-typography-style';
    }
    if (styleEl.parentNode !== document.head || document.head.lastElementChild !== styleEl) {
      document.head.appendChild(styleEl);
    }
    const changed = activeKind !== config.kind || styleEl.textContent !== config.css || !wasConnected;
    if (styleEl.textContent !== config.css) styleEl.textContent = config.css;
    activeKind = config.kind;
    setCompatHandles(activeKind, styleEl);
    if (changed) {
      try { window.dispatchEvent(new Event('resize')); } catch (_) {}
    }
    return changed;
  }

  window.__lrStyleEngine = Object.freeze({ apply, clear });
})();
