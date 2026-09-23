#!/usr/bin/env python3
"""Verify that the distributable contains only exact, readable src/ sources."""
import re
from pathlib import Path
import xml.etree.ElementTree as ET
root = Path(__file__).resolve().parent.parent
xml = ET.parse(root / 'PixelForge.rbxmx')
actual = {}
for item in xml.iter('Item'):
    props = item.find('Properties')
    if props is None: continue
    source = props.find("*[@name='Source']")
    if source is not None:
        name = props.find("string[@name='Name']").text
        actual['init.server' if name == 'PixelForge' else name] = source.text or ''
expected = {p.stem: p.read_text() for p in (root/'src').glob('*.luau')}
assert actual == expected, 'Built source differs from src/ or contains extra scripts'
for name, source in actual.items():
    assert not re.search(r'CreateMeshPartAsync|CreateEditableMesh|LoadAssetAsync|InsertService|loadstring|LinkedSource|getfenv|setfenv|require\s*\(\s*\d', source), name
    for url in re.findall(r'http://[^\s"\']+', source):
        assert url.startswith(('http://localhost:', 'http://127.0.0.1:')), (name,url)
print(f'{len(actual)} exact readable sources; forbidden runtime API scan passed; experiments excluded')
