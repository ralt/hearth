#!/usr/bin/env python3
"""Check static-site structure and local links without extra dependencies."""
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit
import re

ROOT = Path(__file__).resolve().parents[1] / "website"


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__(convert_charrefs=True)
        self.path, self.ids, self.links, self.headings, self.titles = path, set(), [], 0, 0
        self.in_svg = False
        self.feed(path.read_text())

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        if "id" in attributes:
            assert attributes["id"] not in self.ids, f"Duplicate id in {self.path}: {attributes['id']}"
            self.ids.add(attributes["id"])
        if tag == "h1": self.headings += 1
        if tag == "svg": self.in_svg = True
        if tag == "title" and not self.in_svg: self.titles += 1
        if tag == "img": assert "alt" in attributes, f"Missing image alt in {self.path}"
        for field in ("href", "src"):
            if field in attributes: self.links.append(attributes[field])

    def handle_endtag(self, tag):
        if tag == "svg": self.in_svg = False


pages = {path: Page(path) for path in ROOT.glob("*.html")}
for path, page in pages.items():
    assert page.headings == page.titles == 1, f"Expected one title and h1 in {path}"
    for link in page.links:
        url = urlsplit(link)
        if url.scheme or url.netloc: continue
        target = (path.parent / unquote(url.path)).resolve() if url.path else path
        assert target.is_relative_to(ROOT) and target.is_file(), f"Broken local link: {path.name}: {link}"
        if url.fragment:
            assert target in pages and url.fragment in pages[target].ids, f"Broken anchor: {link}"
for stylesheet in ROOT.glob("*.css"):
    for asset in re.findall(r'url\([\'"]?([^\)\'\"]+)', stylesheet.read_text()):
        assert (stylesheet.parent / asset).is_file(), f"Missing CSS asset: {asset}"
assert "✳" not in "".join(path.read_text() for path in ROOT.rglob("*") if path.is_file()), "Use Hearth's flame, not a starburst."
print(f"Checked {len(pages)} pages, local links, anchors, image labels, and CSS assets.")
