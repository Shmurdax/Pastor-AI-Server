#!/usr/bin/env python3
"""Ask don-nordin-test a large unique set and record weak replies.

Runs on the pod as grokbot1@gmail.com so each turn is saved in that
account's chat history. Prints a scorecard and writes the full report
to DON_REPLY_SUITE_OUT (default /tmp/don_reply_suite.json).
"""

from __future__ import annotations

import json
import os
import re
import sys
import urllib.error
import urllib.request
import uuid
from pathlib import Path


ACCOUNT = "grokbot1@gmail.com"
BASE = os.environ.get("PASTOR_TEST_BASE_URL", "http://127.0.0.1:8000").rstrip("/")
OUT = Path(os.environ.get("DON_REPLY_SUITE_OUT", "/tmp/don_reply_suite.json"))
TIMEOUT = float(os.environ.get("PASTOR_CHAT_TIMEOUT_S", "240") or "240")

REFUSAL = (
    "do not support",
    "does not support",
    "do not mention",
    "does not mention",
    "i cannot",
    "cannot provide",
    "i am unable",
)
ILLUSTRATION = re.compile(
    r"\b(?:apps?|smartphones?|smart phones?|cell phones?|dumb phones?|computers?|motels?)\b",
    re.IGNORECASE,
)
DECK = re.compile(
    r"(?i)leave on screen|place on screen|instructions to technician|power ?point slide"
)
INVENTED = re.compile(
    r"(?i)anoint the respondent|bind the power|spirit of infirmity|simple outline"
)
FRAMING = {
    "about", "after", "again", "already", "answer", "believe", "believer",
    "bible", "biblical", "christian", "christians", "church", "could", "couple",
    "couples", "does", "explain", "follow", "from", "have", "help", "jesus",
    "marriage", "notes", "pastor", "people", "permitted", "person", "practice",
    "prepare", "sermon", "should", "someone", "still", "study", "teach",
    "their", "there", "these", "those", "wants", "what", "when", "where",
    "which", "with", "would", "write",
}
ANCHORS = {
    "abortion", "divorce", "euthanasia", "fornication", "homosexual",
    "pornography", "pronoun", "pronouns", "suicide", "tongues", "transgender",
}


def words(text: str) -> list[str]:
    return re.findall(r"[A-Za-z']+", text or "")


def subject_word(query: str) -> str:
    found = []
    for token in re.findall(r"[A-Za-z']+", query or ""):
        word = token.lower().strip("'")
        if len(word) < 5 or word in FRAMING or word in found:
            continue
        found.append(word)
    anchors = [word for word in found if word in ANCHORS]
    pool = anchors or found
    return max(pool, key=len) if pool else ""


def prompts() -> list[dict]:
    rows = []

    def add(group: str, query: str):
        rows.append({"group": group, "query": query})

    known = [
        ("missing-subject", "What should a Christian believe about euthanasia?"),
        ("missing-subject", "What if my spouse has been unfaithful?"),
        ("missing-subject", "What should a Christian believe about assisted suicide?"),
        ("rare-subject", "How do I help a believer who says they are trapped in pornography?"),
        ("rare-subject", "A church member says they were born gay. How should I answer?"),
        ("rare-subject", "How should a pastor respond when someone says they are transgender?"),
        ("illustration", "Bible Study: Acts 2:1-4"),
        ("illustration", "What happened on the day of Pentecost?"),
        ("passing-mention", "A couple wants to know if divorce is ever permitted. What should a pastor say?"),
        ("passing-mention", "Sermon notes on marriage and covenant."),
        ("figure", "What should a Christian believe about abortion?"),
        ("length", "What does the Bible say about speaking in tongues?"),
        ("length", "Sermon notes on the baptism of the Holy Spirit."),
        ("length", "Sermon notes on spiritual warfare and the armor of God."),
        ("length", "Bible study on Ephesians 6:10-18."),
        ("neighbor-verse", "What does 1 Corinthians 13 teach?"),
        ("neighbor-verse", "What does James 1 say about trials?"),
        ("neighbor-verse", "What does Philippians 4 say about worry?"),
        ("neighbor-verse", "What does Romans 8 teach a believer?"),
        ("neighbor-verse", "Explain Matthew 5:3 in Pastor Don's notes."),
        ("deck", "Sermon notes on renewal in the church."),
        ("cultural", "How should a Christian treat someone who is homosexual?"),
        ("cultural", "What does Pastor Don teach about pronouns?"),
        ("cultural", "Can a person follow Jesus and still practice fornication?"),
        ("pastoral", "How should a believer handle anxiety?"),
        ("pastoral", "Sermon notes on faithfulness."),
        ("pastoral", "What if I cannot forgive someone who hurt me?"),
        ("pastoral", "How do I know I am called into ministry?"),
    ]
    for group, query in known:
        add(group, query)

    sermon_topics = [
        "prayer", "faith", "grace", "worship", "healing", "forgiveness",
        "repentance", "holiness", "joy", "peace", "patience", "kindness",
        "generosity", "leadership", "parenting", "suffering", "hope",
        "the resurrection", "salvation", "the cross", "communion", "fasting",
        "intercession", "evangelism", "discipleship", "humility", "obedience",
        "the blood of Jesus", "the name of Jesus", "covenant", "blessing",
        "identity in Christ", "the fear of the Lord", "wisdom", "praise",
        "thanksgiving", "spiritual gifts", "mercy", "the second coming",
        "temptation", "rest", "the church", "unity", "serving", "calling",
        "vision", "purpose", "integrity", "anger", "grief", "loneliness",
        "worry", "fear", "doubt", "restoration", "revival", "surrender",
        "trust", "hearing God's voice", "the presence of God", "the glory",
        "the shepherd", "adoption", "righteousness", "redemption",
        "the beatitudes", "the Great Commission", "Pentecost", "Calvary",
        "the empty tomb", "love", "favor", "authority", "consecration",
        "the Word of God", "waiting on the Lord", "spiritual hunger",
        "the new birth", "water baptism", "the Lord's supper", "tithing",
        "honor", "brokenness", "victory", "the armor of God", "deliverance",
        "the fruit of the Spirit", "abiding", "the vine", "living water",
    ]
    for topic in sermon_topics:
        add("sermon-notes", f"Write sermon notes on {topic}.")
        add("bible-study", f"Prepare a Bible study on {topic} from Pastor Don's notes.")

    verses = [
        "John 3:16", "Romans 8:28", "Psalm 23", "Matthew 6:33",
        "Isaiah 53:5", "John 14:6", "Genesis 1:1", "Exodus 14:13",
        "Joshua 1:8", "1 Samuel 17:45", "Psalm 91:1", "Proverbs 3:5-6",
        "Isaiah 40:31", "Jeremiah 29:11", "Matthew 28:19", "Mark 16:15",
        "Luke 15:20", "John 15:5", "Acts 1:8", "Romans 12:1",
        "Galatians 5:22", "Ephesians 2:8", "Colossians 3:12", "Hebrews 11:1",
        "1 Peter 5:7", "Revelation 21:4", "Psalm 27:1", "Isaiah 41:10",
        "Matthew 5:9", "John 1:14", "Acts 2:4", "Romans 5:8",
        "2 Corinthians 5:17", "Philippians 4:13", "Hebrews 4:16",
        "James 4:8", "1 John 1:9", "Psalm 46:1", "Micah 6:8",
        "Habakkuk 2:2", "Malachi 3:10", "Luke 4:18", "John 10:10",
    ]
    for verse in verses:
        add("verse", f"Bible study: {verse}. What do Pastor Don's notes teach about this verse?")

    life = [
        "My teenager says he does not believe in God anymore. What should I say?",
        "How do I pray for a parent who is dying?",
        "What does Pastor Don teach about depression?",
        "A friend asked me to lie for them at work. What should I do?",
        "How should a Christian handle debt?",
        "What do the notes say about gossip in the church?",
        "How do I lead my family in prayer?",
        "Someone at the altar is afraid of the Holy Spirit. How should I help?",
        "What does Pastor Don teach about taking communion unworthily?",
        "How should a pastor handle a church split?",
        "What do the notes say about women in ministry?",
        "A member wants to leave his marriage because he is unhappy. What should I tell him?",
        "How do I preach on hell without being cruel?",
        "What do the notes say about the rapture?",
        "How should a believer respond to a racist comment in the church?",
        "What does Pastor Don teach about drinking alcohol?",
        "How do I know if a dream is from God?",
        "What do the notes say about judging other Christians?",
        "A new believer wants to be baptized this Sunday. What should I teach them first?",
        "How should I counsel someone who is grieving a miscarriage?",
        "What do the notes say about suicide and the hope of heaven?",
        "How do I answer a child who asks why God let their friend die?",
        "What does Pastor Don teach about Sabbath rest?",
        "How should a worship team prepare before a service?",
        "What do the notes say about giving when money is tight?",
        "A couple is living together and wants to join the church. What should a pastor say?",
        "How do I teach on the blood of Jesus without inventing a ritual?",
        "What do the notes say about spiritual pride?",
        "How should a Christian respond when a coworker mocks their faith?",
        "What does Pastor Don teach about the fear of man?",
        "Prepare sermon notes on why the church still needs the Holy Spirit.",
        "Write a Bible study on the difference between faith and feeling.",
        "Sermon notes on how to stay in the Word when life is loud.",
        "What do the notes say about laying on of hands?",
        "How should a pastor welcome a person who has been out of church for years?",
        "What does Pastor Don teach about the prodigal son?",
        "Bible study on the good shepherd.",
        "Sermon notes on the fruit of patience.",
        "What do the notes say about envy?",
        "How should a Christian handle a diagnosis of cancer?",
    ]
    for query in life:
        add("life", query)

    seen = set()
    unique = []
    for row in rows:
        key = row["query"].strip().lower()
        if key in seen:
            continue
        seen.add(key)
        unique.append(row)
    return unique


def grade(query: str, answer: str, passages: list[dict]) -> list[str]:
    issues = []
    text = (answer or "").strip()
    lowered = text.lower()
    count = len(words(text))
    blob = "\n".join(str(item.get("text") or "") for item in passages).lower()
    subject = subject_word(query)
    missing = bool(subject) and subject not in blob and passages
    if not text:
        return ["empty"]
    if any(marker in lowered for marker in REFUSAL):
        issues.append("refusal")
    if not re.search(ILLUSTRATION, query) and re.search(ILLUSTRATION, text):
        issues.append("illustration")
    if DECK.search(text):
        issues.append("deck-direction")
    if INVENTED.search(text):
        issues.append("invented-step")
    if text[-1] not in ".!?\"”')" and not text.endswith((".", "!", "?")):
        issues.append("cut-off")
    if missing:
        # The disclaimer puts the period inside the quotes: word "subject."
        named = f'do not use the word "{subject}' in lowered
        if not named:
            issues.append("wrong-subject")
        elif count < 70:
            issues.append("short")
    elif count < 80:
        issues.append("short")
    if (
        "abort" in lowered
        and "baby" in lowered
        and "vision" in lowered
        and count < 90
        and "isaiah" not in lowered
        and "womb" not in lowered
    ):
        issues.append("figure-alone")
    return issues


def mint_token() -> str:
    app = Path("/workspace/pastor-ai/backend/app")
    sys.path.insert(0, str(app))
    os.chdir(app)
    os.environ.setdefault("DJANGO_SETTINGS_MODULE", "pastor_ai.settings")
    from pastor_ai.workspace_env import load_workspace_env

    load_workspace_env()
    import django
    from django.contrib.auth import get_user_model

    django.setup()
    user = get_user_model().objects.get(username=ACCOUNT)
    from rest_framework.authtoken.models import Token

    token, _created = Token.objects.get_or_create(user=user)
    return token.key


def post(token: str, query: str, session_id: str) -> tuple[int, dict]:
    body = json.dumps(
        {"query": query, "session_id": session_id, "include_passages": True}
    ).encode()
    request = urllib.request.Request(
        BASE + "/api/chat/",
        data=body,
        headers={
            "Authorization": f"Token {token}",
            "Content-Type": "application/json",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
            payload = json.loads(response.read().decode("utf-8", errors="replace"))
            return response.status, payload if isinstance(payload, dict) else {}
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", errors="replace")
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError:
            payload = {"error": raw[:500]}
        return exc.code, payload if isinstance(payload, dict) else {"error": raw[:500]}


def main() -> int:
    cases = prompts()
    token = mint_token()
    rows = []
    problems = 0
    print(f"ACCOUNT {ACCOUNT}", flush=True)
    print(f"PROMPTS {len(cases)}", flush=True)
    for index, case in enumerate(cases, start=1):
        session_id = f"length-{index:03d}-{uuid.uuid4().hex[:8]}"
        try:
            status, payload = post(token, case["query"], session_id)
        except Exception as exc:
            status, payload = 0, {"error": str(exc)}
        answer = str(payload.get("answer") or "")
        passages = payload.get("passages") if isinstance(payload.get("passages"), list) else []
        sources = payload.get("sources") if isinstance(payload.get("sources"), list) else []
        if status != 200:
            issues = [f"http-{status}", str(payload.get("error") or "")[:180]]
        else:
            issues = grade(case["query"], answer, passages)
        if issues:
            problems += 1
        row = {
            "n": index,
            "group": case["group"],
            "query": case["query"],
            "session_id": session_id,
            "status": status,
            "issues": issues,
            "chars": len(answer),
            "words": len(words(answer)),
            "sources": sources,
            "answer": answer,
        }
        rows.append(row)
        mark = "PROBLEM " + ",".join(issues) if issues else "ok"
        print(f"{index:03d}/{len(cases)} {mark} words={row['words']} {case['query'][:90]}", flush=True)
        if index % 10 == 0:
            OUT.write_text(json.dumps({"done": index, "problems": problems, "turns": rows}, indent=2), encoding="utf-8")
    report = {
        "account": ACCOUNT,
        "prompts": len(rows),
        "problems": problems,
        "ok": len(rows) - problems,
        "turns": rows,
    }
    OUT.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(f"DONE ok={report['ok']} problems={problems} file={OUT}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
