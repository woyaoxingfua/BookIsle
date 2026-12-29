// 单一外部样式表就绪等待与统一 rAF 防抖调度。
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
  const writingMode = getComputedStyle(body).writingMode;
  const horizontal = writingMode === 'horizontal-tb';
  const vertical = writingMode === 'vertical-rl';
  const chinese = (horizontal || vertical) && (body.matches(':lang(zh)') ||
    (!body.closest('[lang],[*|lang]') && /[\u3400-\u9fff]{6}/.test(body.textContent.slice(0,1200))));
  const ctx = { body, horizontal, vertical, chinese, create, isBlank, firstVisibleChild };

  window.__lrDuokanCompat?.run(ctx);
  window.__lrTypographyEnhance?.run(ctx);
  window.__lrMediaFixer?.run(ctx);

  let layoutRaf = 0;
  let loadQueued = false;
  function runLayoutPass() {
    window.__lrDuokanCompat?.updateGutters?.();
    window.__lrMediaFixer?.fixMediaLayout?.();
    window.__lrTypographyEnhance?.trimTrailingBlankPage?.();
  }
  function scheduleLayout() {
    if (layoutRaf) cancelAnimationFrame(layoutRaf);
    layoutRaf = requestAnimationFrame(() => {
      layoutRaf = 0;
      runLayoutPass();
    });
  }
  // 图片解码事件合并到微任务执行：既避免多图同时加载重复回流，也不依赖未挂载 WebView 不触发的 rAF。
  function onImageLoad() {
    if (loadQueued) return;
    loadQueued = true;
    queueMicrotask(() => {
      loadQueued = false;
      runLayoutPass();
    });
  }
  window.__lrPageCoordinator = Object.freeze({ scheduleLayout });

  // 同步测量路径在首帧前读取一次 DOM。
  window.__lrTypographyEnhance?.trimTrailingBlankPage?.();
  window.__lrMediaFixer?.fixMediaLayout?.();
  scheduleLayout();
  window.addEventListener('resize', scheduleLayout);
  for (const image of body.querySelectorAll('img')) {
    if (!image.complete) {
      image.addEventListener('load', onImageLoad, { once: true });
    }
  }
})();
