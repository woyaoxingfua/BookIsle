import Foundation

/// WebKit user script injected into every Readium EPUB spread. It handles:
/// 1. local Simplified/Traditional DOM conversion (non-destructive, restorable)
/// 2. footnote/endnote link interception with inline preview payloads
/// 3. body illustration taps for the native full-screen zoom viewer
enum EPUBReaderScript {
    static let messageHandlerName = "localReaderBridge"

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
                var targetURL = new URL(href, document.baseURI).href;
                var response = await fetch(targetURL);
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
              var content = (clone.textContent || '').replace(/\\s+/g, ' ').trim();
              return content;
            } catch (e) {
              return '';
            }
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
              Promise.resolve(__lrResolveNote(anchor)).then(function(text) {
                __lrPost({
                  type: 'footnote',
                  label: (anchor.textContent || '').replace(/\\s+/g, ' ').trim(),
                  href: href,
                  text: text || ''
                });
              });
              return;
            }
            var image = target.tagName === 'IMG' ? target : (target.closest ? target.closest('img') : null);
            if (image) {
              var payload = __lrImagePayload(image);
              if (payload) {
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
