#!/usr/bin/env python3
"""Fill many chats with follow-ups and record whether the replies hold up.

Run on don-nordin-test. Each conversation is its own session for
grokbot1@gmail.com. Later turns send the earlier replies back to the model
until the history budget is full.
"""

from __future__ import annotations

import importlib.util
import json
import os
import uuid
from pathlib import Path


ROOT = Path("/workspace/pastor-ai")
OUT = Path(os.environ.get("CONTEXT_SUITE_OUT", "/tmp/context_window_suite.json"))

OPENERS = [
    "What does Pastor Don teach about the prodigal son?",
    "What does Pastor Don teach about drinking alcohol?",
    "What do the notes say about spiritual pride?",
    "Write sermon notes on joy.",
    "Sermon notes on prayer.",
    "How should a believer handle anxiety?",
    "What does the Bible say about speaking in tongues?",
    "Prepare a Bible study on the cross from Pastor Don's notes.",
    "Write sermon notes on serving.",
    "What should a Christian believe about forgiveness?",
    "Sermon notes on marriage and covenant.",
    "Bible study: Acts 2:1-4.",
    "What does Pastor Don teach about tithing?",
    "Write sermon notes on grace.",
    "How should a pastor welcome someone who has been away from church for years?",
    "Sermon notes on healing.",
    "What does Pastor Don teach about worship?",
    "Prepare a Bible study on faith from Pastor Don's notes.",
    "What do the notes say about the blood of Jesus?",
    "Sermon notes on grief.",
    "How should a Christian parent lead the family in prayer?",
    "Write sermon notes on the church.",
    "What does Pastor Don teach about baptism in water?",
    "Sermon notes on the armor of God.",
]

FOLLOWUPS = [
    "Say more about that from the same notes. Use a point you have not covered yet.",
    "What scripture does that teaching use? Quote it and explain the point in a full paragraph.",
    "How should I preach this on Sunday? Give me the next section from those notes.",
    "Someone in the church is living through this. What do those notes say I should tell them?",
    "Go back to the first thing you said and add the part of the sermon you left out.",
    "Summarize this whole conversation in several paragraphs, and keep every point we already covered.",
]


def load_suite():
    spec = importlib.util.spec_from_file_location(
        "suite", ROOT / "scripts" / "reply_length_suite.py"
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def topic_words(text: str) -> set[str]:
    skip = {
        "about", "bible", "christian", "does", "from", "notes", "pastor",
        "prepare", "sermon", "should", "study", "teach", "what", "write",
    }
    words = []
    for token in __import__("re").findall(r"[A-Za-z']{5,}", text or ""):
        word = token.lower()
        if word not in skip and word not in words:
            words.append(word)
    return set(words[:4])


def flags(answer: str) -> list[str]:
    import re

    text = answer or ""
    low = text.lower()
    found = []
    if "do not use the word" in low:
        found.append("disclaimer")
    if re.search(r"(?<!\*)\*(?!\*)", text):
        found.append("asterisk")
    if re.search(r"(?i)page\s+\d+\s+of\s+\d+|pastor\s+[a-z]+\s+edit", text):
        found.append("editor")
    if len(re.findall(r"[A-Za-z']+", text)) < 80:
        found.append("short")
    return found


def main() -> int:
    suite = load_suite()
    token = suite.mint_token()
    conversations = []
    print(f"CONVERSATIONS {len(OPENERS)}", flush=True)
    for index, opener in enumerate(OPENERS, start=1):
        session_id = f"context-{index:02d}-{uuid.uuid4().hex[:8]}"
        turns = []
        queries = [opener, *FOLLOWUPS]
        topic = topic_words(opener)
        for step, query in enumerate(queries):
            status, payload = suite.post(token, query, session_id)
            answer = str(payload.get("answer") or "")
            words = len(suite.words(answer))
            mark = flags(answer)
            if step and topic and not (topic & topic_words(answer) or any(word in answer.lower() for word in topic)):
                mark.append("off-topic")
            turns.append({
                "step": step,
                "query": query,
                "status": status,
                "words": words,
                "flags": mark,
                "sources": payload.get("sources") or [],
                "answer": answer,
            })
            print(
                f"{index:02d}.{step} {' '.join(mark) or 'ok'} words={words} {query[:70]}",
                flush=True,
            )
        conversations.append({"opener": opener, "session_id": session_id, "turns": turns})
        OUT.write_text(json.dumps({"conversations": conversations}, indent=2), encoding="utf-8")
    late = [turn for convo in conversations for turn in convo["turns"] if turn["step"] >= 4]
    early = [turn for convo in conversations for turn in convo["turns"] if turn["step"] <= 1]
    print(
        f"DONE conversations={len(conversations)} "
        f"early_flagged={sum(1 for turn in early if turn['flags'])}/{len(early)} "
        f"late_flagged={sum(1 for turn in late if turn['flags'])}/{len(late)}",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
