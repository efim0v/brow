#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (C) 2026 Artem Efimov

"""The numbers and the dates of the release page, in its three languages (stdlib only).

A page holds them once, in <script type="application/json" id="release-data">. Everything a reader
sees comes from there, written into the page so that it also shows without JavaScript.

  python3 release_page.py fill <site-dir> <numbers.json>   write the numbers into the pages
  python3 release_page.py render <site-dir>                draw the pages from their own numbers
  python3 release_page.py check <site-dir>                 fails if a page may not be published

numbers.json has the keys of the block on the page. The times are seconds, medians of one
interleaved run of 0.5.2 and 0.6 on the same Mac with the same data:
  sessions_shown     from launch until the list of sessions can be clicked
  projects_scanned   until every project is listed with its branches
  branch_picked      from picking a branch in Stats until its numbers are there
  lines_counted      from opening Stats after a restart until the count is complete

Under "proved" stands the day on which the finished app was seen to do what the pages say. What it
does not do yet is taken off the pages, and off PROVED here, before they are published.
"""
import json
import pathlib
import re
import sys

PAGES = {"en": "0.6", "ru": "ru/0.6", "zh": "zh-cn/0.6"}
PAIRS = ("sessions_shown", "projects_scanned", "branch_picked", "lines_counted")
FACTS = ("released", "measured", "mac", "repositories", "sessions", "runs")
PROVED = {
    "messages": "a session has written to one on another account by name, and the two have booked a shared server",
    "answer_wakes": "an answer given in Brow has woken a session that stood idle, without a click",
    "old_menu_gone": "Resume as, Copy to account and Share with all accounts are out of the app and its docs",
}
BLOCK = re.compile(r'(<script type="application/json" id="release-data">)(.*?)(</script>)', re.S)
MONTHS = {
    "en": "January February March April May June July August September October November December".split(),
    "ru": "января февраля марта апреля мая июня июля августа сентября октября ноября декабря".split(),
}
WORDS = {
    "en": {"null": "to be measured", "date": "date to be set", "second": "&nbsp;s", "times": "{}&nbsp;times faster",
           "note": "Preview. The speed is not measured yet, the release has no date, and some of this is still being finished."},
    "ru": {"null": "ещё не измерено", "date": "дата будет позже", "second": "&nbsp;с", "times": "быстрее в&nbsp;{}&nbsp;раз{}",
           "note": "Черновик. Скорость ещё не измерена, даты релиза пока нет, кое-что ещё доделывается."},
    "zh": {"null": "待测量", "date": "日期待定", "second": "&nbsp;秒", "times": "速度是原来的&nbsp;{}&nbsp;倍",
           "note": "预览版。速度还没有测量，发布日期也未定，有些功能还没做完。"},
}


def number(value, lang):
    text = f"{value:.0f}" if value >= 10 else f"{value:.1f}" if value >= 1 else f"{value:.2f}"
    return text.replace(".", ",") if lang == "ru" else text


def times(before, after, lang):
    """How many times faster, rounded down so that the page never says more than was measured."""
    ratio = before / after
    if ratio >= 100:
        ratio = int(ratio // 10 * 10)
    elif ratio >= 10:
        ratio = int(ratio)
    else:
        ratio = int(ratio * 10) / 10
        ratio = int(ratio) if ratio == int(ratio) else ratio
    shown = str(ratio).replace(".", ",") if lang == "ru" else str(ratio)
    ending = "а" if isinstance(ratio, float) or (ratio % 10 in (2, 3, 4) and ratio % 100 not in (12, 13, 14)) else ""
    return WORDS[lang]["times"].format(shown, ending) if lang == "ru" else WORDS[lang]["times"].format(shown)


def day(iso, lang):
    year, month, date = (int(part) for part in iso.split("-"))
    if lang == "zh":
        return f"{year}&nbsp;年&nbsp;{month}&nbsp;月&nbsp;{date}&nbsp;日"
    return f"{date}&nbsp;{MONTHS[lang][month - 1]} {year}" + ("&nbsp;г." if lang == "ru" else "")


def problems(data):
    """What keeps these numbers from being published."""
    found = [f"{key} is null" for key in FACTS if data.get(key) is None]
    found += [f"proved.{key} is null: {what}" for key, what in PROVED.items() if not data.get("proved", {}).get(key)]
    for key in PAIRS:
        pair = data["seconds"][key]
        if pair["before"] is None or pair["after"] is None:
            found.append(f"seconds.{key} is null")
        elif not 0 < pair["after"] < pair["before"]:
            found.append(f"seconds.{key} is not faster: {pair['before']} -> {pair['after']}")
    return found


def draw(page, lang):
    """The page with everything that shows a number written anew from its data block."""
    data, words = json.loads(BLOCK.search(page).group(2)), WORDS[lang]
    shown = {key: data[key] for key in ("mac", "repositories", "sessions", "runs")}
    shown["measured"] = data["measured"] and day(data["measured"], lang)
    shown["released"] = day(data["released"], lang) if data["released"] else words["date"]
    for key in PAIRS:
        before, after = data["seconds"][key]["before"], data["seconds"][key]["after"]
        known = before is not None and after is not None
        for name, value in (("before", before), ("after", after)):
            shown[f"{key}.{name}"] = None if value is None else number(value, lang) + words["second"]
        shown[f"{key}.times"] = times(before, after, lang) if known else None
        state = f' style="--k:{after / before:.4f}"' if known else ""
        page = re.sub(rf'<div class="pair[^"]*" data-pair="{key}"[^>]*>',
                      f'<div class="pair{"" if known else " is-null"}" data-pair="{key}"{state}>', page)
    for key, value in shown.items():
        text = str(value) if value is not None else words["null"] if key.endswith(".times") else "…"
        page = re.sub(rf'(<(\w+)[^>]*\bdata-n="{re.escape(key)}"[^>]*>).*?(</\2>)', lambda m: m[1] + text + m[3], page)
    released = data["released"]
    page = re.sub(r'(<time data-n="released" datetime=")[^"]*', lambda m: m[1] + (released or ""), page)
    page = re.sub(r'("date(?:Published|Modified)": )(?:null|"[^"]*")', lambda m: m[1] + json.dumps(released), page)
    page = re.sub(r'(<meta property="article:published_time" content=")[^"]*', lambda m: m[1] + (released or "null"), page)
    note = f'<p class="preview" role="note">{words["note"]}</p>' if problems(data) else ""
    return re.sub(r"<!-- preview -->(?:<p class=\"preview\".*?</p>)?", "<!-- preview -->" + note, page)


def main():
    command, site = sys.argv[1], pathlib.Path(sys.argv[2])
    files = {lang: site / folder / "index.html" for lang, folder in PAGES.items()}
    if command == "check":
        errors, blocks = [], set()
        for lang, file in files.items():
            page = file.read_text(encoding="utf-8")
            data = json.loads(BLOCK.search(page).group(2))
            blocks.add(json.dumps(data, sort_keys=True))
            errors += [f"{file}: {problem}" for problem in problems(data)]
            if draw(page, lang) != page:
                errors.append(f"{file}: the page and its numbers differ; run release_page.py render")
        if len(blocks) > 1:
            errors.append("the three languages have different numbers")
        print("\n".join(errors) or "OK: the release pages have all their numbers")
        return 1 if errors else 0
    if command == "fill":
        data = json.loads(pathlib.Path(sys.argv[3]).read_text(encoding="utf-8"))
        found = problems(data)
        if found:
            print("\n".join(found))
            return 1
        block = json.dumps({**{key: data[key] for key in FACTS}, "seconds": {key: data["seconds"][key] for key in PAIRS},
                            "proved": {key: data["proved"][key] for key in PROVED}},
                           indent=2, ensure_ascii=False)
        sitemap = site / "sitemap.xml"
        listed = sitemap.read_text(encoding="utf-8")
        for file in files.values():
            page = file.read_text(encoding="utf-8")
            file.write_text(BLOCK.sub(lambda m: f"{m[1]}\n{block}\n{m[3]}", page), encoding="utf-8")
        for folder in PAGES.values():
            listed = re.sub(rf"(/brow/{re.escape(folder)}/</loc>\s*<lastmod>)[^<]*", lambda m: m[1] + data["released"], listed)
        sitemap.write_text(listed, encoding="utf-8")
    elif command != "render":
        raise SystemExit(__doc__)
    for lang, file in files.items():
        file.write_text(draw(file.read_text(encoding="utf-8"), lang), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
