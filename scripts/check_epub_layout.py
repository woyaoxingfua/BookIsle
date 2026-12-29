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
             for name in ("PublisherLayout", "PageAnalyzer", "Artwork")]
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
        browser.close()
    print(f"WebKit: {passed} synthetic EPUB layout cases passed")


if __name__ == "__main__":
    main()
