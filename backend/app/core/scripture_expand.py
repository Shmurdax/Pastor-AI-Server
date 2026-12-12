"""Turn a Bible citation into search text from the King James wording.

This is the same expansion Cottle Library uses: verse text plus a few
passage names, searched alongside the question. The stored sermons stay
Don Nordin's.
"""

from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path

_DATA = Path(__file__).resolve().parent / "data" / "en_kjv.json"
_MAX_VERSES = 40
_MAX_CHARS = 1600

_BOOKS = (
    ("genesis", "gen", "ge", "gn"),
    ("exodus", "exo", "ex"),
    ("leviticus", "lev", "le", "lv"),
    ("numbers", "num", "nu", "nm"),
    ("deuteronomy", "deut", "de", "dt"),
    ("joshua", "josh", "jos"),
    ("judges", "judg", "jdg"),
    ("ruth", "ru"),
    ("1 samuel", "1samuel", "1 sam", "1sam", "i samuel"),
    ("2 samuel", "2samuel", "2 sam", "2sam", "ii samuel"),
    ("1 kings", "1kings", "1 kgs", "i kings"),
    ("2 kings", "2kings", "2 kgs", "ii kings"),
    ("1 chronicles", "1chronicles", "1 chr", "i chronicles"),
    ("2 chronicles", "2chronicles", "2 chr", "ii chronicles"),
    ("ezra", "ezr"),
    ("nehemiah", "neh", "ne"),
    ("esther", "est"),
    ("job",),
    ("psalms", "psalm", "psa", "ps", "psm"),
    ("proverbs", "prov", "pr"),
    ("ecclesiastes", "eccl", "ecc"),
    ("song of solomon", "song of songs", "canticles", "song"),
    ("isaiah", "isa", "is"),
    ("jeremiah", "jer", "je"),
    ("lamentations", "lam"),
    ("ezekiel", "ezek", "eze"),
    ("daniel", "dan", "da"),
    ("hosea", "hos"),
    ("joel",),
    ("amos",),
    ("obadiah", "obad", "ob"),
    ("jonah",),
    ("micah", "mic"),
    ("nahum", "nah"),
    ("habakkuk", "hab"),
    ("zephaniah", "zeph", "zep"),
    ("haggai", "hag"),
    ("zechariah", "zech", "zec"),
    ("malachi", "mal"),
    ("matthew", "matt", "mat", "mt"),
    ("mark", "mrk", "mk"),
    ("luke", "luk", "lk"),
    ("john", "joh", "jn"),
    ("acts", "act"),
    ("romans", "rom", "ro"),
    ("1 corinthians", "1corinthians", "1 cor", "1cor", "i corinthians"),
    ("2 corinthians", "2corinthians", "2 cor", "2cor", "ii corinthians"),
    ("galatians", "gal", "ga"),
    ("ephesians", "eph"),
    ("philippians", "phil", "php"),
    ("colossians", "col"),
    ("1 thessalonians", "1thessalonians", "1 thess", "1thess", "i thessalonians"),
    ("2 thessalonians", "2thessalonians", "2 thess", "2thess", "ii thessalonians"),
    ("1 timothy", "1timothy", "1 tim", "1tim", "i timothy"),
    ("2 timothy", "2timothy", "2 tim", "2tim", "ii timothy"),
    ("titus", "tit"),
    ("philemon", "phm"),
    ("hebrews", "heb"),
    ("james", "jas"),
    ("1 peter", "1peter", "1 pet", "1pet", "i peter"),
    ("2 peter", "2peter", "2 pet", "2pet", "ii peter"),
    ("1 john", "1john", "1 jn", "i john"),
    ("2 john", "2john", "2 jn", "ii john"),
    ("3 john", "3john", "3 jn", "iii john"),
    ("jude",),
    ("revelation", "rev", "re", "apocalypse"),
)

_ALIAS = {}
for _names in _BOOKS:
    for _alias in _names:
        _ALIAS[_alias] = _names[0]


def _canon(value: str) -> str:
    return re.sub(r"\s+", " ", value.strip().lower())


def _compile_ref() -> re.Pattern:
    """Match a known book name, including one that follows other words.

    A looser 'up to three words' pattern treats 'What does Matthew 5:3' as
    one unknown book and drops the citation.
    """
    names = sorted(_ALIAS, key=len, reverse=True)
    book = "|".join(re.escape(name) for name in names)
    return re.compile(
        rf"(?<![A-Za-z])(?P<book>{book})\s+"
        rf"(?P<chapter>\d{{1,3}})(?::(?P<start>\d{{1,3}})(?:\s*[-–—]\s*(?P<end>\d{{1,3}}))?)?",
        re.IGNORECASE,
    )


_REF = _compile_ref()


@lru_cache(maxsize=1)
def _bible() -> dict[str, list[list[str]]]:
    if not _DATA.is_file():
        return {}
    books: dict[str, list[list[str]]] = {}
    for book in json.loads(_DATA.read_text(encoding="utf-8")):
        chapters = book.get("chapters") or []
        keys = {_canon(str(book.get("name") or "")), _canon(str(book.get("abbrev") or ""))}
        keys.discard("")
        canonical = next((_ALIAS[key] for key in keys if key in _ALIAS), None)
        if canonical:
            keys.add(canonical)
        for key in keys:
            books[key] = chapters
    return books


def _book_name(raw: str) -> str | None:
    name = _canon(raw)
    if name in _ALIAS:
        return _ALIAS[name]
    squeezed = name.replace(" ", "")
    for alias, canonical in _ALIAS.items():
        if alias.replace(" ", "") == squeezed:
            return canonical
    return None


def references(text: str) -> list[tuple[str, int, int, int]]:
    """Return (book, chapter, start verse, end verse) citations found in text."""
    found = []
    for match in _REF.finditer(text or ""):
        book = _book_name(match.group("book"))
        if book is None:
            continue
        chapter = int(match.group("chapter"))
        start = int(match.group("start") or 1)
        end = int(match.group("end") or start)
        if end < start:
            start, end = end, start
        found.append((book, chapter, start, end))
    return found


def _labels(book: str, chapter: int, start: int, end: int) -> list[str]:
    labels: list[str] = []
    if book == "matthew" and chapter == 5:
        labels.append("Sermon on the Mount")
        if start <= 12 and end >= 1:
            labels.append("Beatitudes")
            labels.append("blessed are the poor in spirit")
        if start <= 2 and end >= 1:
            labels.append("he went up into a mountain and when he was set he taught")
    if book == "romans" and chapter == 8 and start <= 28 <= end:
        labels.append("all things work together for good to them that love God")
        labels.append("the called according to his purpose")
    return labels


def _verses(book: str, chapter: int, start: int, end: int) -> list[str]:
    chapters = _bible().get(book) or []
    if chapter < 1 or chapter > len(chapters):
        return []
    verses = chapters[chapter - 1]
    start = max(1, start)
    end = min(len(verses), end, start + _MAX_VERSES - 1)
    return [str(verses[index - 1]) for index in range(start, end + 1) if verses[index - 1]]


def _display_book(book: str) -> str:
    return " ".join(part.upper() if part.isdigit() else part.capitalize() for part in book.split())


def cited_text(text: str) -> str:
    """Numbered King James verses for citations in the question. Empty when there are none."""
    blocks = []
    for book, chapter, start, end in references(text):
        verses = _verses(book, chapter, start, end)
        if not verses:
            continue
        last = start + len(verses) - 1
        heading = (
            f"{_display_book(book)} {chapter}:{start}"
            if start == last
            else f"{_display_book(book)} {chapter}:{start}-{last}"
        )
        lines = [heading]
        lines.extend(f"{start + offset} {verse}" for offset, verse in enumerate(verses))
        blocks.append("\n".join(lines))
    return "\n\n".join(blocks)


def expand_query(text: str) -> str:
    """Verse wording and passage names to search alongside the user's prompt."""
    pieces: list[str] = []
    seen: set[str] = set()
    for book, chapter, start, end in references(text):
        for label in _labels(book, chapter, start, end):
            if label not in seen:
                seen.add(label)
                pieces.append(label)
        for verse in _verses(book, chapter, start, end):
            if verse not in seen:
                seen.add(verse)
                pieces.append(verse)
    expanded = " ".join(pieces).strip()
    if len(expanded) > _MAX_CHARS:
        expanded = expanded[:_MAX_CHARS].rsplit(" ", 1)[0]
    return expanded
