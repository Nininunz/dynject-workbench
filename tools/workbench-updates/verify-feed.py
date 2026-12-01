#!/usr/bin/env python3
"""Print the one archive signature after checking a staged Workbench appcast."""

import sys
import xml.etree.ElementTree as ET

if len(sys.argv) != 5:
    raise SystemExit("usage: verify-feed.py FEED VERSION BUILD ARCHIVE_URL")

feed, version, build, url = sys.argv[1:]
root = ET.parse(feed).getroot()
namespace = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
items = root.findall("./channel/item")
if len(items) != 1:
    raise SystemExit("expected exactly one update in staged appcast")
item = items[0]
enclosure = item.find("enclosure")
if (
    item.findtext("sparkle:version", namespaces=namespace) != build
    or item.findtext("sparkle:shortVersionString", namespaces=namespace) != version
):
    raise SystemExit("appcast version does not match the app")
if enclosure is None or enclosure.get("url") != url:
    raise SystemExit("appcast archive URL does not match the planned release asset")
signature = enclosure.get("{%s}edSignature" % namespace["sparkle"])
if not signature:
    raise SystemExit("appcast archive signature missing")
print(signature)
