"""Offline WebKit smoke matrix for the production EPUB page scripts.

Run with Python 3.10+, Playwright and its WebKit browser already installed.
Uses synthetic HTML only. Pure layout's Swift-generated CSS is covered by XCTest.
"""
import base64
import struct
import zlib
from itertools import product
from pathlib import Path

from playwright.sync_api import sync_playwright


SCRIPTS = Path(__file__).resolve().parents[1] / "LocalReader/Readers/EPUB/EPUBWebScripts"
VIEWPORTS = [(390, 800), (844, 390)]
THEMES = {
    "day": "",
    "night": "--USER__appearance:readium-night-on;--USER__backgroundColor:#181818",
    "sepia": "--USER__appearance:readium-sepia-on;--USER__backgroundColor:#efe5cc",
}


def data_uri(mime, data):
    payload = base64.b64encode(data).decode()
    return f"data:{mime};base64,{payload}"


def png():
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    header = struct.pack(">IIBBBBB", 400, 600, 8, 2, 0, 0, 0)
    pixels = (b"\0" + b"\xff\x80\x00" * 400) * 600
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))


IMAGE = data_uri("image/png", png())
CSS = f'.plate{{min-height:240px;background:url("{IMAGE}") center / contain no-repeat}}'
PLATE = '<div class="plate"></div>'
NESTED = f'<main><section>{PLATE}</section></main>'
HIDDEN = f'<aside hidden>隐藏标题<img src="{IMAGE}"></aside>'
CASES = {
    "hidden_sibling": f'<main><img id="hero" src="{IMAGE}"></main>' + HIDDEN,
    "two_images": f'<img src="{IMAGE}"><img src="{IMAGE}">',
    "image_caption": f'<figure><img src="{IMAGE}"><figcaption>说明</figcaption></figure>',
    "late_link": NESTED,
    "simple": PLATE,
    "nested": NESTED,
    "hidden": NESTED + HIDDEN,
    "late": '<div>' * 5 + PLATE + '</div>' * 5,
    "caption": f'<figure>{PLATE}<figcaption>图注</figcaption></figure>',
    "link": f'<a href="#next" style="display:block">{PLATE}</a>',
    "multiple": PLATE * 2,
    "mixed": NESTED + '<p class="plate">正文</p>',
    "rule": '<hr>' + PLATE,
    "generated": '<style>.plate::before{content:"标题"}</style>' + PLATE,
}
STANDALONE = {"simple", "nested", "hidden", "late"}


def load_scripts():
    parts = [(SCRIPTS / f"{name}.js").read_text(encoding="utf-8")
             for name in ("PageAnalyzer", "DuokanCompat", "TypographyEnhance", "MediaFixer", "PageCoordinator", "Artwork")]
    return "\n;\n".join(parts).replace("__LR_VARIANTS__", "[]").replace("__LR_FILL__", "true")


def check(page, scripts, theme, case):
    # Run after all elements are parsed but before window.load. Remove the harness
    # script itself so publisher-script safety guards see only the test fixture.
    css = "" if case == "late" else CSS
    late = f'<style>{CSS}</style>' if case == "late" else ""
    if case == "late_link":
        late = '<a href="#next" style="display:block;width:40px;height:40px"></a>'
    html = f"""<!doctype html><html lang="zh" style="{THEMES[theme]}">
        <head><meta charset="utf-8"><style>body{{margin:0}}{css}</style></head>
        <body>{CASES[case]}<script>document.currentScript.remove();
        {scripts}
        </script>{late}</body></html>"""
    page.goto(data_uri("text/html", html.encode()))
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
    if case == "hidden_sibling":
        page.wait_for_function("document.querySelector('#hero').naturalWidth === 400", timeout=2000)
        if not page.evaluate("""() => document.body.dataset.lrArt === 'image' &&
                document.querySelector('#hero').getBoundingClientRect().height === innerHeight &&
                getComputedStyle(document.querySelector('aside')).display === 'none'"""):
            raise AssertionError("visible plate lost or hidden sibling exposed")
    elif case in STANDALONE:
        page.wait_for_function("!!document.querySelector('body > img[data-lr-frame]')", timeout=2000)
        for fill in (True, False):
            result = page.evaluate("""fill => {
                window.__lrSetArtworkFill(fill);
                const frames = document.querySelectorAll('body > img[data-lr-frame]');
                const img = frames[0], rect = img.getBoundingClientRect(), css = getComputedStyle(img);
                return [document.body.dataset.lrArt, frames.length, img.naturalWidth,
                    Math.round(rect.width - innerWidth), Math.round(rect.height - innerHeight),
                    Math.round(rect.x), Math.round(rect.y), css.objectFit, css.objectPosition,
                    css.mixBlendMode];
            }""", fill)
            expected = ["background", 1, 400, 0, 0, 0, 0, "cover" if fill else "contain", "50% 50%", "normal"]
            if result != expected:
                raise AssertionError(result)
    else:
        safe = page.evaluate("""() => {
            const visible = el => el.getBoundingClientRect().height > 0;
            return !document.body.hasAttribute('data-lr-art') && !document.querySelector('[data-lr-frame]')
                && [...document.querySelectorAll('.plate')].every(el =>
                    visible(el) && getComputedStyle(el).backgroundImage !== 'none')
                && [...document.querySelectorAll('a,figcaption,p,hr,img')].every(visible);
        }""")
        if not safe:
            raise AssertionError("publisher content hidden or replaced")
        if case == "mixed":
            marked = page.evaluate("""() => {
                window.__lrPageAnalyzer.markContentBackgrounds(document.body);
                return [...document.querySelectorAll('.plate')].map(el => el.hasAttribute('data-lr-content-bg'));
            }""")
            if marked != [True, False]:
                raise AssertionError(marked)


def style_scripts():
    parts = [(SCRIPTS / f"{name}.js").read_text(encoding="utf-8")
             for name in ("PageAnalyzer", "DuokanCompat", "TypographyEnhance", "MediaFixer", "PageCoordinator", "StyleEngine", "Artwork")]
    return "\n;\n".join(parts).replace("__LR_VARIANTS__", "[]").replace("__LR_FILL__", "true")


def check_style_engine_hot_swap(page):
    scripts = style_scripts()
    html = f"""<!doctype html><html lang="zh"><head><meta charset="utf-8">
    <style>
    body {{ margin: 0; font: 15px/1.4 serif; }}
    p {{ margin: 0 }}
    #box {{ width: 200px; height: 120px; background: url("{IMAGE}") center / contain no-repeat; }}
    figcaption {{ font-size: 12px }}
    .poem p {{ text-align: center }}
    </style></head><body>
    <p id="prose">正文段落</p>
    <div id="leaf">独立正文</div>
    <div class="title">章标题</div>
    <div class="poem"><p id="poem">诗句一</p></div>
    <figure id="figure"><img id="pic" src="{IMAGE}" alt="图"><figcaption id="caption">图注</figcaption></figure>
    <div id="box" role="img" aria-label="插图"></div>
    <script>document.currentScript.remove();
    {scripts}
    </script></body></html>"""
    page.goto(data_uri("text/html", html.encode()))
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")

    dom_signature = """() => [
        document.querySelector('#caption').textContent,
        document.querySelector('#poem').textContent,
        document.querySelector('#figure > img') === document.querySelector('#pic'),
        document.querySelector('#figure > figcaption') === document.querySelector('#caption'),
        document.body.children.length,
        document.querySelector('#box').getBoundingClientRect().height > 0
    ]"""
    baseline_dom = page.evaluate(dom_signature)
    metrics = """() => {
        const p = getComputedStyle(document.querySelector('#prose'));
        return [p.fontSize, p.lineHeight, p.fontFamily, getComputedStyle(document.querySelector('#caption')).fontSize];
    }"""
    baseline_metrics = page.evaluate(metrics)

    def apply(kind, css, excluded=".title, .poem, figure, figcaption", media="img"):
        page.evaluate("""config => {
            window.__lrStyleEngine.apply(config);
        }""", {"kind": kind, "css": css, "excluded": excluded, "media": media})

    def state():
        return page.evaluate("""() => {
            const styles = document.querySelectorAll('#lr-typography-style');
            const el = styles[0] || null;
            const p = getComputedStyle(document.querySelector('#prose'));
            const tags = [...document.querySelectorAll('[data-lr-prose-div]')].map(e => e.id);
            const bgs = [...document.querySelectorAll('[data-lr-content-bg]')].map(e => e.id);
            const box = document.querySelector('#box');
            return {
                count: styles.length,
                id: el ? el.id : null,
                inHead: !!el && el.parentNode === document.head,
                handles: [!!el && window.__lrProseStyle === el, !!el && window.__lrFontOverrideStyle === el, !!el && window.__lrPureLayoutStyle === el],
                setHandles: [!!window.__lrProseStyle, !!window.__lrFontOverrideStyle, !!window.__lrPureLayoutStyle],
                fontSize: p.fontSize,
                lineHeight: p.lineHeight,
                fontFamily: p.fontFamily,
                captionSize: getComputedStyle(document.querySelector('#caption')).fontSize,
                proseDivs: tags,
                contentBgs: bgs,
                boxBg: getComputedStyle(box).backgroundImage,
                dom: (() => [
                    document.querySelector('#caption').textContent,
                    document.querySelector('#poem').textContent,
                    document.querySelector('#figure > img') === document.querySelector('#pic'),
                    document.querySelector('#figure > figcaption') === document.querySelector('#caption'),
                    document.body.children.length,
                    document.querySelector('#box').getBoundingClientRect().height > 0
                ])()
            };
        }""")

    prose_selector = ("body:not([data-lr-art]) p:not(:is(.poem p, figure p, figcaption)):not(.title):not(.poem), "
                      "body:not([data-lr-art]) div[data-lr-prose-div]")
    prose_css = prose_selector + " { font-size: 22px !important; line-height: 1.5 !important; }"
    pure_css = ("body:not([data-lr-art]) *:not([data-lr-content-bg]) { background-image: none !important; } "
                + prose_selector + " { font-size: 24px !important; line-height: 1.65 !important; }")
    font_css = prose_selector + ' { font-family: "DemoSerif", serif !important; }'

    apply("prose", prose_css)
    s = state()
    assert s["count"] == 1 and s["inHead"], s
    assert s["handles"] == [True, False, False] and s["setHandles"] == [True, False, False], s
    assert s["fontSize"] == "22px" and s["lineHeight"] == "33px", s
    assert s["proseDivs"] == ["leaf"], s
    assert s["dom"] == baseline_dom and s["captionSize"] == "12px", s

    apply("pureLayout", pure_css)
    s = state()
    assert s["count"] == 1 and s["handles"] == [False, False, True] and s["setHandles"] == [False, False, True], s
    assert s["fontSize"] == "24px" and abs(float(s["lineHeight"].removesuffix("px")) - 39.6) < 0.01, s
    assert s["contentBgs"] == ["box"] and s["boxBg"] != "none", s
    assert s["proseDivs"] == ["leaf"], s
    assert s["dom"] == baseline_dom, s

    apply("fontOverride", font_css)
    s = state()
    assert s["count"] == 1 and s["handles"] == [False, True, False] and s["setHandles"] == [False, True, False], s
    assert "DemoSerif" in s["fontFamily"], s
    assert s["fontSize"] == "15px" and s["lineHeight"] == "21px", s
    assert s["contentBgs"] == [], s
    assert s["dom"] == baseline_dom and s["captionSize"] == "12px", s

    apply("none", "")
    s = state()
    assert s["count"] == 0 and s["id"] is None and s["handles"] == [False, False, False] and s["setHandles"] == [False, False, False], s
    assert s["fontSize"] == baseline_metrics[0] and s["lineHeight"] == baseline_metrics[1]
    assert s["fontFamily"] == baseline_metrics[2], s
    assert s["proseDivs"] == [] and s["contentBgs"] == [] and s["boxBg"] != "none", s
    assert s["dom"] == baseline_dom and s["captionSize"] == "12px", s

    # prose -> none must also restore metrics and strip markers.
    apply("prose", prose_css)
    apply("none", "")
    s = state()
    assert s["count"] == 0 and s["proseDivs"] == [] and s["contentBgs"] == [], s
    assert s["fontSize"] == baseline_metrics[0] and s["lineHeight"] == baseline_metrics[1], s
    assert s["dom"] == baseline_dom, s

    # A page already classified as standalone artwork rejects typography styles.
    art_html = f"""<!doctype html><html><head><meta charset="utf-8"></head>
    <body data-lr-art="image"><p id="prose">正文</p><script>document.currentScript.remove();
    {scripts}</script></body></html>"""
    page.goto(data_uri("text/html", art_html.encode()))
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
    apply("prose", prose_css)
    art_state = page.evaluate("""() => ({
        styles: document.querySelectorAll('#lr-typography-style').length,
        handles: [!!window.__lrProseStyle, !!window.__lrFontOverrideStyle, !!window.__lrPureLayoutStyle],
        proseDivs: document.querySelectorAll('[data-lr-prose-div]').length
    })""")
    assert art_state == {"styles": 0, "handles": [False, False, False], "proseDivs": 0}, art_state


def check_artwork_state_event(page):
    artwork = (SCRIPTS / "Artwork.js").read_text(encoding="utf-8") \
        .replace("__LR_VARIANTS__", "[]").replace("__LR_FILL__", "true")
    parts = [(SCRIPTS / f"{name}.js").read_text(encoding="utf-8")
             for name in ("PageAnalyzer", "DuokanCompat", "TypographyEnhance", "MediaFixer", "PageCoordinator", "StyleEngine")]
    scripts = "\n;\n".join(parts)
    html = f"""<!doctype html><html lang="zh"><head><meta charset="utf-8">
    <style>body {{ margin: 0 }}</style>
    <script>
    window.__lrMessages = [];
    window.webkit = {{ messageHandlers: {{ localReaderBridge: {{
        postMessage: m => window.__lrMessages.push(m)
    }} }} }};
    </script></head>
    <body><main><section><div class="plate"></div></section></main>
    <script>document.currentScript.remove();
    {scripts}
    </script></body></html>"""
    page.goto(data_uri("text/html", html.encode()))
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
    pure_css = "body:not([data-lr-art]) p { font-size: 24px !important; }"
    page.evaluate("""config => window.__lrStyleEngine.apply(config)""", {
        "kind": "pureLayout", "css": pure_css,
        "excluded": "", "media": "img"
    })
    assert page.evaluate("""() => !!document.querySelector('#lr-typography-style') &&
        window.__lrPureLayoutStyle === document.querySelector('#lr-typography-style')"""), "pure layout not applied"

    css = f'.plate{{min-height:240px;background:url("{IMAGE}") center / contain no-repeat}}'
    page.evaluate("""css => {
        const style = document.createElement('style');
        style.textContent = css;
        document.head.appendChild(style);
    }""", css)
    page.evaluate("() => {\n" + artwork + "\n}")
    page.wait_for_function("document.body.dataset.lrArt === 'background'", timeout=3000)
    state = page.evaluate("""() => ({
        art: document.body.dataset.lrArt,
        messages: window.__lrMessages,
        hasStyle: !!document.querySelector('#lr-typography-style'),
        pureHandle: !!window.__lrPureLayoutStyle
    })""")
    assert state["art"] == "background", state
    assert {"type": "artworkState", "active": True} in state["messages"], state
    assert state["hasStyle"] is False and state["pureHandle"] is False, state


def check_tail_trim_and_media_fixer(page):
    scripts = load_scripts()

    def load_fixture(body, head_style="", pre_script=""):
        html = f"""<!doctype html><html lang="zh" style="--USER__appearance:readium-night-on;--USER__backgroundColor:#181818">
        <head><meta charset="utf-8"><style>body {{ margin: 0 }} {head_style}</style></head>
        <body>{body}{pre_script}<script>document.currentScript.remove();
        {scripts}
        </script></body></html>"""
        page.goto(data_uri("text/html", html.encode()))
        page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")

    long_cell = "超长表格内容" * 24
    load_fixture(
        f'<p>正文内容</p><table id="wide"><tbody><tr><td>{long_cell}</td></tr></tbody></table>',
        head_style="body{padding:0 16px} td{white-space:nowrap}"
    )
    page.wait_for_function("document.querySelector('#wide').hasAttribute('data-lr-wide-table')", timeout=3000)

    load_fixture(
        f'<p>正文内容，用于确保页面不被识别为独立插图页。</p>'
        f'<img id="distorted" src="{IMAGE}" alt="变形插图"><p>更多正文内容。</p>',
        head_style="body{padding:0 16px} #distorted{width:300px;height:200px}"
    )
    page.wait_for_function("document.querySelector('#distorted').hasAttribute('data-lr-aspect-fix')", timeout=3000)

    ink_script = """<img id="ink" alt=""><script>
    (() => {
      const canvas = document.createElement('canvas');
      canvas.width = 64;
      canvas.height = 64;
      const context = canvas.getContext('2d');
      context.strokeStyle = '#000000';
      context.lineWidth = 6;
      context.beginPath();
      context.moveTo(4, 4);
      context.lineTo(60, 60);
      context.stroke();
      document.getElementById('ink').src = canvas.toDataURL('image/png');
      document.currentScript.remove();
    })();
    </script>"""
    load_fixture('<p>正文内容，保持文字页识别并验证透明黑线图检测。</p>', pre_script=ink_script)
    page.wait_for_function("document.querySelector('#ink').hasAttribute('data-lr-dark-ink')", timeout=5000)

    trim_style = (
        ":root { width: 390px; height: 300px; column-width: 390px; column-gap: 0; column-fill: auto; }\n"
        "body { margin: 0; }\n"
        "p { margin: 0; height: 300px; font-size: 16px; line-height: 20px; }\n"
        "hr { margin: 0; border: 0; border-top: 1px solid #333; }\n"
    )
    load_fixture('<p>正文内容</p><hr id="rule">', head_style=trim_style)
    page.wait_for_function("document.querySelector('#rule').hasAttribute('data-lr-tail-trim')", timeout=3000)
    trimmed = page.evaluate("""() => {
        const hr = document.querySelector('#rule'), root = document.documentElement;
        return [hr.hasAttribute('data-lr-tail-trim'), getComputedStyle(hr).display,
                root.scrollWidth <= root.clientWidth + 1];
    }""")
    assert trimmed == [True, "none", True], trimmed

    real_style = (
        ":root { width: 390px; height: 300px; column-width: 390px; column-gap: 0; column-fill: auto; }\n"
        "body { margin: 0; }\n"
        "p { margin: 0; font-size: 16px; line-height: 20px; }\n"
        ".first { height: 300px; }\n"
        ".second { height: 220px; }\n"
        "hr { margin: 0; border: 0; border-top: 1px solid #333; }\n"
    )
    load_fixture(
        '<p class="first">第一页正文内容</p><p class="second" id="real">第二页真实文字</p><hr id="rule">',
        head_style=real_style
    )
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
    real_state = page.evaluate("""() => {
        const hr = document.querySelector('#rule');
        return [hr.hasAttribute('data-lr-tail-trim'), document.querySelector('#real').textContent.trim()];
    }""")
    assert real_state == [False, "第二页真实文字"], real_state


def check_reader_bridge_image_and_ready_dedupe(page):
    analyzer = (SCRIPTS / "PageAnalyzer.js").read_text(encoding="utf-8")
    bridge = (SCRIPTS / "ReaderBridge.js").read_text(encoding="utf-8") \
        .replace("/*__LR_RUNTIME__*/", "var __lrS2T='',__lrT2S='',__lrPhrases=[];") \
        .replace("__LR_MODE__", "none")
    scripts = analyzer + "\n;\n" + bridge
    html = f"""<!doctype html><html lang="zh"><head><meta charset="utf-8">
    <script>
    window.__lrMessages = [];
    window.webkit = {{ messageHandlers: {{ localReaderBridge: {{
        postMessage: m => window.__lrMessages.push(m)
    }} }} }};
    </script></head>
    <body>
    <p>正文内容，用于验证图片画廊与就绪消息去重。</p>
    <img id="pic" src="{IMAGE}" alt="示例图">
    <script>document.currentScript.remove();
    {scripts}
    </script></body></html>"""
    page.goto(data_uri("text/html", html.encode()))
    page.wait_for_function(
        "document.querySelector('#pic').complete && document.querySelector('#pic').naturalWidth > 0",
        timeout=3000
    )
    ready = page.evaluate("() => window.__lrMessages.filter(m => m && m.type === 'ready').length")
    assert ready == 1, ready
    page.evaluate("() => new Promise(r => setTimeout(r, 350))")
    ready_after = page.evaluate("() => window.__lrMessages.filter(m => m && m.type === 'ready').length")
    assert ready_after == 1, ready_after

    page.evaluate("() => document.querySelector('#pic').click()")
    message = page.evaluate("() => window.__lrMessages.find(m => m && m.type === 'image') || null")
    assert message is not None, "点击正文图片后应发送 image 消息"
    assert message.get("dataURL") == IMAGE, "data:image 图片应直接传递原始 dataURL"
    assert message.get("documentHref"), message
    items = message.get("items") or []
    assert items and items[0].get("src") == IMAGE and message.get("index") == 0, message


def main():
    scripts = load_scripts()
    errors = []
    passed = 0
    with sync_playwright() as playwright:
        browser = playwright.webkit.launch()
        context = browser.new_context(offline=True)
        context.route("**/*", lambda route: route.abort())
        page = context.new_page()
        page.on("pageerror", lambda error: errors.append(str(error)))
        for (width, height), theme, case in product(VIEWPORTS, THEMES, CASES):
            page.set_viewport_size({"width": width, "height": height})
            try:
                check(page, scripts, theme, case)
                if errors:
                    raise AssertionError(errors)
            except Exception as exc:
                raise RuntimeError(f"{width}x{height} {theme} {case}: {exc}") from exc
            passed += 1
        for test in (check_style_engine_hot_swap, check_artwork_state_event,
                     check_tail_trim_and_media_fixer, check_reader_bridge_image_and_ready_dedupe):
            page.set_viewport_size({"width": 390, "height": 800})
            try:
                test(page)
                if errors:
                    raise AssertionError(errors)
            except Exception as exc:
                raise RuntimeError(f"{test.__name__}: {exc}") from exc
        browser.close()
    print(f"WebKit: {passed} synthetic EPUB layout cases passed")


if __name__ == "__main__":
    main()
