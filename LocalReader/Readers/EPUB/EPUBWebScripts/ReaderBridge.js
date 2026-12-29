(function() {
  if (window.__localReaderBridgeInstalled) { return; }
  window.__localReaderBridgeInstalled = true;
  /*__LR_RUNTIME__*/

  function __lrModeCode(mode) {
    if (mode === 's2t' || mode === 'simplifiedToTraditional') { return 's2t'; }
    if (mode === 't2s' || mode === 'traditionalToSimplified') { return 't2s'; }
    return 'none';
  }
  var __lrInitialMode = __lrModeCode('__LR_MODE__');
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
    if (/(^|\s)(noteref|doc-noteref|footnote|endnote)(\s|$)/.test(descriptor)) { return true; }
    var href = anchor.getAttribute('href') || '';
    if (/#(fn|footnote|endnote|note|nt|en|n)[-_]?\d+$/i.test(href)) { return true; }
    if (/#(?:注|注释|尾注|脚注)[-_]?\d*$/.test(href)) { return true; }
    try {
      if (anchor.closest && anchor.closest('sup') && /^#/.test(href) && href.length > 1 && href.length < 14) {
        var label = (anchor.textContent || '').trim();
        if (/^[\d*†‡§¶\[\]()（）一二三四五六七八九十]+$/.test(label)) { return true; }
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
          target = doc.querySelector('[name="' + id.replace(/"/g, '\\"') + '"]');
        } catch (e) {}
      }
      if (!target) { return ''; }
      function isBacklinkAnchor(link) {
        return Boolean(link && link.matches &&
          link.matches('a[href^="#"], a[role="doc-backlink"], .footnote-back, .backlink'));
      }
      function shouldStripBacklink(link) {
        var text = (link.textContent || '').trim();
        return link.getAttribute('role') === 'doc-backlink' ||
          /^[\[\]()（）\s↩↑←]*$/.test(text) || text.length <= 3;
      }
      function extractNote(node) {
        if (!node) { return { runs: [], text: '' }; }
        var clone = node.cloneNode(true);
        // 克隆节点自身即为仅回链锚点时，不视为有效脚注文本。
        if (isBacklinkAnchor(clone) && shouldStripBacklink(clone)) {
          return { runs: [], text: '' };
        }
        var backlinks = clone.querySelectorAll('a[href^="#"], a[role="doc-backlink"], .footnote-back, .backlink');
        for (var j = 0; j < backlinks.length; j++) {
          var link = backlinks[j];
          if (shouldStripBacklink(link)) {
            link.remove();
          }
        }
        // Only pass text and a small set of semantic styles to native UI.
        var runs = [];
        function visit(node, bold, italic) {
          if (node.nodeType === 3) {
            const text = node.nodeValue.replace(/\s+/g, ' ');
            if (text !== ' ' || runs.length && !runs[runs.length-1].text.endsWith('\n'))
              runs.push({ text, bold, italic });
            return;
          }
          if (node.nodeType !== 1 || node.matches('script,style,noscript,[hidden]')) return;
          for (const child of node.childNodes)
            visit(child, bold || node.matches('b,strong'), italic || node.matches('i,em'));
          if (node.matches('br,p,li,div,blockquote') && runs.length &&
              !runs[runs.length-1].text.endsWith('\n')) runs.push({text:'\n'});
        }
        visit(clone, false, false);
        if (runs.length && runs[runs.length-1].text === '\n') runs.pop();
        return { runs: runs, text: runs.map(run => run.text).join('').trim() };
      }
      var direct = extractNote(target);
      if (direct.text) { return direct; }
      var unsafeStructure = 'h1,h2,h3,h4,h5,h6,section,article,nav';
      // 空锚点或仅回链锚点：优先取最近的语义容器。
      var container = target.closest ? target.closest('li, aside, dd, p') : null;
      if (container && !(container.querySelector && container.querySelector(unsafeStructure))) {
        var containerNote = extractNote(container);
        if (containerNote.text) { return containerNote; }
      }
      // 其次取无块级子元素的叶级父 div。
      var parentDiv = target.closest ? target.closest('div') : null;
      if (parentDiv && !(parentDiv.querySelector && parentDiv.querySelector(
          'h1,h2,h3,h4,h5,h6,section,article,nav,p,div,table,ul,ol,dl,blockquote,pre,figure'))) {
        var divNote = extractNote(parentDiv);
        if (divNote.text) { return divNote; }
      }
      // 最后检查紧邻的非空白后继兄弟节点，仅接受安全单块以免吞并章节。
      var next = target.nextSibling;
      while (next && next.nodeType === 3 && !(next.nodeValue || '').trim()) {
        next = next.nextSibling;
      }
      if (next && next.nodeType === 1) {
        var nextTag = next.localName ? next.localName.toLowerCase() : '';
        var safeNext = nextTag === 'p' || nextTag === 'li' || nextTag === 'aside' ||
          nextTag === 'dd' || nextTag === 'blockquote';
        if (nextTag === 'div') {
          safeNext = !next.querySelector(
            'h1,h2,h3,h4,h5,h6,section,article,nav,table,ul,ol,dl,figure') &&
            next.querySelectorAll('p,div,blockquote,pre,li,aside,dd,header,footer,main,form,hr').length <= 1;
        }
        if (safeNext) {
          var siblingNote = extractNote(next);
          if (siblingNote.text) { return siblingNote; }
        }
      }
      return '';
    } catch (e) {
      return '';
    }
  }
  function __lrIsFootnoteImage(img) {
    var analyzer = window.__lrPageAnalyzer;
    if (analyzer && typeof analyzer.isFootnoteImage === 'function') {
      return analyzer.isFootnoteImage(img);
    }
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
      }).filter(Boolean).join('\n');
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
      var src = image.currentSrc || image.src || '';
      var alt = image.getAttribute('alt') || '';
      var docHref = location.href || '';
      if (src.indexOf('data:image/') === 0) {
        return { type: 'image', dataURL: src, src: src, documentHref: docHref, alt: alt };
      }
      try {
        var url = new URL(src, document.baseURI);
        if (url.protocol !== 'data:' && url.protocol !== 'blob:' &&
            url.protocol === location.protocol && url.host === location.host) {
          // 同源书内图片交给原生侧按路径无损读取，跳过 Canvas 同步重编码。
          return { type: 'image', dataURL: '', src: src, documentHref: docHref, alt: alt };
        }
      } catch (e) {}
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
      return { type: 'image', dataURL: data, src: src, documentHref: docHref, alt: alt };
    } catch (e) {
      return { type: 'image', dataURL: '', src: image.currentSrc || image.src || '', documentHref: location.href || '', alt: image.getAttribute('alt') || '' };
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
          label: (anchor.textContent || '').replace(/\s+/g, ' ').trim(),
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
        ), node => node.textContent.trim()).join('\n');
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

  var __lrLastReadyHref = '';
  function __lrReady() {
    var href = location.href || '';
    if (href === __lrLastReadyHref && __lrLastReadyHref !== '') { return; }
    __lrLastReadyHref = href;
    __lrPost({ type: 'ready', href: href, title: document.title || '' });
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', __lrReady);
  } else {
    __lrReady();
  }
  window.addEventListener('load', __lrReady, { once: true });
  try {
    if (__lrInitialMode !== 'none') { window.__lrApplyVariant(__lrInitialMode); }
  } catch (e) {}
})();
