"""Turn a Bible citation into search text from Don's New King James verses.

A cited chapter and verse is read from the ingested NKJV in Qdrant, then
searched alongside the question. A few passage names are added the same way
Cottle expands a citation. The stored sermons stay Don Nordin's.
"""

from __future__ import annotations

import logging
import os
import re
from functools import lru_cache

_MAX_VERSES = 40
_MAX_CHARS = 1600
_VERSE_LINE = re.compile(r"^(\d{1,3})\s+(\S.*?)\s*$")

logger = logging.getLogger(__name__)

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


def _verse_lines(text: str) -> dict[int, str]:
    found: dict[int, str] = {}
    for raw in (text or "").splitlines():
        match = _VERSE_LINE.match(raw.strip())
        if not match:
            continue
        found[int(match.group(1))] = match.group(2).strip()
    return found


@lru_cache(maxsize=128)
def _chapter_verses(book: str, chapter: int) -> dict[int, str]:
    """New King James verses for one chapter, from the ingested Bible."""
    from qdrant_client import QdrantClient
    from qdrant_client.models import FieldCondition, Filter, MatchValue

    from .bible_refs import canonical_book_key

    stored_book = canonical_book_key(book)
    query_filter = Filter(
        must=[
            FieldCondition(key="chunk_kind", match=MatchValue(value="bible_verse")),
            FieldCondition(key="book", match=MatchValue(value=stored_book)),
            FieldCondition(key="chapter", match=MatchValue(value=int(chapter))),
        ]
    )
    try:
        client = QdrantClient(
            url=os.getenv("QDRANT_URL", "http://127.0.0.1:6333"),
            timeout=15,
        )
        verses: dict[int, str] = {}
        offset = None
        while True:
            points, offset = client.scroll(
                collection_name=os.getenv("QDRANT_COLLECTION", "sermon_brain"),
                scroll_filter=query_filter,
                limit=64,
                offset=offset,
                with_payload=True,
                with_vectors=False,
            )
            for point in points or []:
                payload = getattr(point, "payload", None) or {}
                verses.update(_verse_lines(str(payload.get("text") or "")))
            if offset is None:
                break
        return verses
    except Exception:
        logger.warning("NKJV lookup failed for %s %s", book, chapter, exc_info=True)
        return {}


def _verses(book: str, chapter: int, start: int, end: int) -> list[str]:
    if chapter < 1:
        return []
    start = max(1, start)
    end = min(end, start + _MAX_VERSES - 1)
    chapter_verses = _chapter_verses(book, chapter)
    return [chapter_verses[number] for number in range(start, end + 1) if chapter_verses.get(number)]


def _display_book(book: str) -> str:
    return " ".join(part.upper() if part.isdigit() else part.capitalize() for part in book.split())


def cited_text(text: str) -> str:
    """Numbered New King James verses for citations in the question. Empty when there are none."""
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
