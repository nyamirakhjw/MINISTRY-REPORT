#!/usr/bin/env python3
"""Builds src/data/daily-text/<year>.json from the daily-text booklet PDF.

    python3 scripts/build-daily-text-pdf.py data-source/es27_E.pdf 2027

Needs poppler (pdftohtml, pdftotext). The scripture is the italic run directly under each date heading. Every verse is
checked against a second, independent extraction, and nothing is written unless all days of the year pass.
"""
import datetime as dt, html, json, re, subprocess, sys
import xml.etree.ElementTree as ET

pdf, year = sys.argv[1], int(sys.argv[2])
MONTHS = "January February March April May June July August September October November December".split()
DAYS = "Monday Tuesday Wednesday Thursday Friday Saturday Sunday".split()
HEAD = re.compile(rf"^({'|'.join(DAYS)}), ({'|'.join(MONTHS)}) (\d{{1,2}})$")
REF = re.compile(r"^(?P<t>.+)—(?P<r>(?:[1-3] )?[A-Z][A-Za-z. ]+ \d[\d:, ;\-–]*(?:ftn)?)\.?$")

def run(*args):
    return subprocess.run(args, capture_output=True, text=True, check=True).stdout

root = ET.fromstring(run("pdftohtml", "-xml", "-i", "-stdout", "-enc", "UTF-8", pdf).encode())
fonts, lines = {}, []  # line = [(text, italic)]
for page in root.iter("page"):
    for f in page.findall("fontspec"):
        fonts[f.get("id")] = f.get("family")
    last = None  # (top, right edge)
    for el in page.findall("text"):
        text = "".join(el.itertext())
        top, left, width = (int(el.get(k)) for k in ("top", "left", "width"))
        italic = "Italic" in fonts[el.get("font")]
        if last and abs(top - last[0]) <= 5:
            gap = " " if left - last[1] > 1 else ""
            lines[-1].append((gap + text, italic))
        else:
            lines.append([(text, italic)])
        last = (top, left + width)

def norm(s):
    return re.sub(r"\s+", " ", s.replace("ﬁ", "fi").replace("ﬂ", "fl").replace("ﬀ", "ff")
                  .replace("ﬃ", "ffi").replace("ﬄ", "ffl")).strip()

whole = " ".join(norm("".join(t for t, _ in l)) for l in lines)
compounds = set(re.findall(r"[A-Za-z]+-[A-Za-z]+(?=[ ,.;:?!”’])", whole))

def join(parts):
    """Joins printed lines, healing words split by a line-end hyphen but keeping real compounds."""
    out = ""
    for p in parts:
        p = norm(p)
        a, b = re.search(r"([A-Za-z]+)-$", out), re.match(r"([A-Za-z]+)", p)
        if a and b and p[0].islower():
            out = (out if f"{a[1]}-{b[1]}" in compounds else out[:-1]) + p
        elif out.endswith("—"):
            out += p
        else:
            out = f"{out} {p}".strip()
    return out

days, problems = {}, []
plain = re.sub(r"[\s\-\u00ad]", "", norm(run("pdftotext", "-enc", "UTF-8", pdf, "-")))
for i, line in enumerate(lines):
    m = HEAD.match(norm("".join(t for t, _ in line)))
    if not m:
        continue
    date = dt.date(year, MONTHS.index(m[2]) + 1, int(m[3]))
    key = date.isoformat()
    if DAYS[date.weekday()] != m[1]:
        problems.append(f"{key}: weekday does not match the calendar"); continue
    if key in days:
        problems.append(f"{key}: found twice"); continue
    parts, found = [], None
    for nxt in lines[i + 1:i + 14]:
        # Leading italic spans; punctuation set in roman type does not end the scripture.
        taken, ended = "", False
        for text, italic in nxt:
            if italic or not re.search(r"[A-Za-z]{2,}", text) or text.strip() == "ftn.":
                taken += text
            else:
                ended = True; break
        parts.append(taken)
        found = REF.match(join(parts))
        if found or ended:
            break
    if not found:
        problems.append(f"{key}: no scripture and reference found: {join(parts)[:120]!r}"); continue
    verse = re.sub(r"\.\s\.\s\.", "…", found["t"].strip())
    verse = norm(re.sub(r"\s*…\s*", " … ", verse)).replace(" ,", ",").replace(" .", ".")
    ref = re.sub(r"[;,]?\s*ftn$", "", found["r"].strip().rstrip("."))
    raw = re.sub(r"[\s\-\u00ad]", "", found["t"])
    if raw not in plain:
        problems.append(f"{key}: verse differs between the two extractions")
    if not 8 <= len(verse) <= 400:
        problems.append(f"{key}: verse length {len(verse)} looks wrong")
    days[key] = {"t": verse, "r": ref}

d = dt.date(year, 1, 1)
while d.year == year:
    if d.isoformat() not in days:
        problems.append(f"{d}: missing")
    d += dt.timedelta(days=1)

if problems:
    sys.exit(f"Daily text NOT written. {len(problems)} problem(s):\n- " + "\n- ".join(problems))
out = f"src/data/daily-text/{year}.json"
with open(out, "w", encoding="utf-8") as fh:
    json.dump({"year": year, "days": dict(sorted(days.items()))}, fh, ensure_ascii=False, indent=1)
    fh.write("\n")
print(f"Wrote {out}: {len(days)} days.")
