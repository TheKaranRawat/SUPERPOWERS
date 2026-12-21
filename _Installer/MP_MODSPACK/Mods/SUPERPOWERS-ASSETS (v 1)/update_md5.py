#!/usr/bin/env python3
"""Check and fix the md5 values in the <Files> section of a Civ V .modinfo.

Put this file next to your .modinfo (any name), then run:
    python update_md5.py --check   (report only, changes nothing)
    python update_md5.py           (fix md5 values; a backup is made first)
"""
import hashlib
import html
import os
import re
import shutil
import sys
import time
import xml.etree.ElementTree as ET
from collections import defaultdict

ROOT = os.path.dirname(os.path.abspath(__file__))
REPORT = os.path.join(ROOT, "md5_report.txt")
IGNORED_DIRS = {".vs", "_plan", ".git", "__pycache__"}

# Comments are matched first so that commented-out <File> lines are left alone.
TOKEN = re.compile(rb"<!--.*?-->|(<File\b[^>]*>)([^<]*)</File>", re.S)
MD5_ATTR = re.compile(rb'(\smd5=")([^"]*)(")')


def md5_of(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def scan_disk():
    """Map lower-case relative path -> real relative path."""
    found = {}
    for folder, dirs, files in os.walk(ROOT):
        dirs[:] = [d for d in dirs if d.lower() not in IGNORED_DIRS]
        for name in files:
            rel = os.path.relpath(os.path.join(folder, name), ROOT).replace("\\", "/")
            found[rel.lower()] = rel
    return found


def xml_error(path):
    try:
        ET.parse(path)
    except (ET.ParseError, ValueError, LookupError) as e:
        return str(e)
    return None


def main():
    check_only = "--check" in sys.argv
    found = [n for n in os.listdir(ROOT) if n.lower().endswith(".modinfo")]
    if len(found) != 1:
        sys.exit(f"Expected exactly one .modinfo next to this script, found: {found}")
    MODINFO = os.path.join(ROOT, found[0])
    print(f"Using {found[0]}")

    error = xml_error(MODINFO)
    if error:
        sys.exit(f"The .modinfo is not valid XML, nothing changed: {error}")

    with open(MODINFO, "rb") as f:
        original = f.read()

    disk = scan_disk()
    notes = defaultdict(list)
    listed = defaultdict(int)
    names = defaultdict(dict)
    hashes = {}

    def fix(match):
        tag, raw_path = match.group(1), match.group(2)
        if tag is None:  # a comment
            return match.group(0)
        path = html.unescape(raw_path.decode("utf-8")).strip().replace("\\", "/")
        key = path.lower()
        listed[key] += 1

        if key.split("/")[0] in IGNORED_DIRS:
            notes["Listed but inside an ignored folder"].append(path)
            return match.group(0)
        real = disk.get(key)
        if real is None:
            notes["MISSING on disk (md5 left unchanged)"].append(path)
            return match.group(0)
        if real != path:
            notes["Upper/lower case differs (can break on Mac)"].append(f"{path}  ->  on disk: {real}")

        if key not in hashes:
            hashes[key] = md5_of(os.path.join(ROOT, real))
        new = hashes[key]
        if b'import="1"' in tag:
            names[key.split("/")[-1]][new] = path

        attr = MD5_ATTR.search(tag)
        if attr is None:
            notes["<File> with no md5 attribute (not changed)"].append(path)
            return match.group(0)
        old = attr.group(2).decode("utf-8")
        if old.upper() == new:
            return match.group(0)

        label = "md5 WRONG" if check_only else "md5 FIXED"
        notes[label].append(f"{path}\n      {old} -> {new}")
        new_tag = MD5_ATTR.sub(lambda a: a.group(1) + new.encode() + a.group(3), tag, count=1)
        whole = match.group(0)
        return new_tag + whole[len(tag):]

    updated = TOKEN.sub(fix, original)

    for key, count in listed.items():
        if count > 1:
            notes["Listed more than once"].append(f"{disk.get(key, key)} (x{count})")

    for name, variants in names.items():
        if len(variants) > 1:
            notes['Same file name, different content, both import="1" (one overrides the other)'].append(
                name + "\n      " + "\n      ".join(variants.values()))

    # Files referenced by actions and entry points should be listed in <Files>.
    tree = ET.fromstring(original)
    refs = [(a.text or "").strip() for group in tree.findall("Actions/*") for a in group]
    refs += [e.get("file", "") for e in tree.findall("EntryPoints/EntryPoint")]
    for ref in refs:
        if ref.replace("\\", "/").lower() not in listed:
            notes["Used in Actions/EntryPoints but not in <Files>"].append(ref)

    for key, real in disk.items():
        if ("/" in real or key.endswith((".xml", ".sql", ".lua"))) and key not in listed:
            notes["On disk but not in <Files>"].append(real)
        if key.endswith(".xml"):
            error = xml_error(os.path.join(ROOT, real))
            if error:
                notes["XML syntax errors"].append(f"{real}: {error}")

    if updated != original and not check_only:
        backup = f"{MODINFO}.{time.strftime('%Y%m%d-%H%M%S')}.bak"
        shutil.copy2(MODINFO, backup)
        with open(MODINFO, "wb") as f:
            f.write(updated)
        notes["Backup saved"].append(os.path.basename(backup))

    lines = [f"Checked {sum(listed.values())} <File> entries"
             + (" (check only, nothing changed)" if check_only else "")]
    for title, items in notes.items():
        lines.append(f"\n== {title}: {len(items)} ==")
        lines += [f"  {item}" for item in sorted(items)]
    if not notes:
        lines.append("No problems found.")

    with open(REPORT, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")

    print(lines[0])
    for title, items in notes.items():
        print(f"  {title}: {len(items)}")
    print(f"Full details: {REPORT}")


if __name__ == "__main__":
    main()
