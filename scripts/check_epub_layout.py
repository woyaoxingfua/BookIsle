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


def check_vertical_rl_artwork_and_layout(page):
    scripts = load_scripts()

    def load_vertical(body_html, extra_css=""):
        html = f"""<!doctype html><html lang="zh"><head><meta charset="utf-8">
        <style>html, body {{ margin: 0; writing-mode: vertical-rl; }} {extra_css}</style></head>
        <body>{body_html}<script>document.currentScript.remove();
        {scripts}
        </script></body></html>"""
        page.goto(data_uri("text/html", html.encode()))
        page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")

    # 正例 1：竖排单图独立图页。
    load_vertical(f'<img id="art" src="{IMAGE}" alt="">')
    page.wait_for_function(
        "document.body.dataset.lrArt === 'image' && document.querySelector('#art').naturalWidth === 400",
        timeout=3000)
    for fill in (True, False):
        result = page.evaluate("""fill => {
            window.__lrSetArtworkFill(fill);
            const img = document.querySelector('#art');
            const rect = img.getBoundingClientRect(), css = getComputedStyle(img);
            return [document.body.dataset.lrArt, String(img.hasAttribute('data-lr-frame')),
                img.naturalWidth, Math.round(rect.width - innerWidth), Math.round(rect.height - innerHeight),
                Math.round(rect.x), Math.round(rect.y), css.objectFit, css.objectPosition, css.mixBlendMode];
        }""", fill)
        expected = ["image", "true", 400, 0, 0, 0, 0,
                    "cover" if fill else "contain", "50% 50%", "normal"]
        if result != expected:
            raise AssertionError(("vertical image", fill, result))

    # 正例 2：竖排纯背景图独立图页。
    load_vertical(
        '<p>&#12288;</p>',
        f'body{{background-image:url("{IMAGE}");background-repeat:no-repeat;'
        'background-size:contain;background-position:center}')
    page.wait_for_function(
        "!!document.querySelector('body > img[data-lr-frame]') && "
        "document.querySelector('body > img[data-lr-frame]').naturalWidth === 400",
        timeout=3000)
    for fill in (True, False):
        result = page.evaluate("""fill => {
            window.__lrSetArtworkFill(fill);
            const frames = document.querySelectorAll('body > img[data-lr-frame]');
            const img = frames[0], rect = img.getBoundingClientRect(), css = getComputedStyle(img);
            return [document.body.dataset.lrArt, frames.length, img.naturalWidth,
                Math.round(rect.width - innerWidth), Math.round(rect.height - innerHeight),
                Math.round(rect.x), Math.round(rect.y), css.objectFit, css.objectPosition, css.mixBlendMode];
        }""", fill)
        expected = ["background", 1, 400, 0, 0, 0, 0,
                    "cover" if fill else "contain", "50% 50%", "normal"]
        if result != expected:
            raise AssertionError(("vertical background", fill, result))

    # 正例 3：竖排中文标题获得护色标记。
    load_vertical(
        '<h1 id="vertical-title">竖排标题</h1>'
        '<p>竖排正文内容，用于验证中文竖排标题护色标记。</p>')
    state = page.evaluate("""() => {
        const title = document.querySelector('#vertical-title');
        return [String(title.hasAttribute('data-lr-ink')),
            String(!!document.querySelector('[data-lr-typography-style]')),
            getComputedStyle(document.body).writingMode];
    }""")
    if state != ["true", "true", "vertical-rl"]:
        raise AssertionError(("vertical title ink", state))

    # 反例 1：竖排带可见图注的图片页不被接管为独立图页。
    load_vertical(
        f'<figure><img id="art" src="{IMAGE}" alt=""><figcaption id="cap">竖排图注</figcaption></figure>')
    page.wait_for_function("document.querySelector('#art').naturalWidth === 400", timeout=2000)
    page.evaluate("() => new Promise(r => setTimeout(r, 150))")
    negative = page.evaluate("""() => {
        const rect = id => document.querySelector(id).getBoundingClientRect();
        return [String(document.body.hasAttribute('data-lr-art')),
            String(!document.querySelector('[data-lr-frame]')),
            String(rect('#art').height > 0), String(rect('#cap').height > 0),
            document.querySelector('#cap').textContent];
    }""")
    if negative != ["false", "true", "true", "true", "竖排图注"]:
        raise AssertionError(("vertical caption", negative))

    # 反例 2：竖排末尾分隔线不被 trimTrailingBlankPage 误裁。
    trim_style = (
        "html { width: 390px; height: 300px; writing-mode: vertical-rl; "
        "column-width: 300px; column-gap: 0; column-fill: auto; }\n"
        "body { margin: 0; writing-mode: vertical-rl; }\n"
        "p { margin: 0; width: 600px; height: 300px; font-size: 16px; line-height: 20px; }\n"
        "hr { margin: 0; border: 0; border-top: 1px solid #333; }\n"
    )
    html = f"""<!doctype html><html lang="zh"><head><meta charset="utf-8">
    <style>{trim_style}</style></head>
    <body><p>竖排正文内容</p><hr id="rule"><script>document.currentScript.remove();
    {scripts}
    </script></body></html>"""
    page.goto(data_uri("text/html", html.encode()))
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
    state = page.evaluate("""() => {
        window.__lrTypographyEnhance?.trimTrailingBlankPage?.();
        const hr = document.querySelector('#rule'), root = document.documentElement;
        return [String(hr.hasAttribute('data-lr-tail-trim')),
            String(getComputedStyle(hr).display !== 'none'),
            String(root.scrollWidth > root.clientWidth),
            getComputedStyle(document.body).writingMode];
    }""")
    if state[0] != "false" or state[1] != "true" or state[3] != "vertical-rl":
        raise AssertionError(("vertical tail trim", state))


PURE_LAYOUT_CSS = """
body:not([data-lr-art]) :is(p, div, section, article, main, blockquote, h1, h2, h3, h4, h5, h6,
  figure, table, ul, ol, li, dl, dd, dt):not([data-lr-controls]):not([data-lr-notes]) {
  margin-inline: 0 !important;
}
body:not([data-lr-art]) :is(p:not(:where([role~="heading"],[role~="doc-subtitle"],[role~="caption"],
  [data-lr-display-text],figure *,aside *,table *,nav *,[role~="doc-footnote"] *,
  blockquote *,pre *)):not(:has(img, svg, code, audio, video, math, picture))) {
  font-family: serif !important;
  font-size: 22px !important;
  line-height: 1.5 !important;
  text-indent: 2em !important;
  text-align: justify !important;
  margin-block: 0 0.6em !important;
}
body:not([data-lr-art]) blockquote {
  margin-block: 0.8em !important;
  margin-inline: 0 !important;
  padding-inline-start: 1em !important;
  border-inline-start: 3px solid currentColor !important;
}
body:not([data-lr-art]) blockquote p {
  text-indent: 0 !important;
  text-align: start !important;
}
body:not([data-lr-art]) pre {
  font-family: ui-monospace, Menlo, monospace !important;
  white-space: pre-wrap !important;
  overflow-x: auto !important;
  padding: 0.75em 1em !important;
  margin-block: 0.8em !important;
  text-indent: 0 !important;
  text-align: start !important;
  border: 1px solid currentColor !important;
  border-radius: 6px !important;
}
body:not([data-lr-art]) code {
  font-family: ui-monospace, Menlo, monospace !important;
  font-size: 0.9em !important;
}
body:not([data-lr-art]) pre code {
  font-size: inherit !important;
}
body:not([data-lr-art]) th, body:not([data-lr-art]) td {
  padding: 0.4em 0.6em !important;
  border-bottom: 1px solid currentColor !important;
  text-align: start !important;
}
body:not([data-lr-art]) th {
  font-weight: 600 !important;
}
"""


def check_pure_layout_semantics(page):
    scripts = style_scripts()
    html = """<!doctype html><html lang="zh"><head><meta charset="utf-8">
    <style>
    body { margin: 0; font-family: serif; }
    p { font-size: 13px; text-indent: 4px; }
    </style></head><body>
    <p id="prose">普通正文段落内容，用于验证纯净排版样式。</p>
    <blockquote id="quote"><p id="quote-p">引用段落内容。</p></blockquote>
    <pre id="pre"><code id="pre-code">let value = 1</code></pre>
    <table id="table"><thead><tr><th id="th">表头</th></tr></thead>
    <tbody><tr><td id="td">单元格</td></tr></tbody></table>
    <p id="code-p">行内 <code id="inline-code">x = 1</code> 代码</p>
    <script>document.currentScript.remove();
    __SCRIPTS__
    </script></body></html>""".replace("__SCRIPTS__", scripts)
    page.goto(data_uri("text/html", html.encode()))
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
    applied = page.evaluate("""css => window.__lrStyleEngine.apply({
        kind: 'pureLayout', css, excluded: '', media: 'img'
    })""", PURE_LAYOUT_CSS)
    if applied is not True:
        raise AssertionError(("pure layout not applied", applied))
    state = page.evaluate("""() => {
        const style = id => getComputedStyle(document.getElementById(id));
        const mono = css => css.fontFamily.toLowerCase().includes('monospace') ||
            css.fontFamily.includes('Menlo');
        const start = css => css.textAlign === 'start' || css.textAlign === 'left';
        const prose = style('prose'), quote = style('quote'), quoteP = style('quote-p');
        const pre = style('pre'), preCode = style('pre-code'), th = style('th'), td = style('td');
        return {
            prose: [prose.fontSize, prose.textIndent, prose.textAlign, prose.lineHeight],
            quote: [quote.borderLeftWidth, quote.borderLeftStyle,
                parseFloat(quote.paddingLeft) > 0, parseFloat(quote.marginTop) > 0],
            quoteP: [quoteP.textIndent, start(quoteP)],
            pre: [mono(pre), pre.whiteSpace, pre.overflowX, parseFloat(pre.paddingTop) > 0,
                parseFloat(pre.marginTop) > 0, pre.borderTopWidth, pre.borderTopStyle,
                pre.borderRadius, pre.textIndent, start(pre)],
            preCode: [mono(preCode), preCode.fontSize === pre.fontSize, preCode.textIndent],
            inlineCode: mono(style('inline-code')),
            th: [th.fontWeight, parseFloat(th.paddingTop) > 0, parseFloat(th.paddingLeft) > 0,
                th.borderBottomWidth, start(th)],
            td: [parseFloat(td.paddingTop) > 0, parseFloat(td.paddingLeft) > 0,
                td.borderBottomWidth, start(td)]
        };
    }""")
    expected = {
        "prose": ["22px", "44px", "justify", "33px"],
        "quote": ["3px", "solid", True, True],
        "quoteP": ["0px", True],
        "pre": [True, "pre-wrap", "auto", True, True, "1px", "solid", "6px", "0px", True],
        "preCode": [True, True, "0px"],
        "inlineCode": True,
        "th": ["600", True, True, "1px", True],
        "td": [True, True, "1px", True],
    }
    if state != expected:
        raise AssertionError(("pure layout computed", state))

    # 核对 Swift 源码中的 true 纯净模式规则与冗余清理。
    swift_path = Path(__file__).resolve().parents[1] / "LocalReader/Readers/EPUB/EPUBProseStyle.swift"
    swift_source = swift_path.read_text(encoding="utf-8")
    start = swift_source.index("private static func pureLayoutCSS")
    end = swift_source.index("/// 按互斥优先级", start)
    pure = swift_source[start:end]
    required = [
        "blockquote *,pre *",
        "body:not([data-lr-art]) blockquote {",
        "body:not([data-lr-art]) blockquote p {",
        "body:not([data-lr-art]) pre {",
        "body:not([data-lr-art]) code {",
        "body:not([data-lr-art]) pre code {",
        "body:not([data-lr-art]) th, body:not([data-lr-art]) td {",
        "font-weight: 600 !important;",
        "margin-inline: 0 !important;",
    ]
    for snippet in required:
        if snippet not in pure:
            raise AssertionError(("pure layout swift missing", snippet))
    forbidden = [
        "margin-left: 0 !important;",
        "margin-right: 0 !important;",
        "margin-block-start: 0 !important;",
        "margin-block-end: 0 !important;",
    ]
    for snippet in forbidden:
        if snippet in pure:
            raise AssertionError(("pure layout swift redundant", snippet))
    heading_rule = "body:not([data-lr-art]) :is(h1, h2, h3, h4, h5, h6) {"
    if pure.count(heading_rule) != 1:
        raise AssertionError(("pure layout swift duplicate heading rule", pure.count(heading_rule)))


def check_empty_anchor_footnote_extraction(page):
    analyzer = (SCRIPTS / "PageAnalyzer.js").read_text(encoding="utf-8")
    bridge = (SCRIPTS / "ReaderBridge.js").read_text(encoding="utf-8") \
        .replace("/*__LR_RUNTIME__*/", "var __lrS2T='',__lrT2S='',__lrPhrases=[];") \
        .replace("__LR_MODE__", "none")
    scripts = analyzer + "\n;\n" + bridge

    def click_note(fragment):
        html = f"""<!doctype html><html lang="zh"><head><meta charset="utf-8">
        <script>
        window.__lrMessages = [];
        window.webkit = {{ messageHandlers: {{ localReaderBridge: {{
            postMessage: m => window.__lrMessages.push(m)
        }} }} }};
        </script></head>
        <body>{fragment}
        <script>document.currentScript.remove();
        {scripts}
        </script></body></html>"""
        page.goto(data_uri("text/html", html.encode()))
        page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
        page.evaluate("""() => {
            document.querySelector('a[role="doc-noteref"]').click();
        }""")
        page.wait_for_function(
            "window.__lrMessages.some(m => m && m.type === 'footnote')", timeout=3000)
        return page.evaluate("""() => {
            const m = window.__lrMessages.find(m => m && m.type === 'footnote');
            return m ? m.text : null;
        }""")

    cases = [
        ("wrapped-empty-anchor",
         '<li id="wrap"><a id="fn-empty"></a>这是包裹式空锚点脚注正文。</li>'
         '<p><a href="#fn-empty" role="doc-noteref">1</a></p>',
         "这是包裹式空锚点脚注正文。"),
        ("backlink-only-anchor",
         '<p><a id="fn-back" role="doc-backlink" href="#ref">↩</a>仅回链锚点脚注正文。</p>'
         '<p><a href="#fn-back" role="doc-noteref">2</a></p>',
         "仅回链锚点脚注正文。"),
        ("next-sibling-paragraph",
         '<a id="fn-sib"></a><p>紧邻兄弟段落脚注正文。</p>'
         '<p><a href="#fn-sib" role="doc-noteref">3</a></p>',
         "紧邻兄弟段落脚注正文。"),
        ("do-not-swallow-section",
         '<a id="fn-bad"></a><section><h2>下一章</h2><p>不应被吞并的正文</p></section>'
         '<p><a href="#fn-bad" role="doc-noteref">4</a></p>',
         ""),
        ("do-not-swallow-container",
         '<div class="container"><a id="fn-bad2"></a><h2>标题</h2><p>长正文</p></div>'
         '<p><a href="#fn-bad2" role="doc-noteref">5</a></p>',
         ""),
    ]
    for name, fragment, expected in cases:
        actual = click_note(fragment)
        if actual != expected:
            raise AssertionError(("footnote", name, actual))


def check_non_chinese_title_ink_and_viewport_meta(page):
    scripts = load_scripts()
    html = f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
    <style>body {{ margin: 0; }}</style></head>
    <body>
    <h1 id="title">Chapter One</h1>
    <figure><img id="pic" src="{IMAGE}" alt="Plate"><figcaption id="caption">Plate One</figcaption></figure>
    <div class="chapter-title" id="wrapped"><p>Nested paragraph in title</p></div>
    <p>English body copy for layout detection.</p>
    <script>document.currentScript.remove();
    {scripts}
    </script></body></html>"""
    page.goto(data_uri("text/html", html.encode()))
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
    state = page.evaluate("""() => ({
        title: document.querySelector('#title').hasAttribute('data-lr-ink'),
        caption: document.querySelector('#caption').hasAttribute('data-lr-ink'),
        wrapped: document.querySelector('#wrapped').hasAttribute('data-lr-ink'),
        typography: !!document.querySelector('[data-lr-typography-style]'),
        art: document.body.hasAttribute('data-lr-art')
    })""")
    expected = {"title": True, "caption": True, "wrapped": False,
                "typography": False, "art": False}
    if state != expected:
        raise AssertionError(("non-chinese ink", state))

    scripts = style_scripts()
    html = """<!doctype html><html lang="zh"><head><meta charset="utf-8">
    <meta name="viewport" content="width=600, height=800">
    <style>body { margin: 0; } p { font-size: 15px; }</style></head>
    <body><p id="prose">正文内容，用于验证可重排文档不因数值 viewport 元信息拒绝排版样式。</p>
    <script>document.currentScript.remove();
    __SCRIPTS__
    </script></body></html>""".replace("__SCRIPTS__", scripts)
    page.goto(data_uri("text/html", html.encode()))
    page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())))")
    applied = page.evaluate("""() => window.__lrStyleEngine.apply({
        kind: 'prose',
        css: 'body:not([data-lr-art]) p { font-size: 27px !important; }',
        excluded: '',
        media: 'img'
    })""")
    if applied is not True:
        raise AssertionError(("viewport meta apply", applied))
    state = page.evaluate("""() => {
        const prose = getComputedStyle(document.querySelector('#prose'));
        return [String(!!document.querySelector('#lr-typography-style')),
            String(!!window.__lrProseStyle), prose.fontSize,
            String(document.body.hasAttribute('data-lr-art'))];
    }""")
    if state != ["true", "true", "27px", "false"]:
        raise AssertionError(("viewport meta state", state))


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
                     check_tail_trim_and_media_fixer, check_reader_bridge_image_and_ready_dedupe,
                     check_vertical_rl_artwork_and_layout, check_pure_layout_semantics,
                     check_empty_anchor_footnote_extraction,
                     check_non_chinese_title_ink_and_viewport_meta):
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
