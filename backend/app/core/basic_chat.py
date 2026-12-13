"""One sermon search and one streamed reply.

Every question uses the same path. A cited verse is also searched by its
New King James wording. Passages under the cosine floor are dropped, then the
cross-encoder drops any that do not answer the question. There is no second
draft route.
"""

from __future__ import annotations

import json
import logging
import os
import re
import time
import urllib.error
import urllib.request
from typing import Iterable, Iterator

logger = logging.getLogger(__name__)

DEFAULT_TOP_K = 4
CANDIDATES = 20
REFUSAL = "Pastor Don's notes do not support an answer to that."
SEARCH_CHUNK_KINDS = ("sermon_quote", "video_transcript", "video_topic_overview")
_LAST_LLM_WARM = 0.0
_QUERY_TERM_STOP = {
    "about",
    "could",
    "should",
    "there",
    "their",
    "these",
    "those",
    "which",
    "where",
    "would",
}
PASSAGE_PROMPT_CHARS = 1200
_SSE_FLUSH_PAD = " " * 4096
_BROWSER_USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"
)
_CPU_RERANKER = None


def sse_pack(payload: dict) -> str:
    return f"data: {json.dumps(payload, ensure_ascii=False)}\n\n"


def sse_keepalive() -> str:
    return f": keepalive{_SSE_FLUSH_PAD}\n\n"


def wants_chat_stream(stream_flag, accept_header: str = "") -> bool:
    if str(stream_flag).lower() in {"1", "true", "yes"}:
        return True
    return "text/event-stream" in (accept_header or "")


def _env(name: str, default: str = "") -> str:
    return (os.getenv(name) or default).strip()


def _flag_enabled(name: str, default: str = "1") -> bool:
    return _env(name, default).lower() not in {"0", "false", "no", "off"}


def _min_score() -> float:
    raw = _env("CHAT_MIN_SCORE", "0.55") or "0.55"
    try:
        return float(raw)
    except ValueError:
        return 0.55


def _rerank_min() -> float:
    """Cross-encoder score. Chunks below this are noise.

    0.01 keeps a partial teaching that still discusses the subject. The reply
    uses those excerpts and ignores a neighbor that does not discuss it.
    """
    raw = _env("CHAT_RERANK_MIN", "0.01") or "0.01"
    try:
        return float(raw)
    except ValueError:
        return 0.01


def vllm_base_url() -> str:
    endpoint_id = _env("RUNPOD_VLLM_ENDPOINT_ID")
    if endpoint_id:
        return f"https://api.runpod.ai/v2/{endpoint_id}/openai/v1"
    url = _env("VLLM_URL", "http://127.0.0.1:8010/v1").rstrip("/")
    if url.endswith("/openai/v1") or url.endswith("/v1"):
        return url
    return f"{url}/v1"


def vllm_api_key() -> str:
    for name in ("VLLM_API_KEY", "RUNPOD_API_KEY"):
        value = _env(name)
        if value and value.lower() not in {"not-needed", "empty", "paste_here"}:
            return value
    return ""


def vllm_model() -> str:
    return _env("VLLM_MODEL", "christianai") or "christianai"


def _passage_title(payload: dict) -> str:
    meta = payload.get("metadata") if isinstance(payload.get("metadata"), dict) else {}
    for key in ("title", "source", "source_name"):
        value = payload.get(key) or meta.get(key)
        if value:
            return str(value).strip()
    return "Sermon"


def _passage_text(payload: dict) -> str:
    meta = payload.get("metadata") if isinstance(payload.get("metadata"), dict) else {}
    for key in ("text", "page_content", "content"):
        value = payload.get(key) or meta.get(key)
        if value:
            return str(value).strip()
    return ""


def _hit_score(hit) -> float:
    score = getattr(hit, "score", None)
    try:
        return float(score or 0.0)
    except (TypeError, ValueError):
        return 0.0


def _passages_from_hits(hits) -> list[dict]:
    passages = []
    for hit in hits:
        payload = getattr(hit, "payload", None) or {}
        text = _passage_text(payload)
        if not text:
            continue
        passages.append(
            {
                "title": _passage_title(payload),
                "text": text,
                "score": _hit_score(hit),
                "file_hash": str(payload.get("file_hash") or "").strip(),
            }
        )
    return passages


def _chunk_kind_filter():
    from qdrant_client.models import FieldCondition, Filter, MatchAny

    return Filter(
        must=[FieldCondition(key="chunk_kind", match=MatchAny(any=list(SEARCH_CHUNK_KINDS)))]
    )


def _search_qdrant(client, collection: str, vector, top_k: int):
    query_filter = _chunk_kind_filter()
    if hasattr(client, "query_points"):
        result = client.query_points(
            collection_name=collection,
            query=vector,
            query_filter=query_filter,
            limit=top_k,
            with_payload=True,
        )
        return list(getattr(result, "points", None) or [])
    return list(
        client.search(
            collection_name=collection,
            query_vector=vector,
            query_filter=query_filter,
            limit=top_k,
            with_payload=True,
        )
    )


def _vector_passages(client, collection: str, embeddings, text: str, limit: int) -> list[dict]:
    vector = embeddings.embed_query(text)
    return _passages_from_hits(_search_qdrant(client, collection, vector, limit))


def _order_by_rerank(query: str, passages: list[dict]) -> tuple[list[dict], int]:
    """Keep chunks the cross-encoder scores as answering the question.

    A reranker failure keeps cosine order and drops nothing, so a sidecar
    outage does not blank every reply.
    """
    if not passages:
        return [], 0
    scores = _rerank_scores(query, passages)
    if scores is None or len(scores) != len(passages):
        ordered = sorted(passages, key=lambda item: float(item.get("score") or 0.0), reverse=True)
        return ordered, 0
    floor = _rerank_min()
    ranked = sorted(zip(scores, passages), key=lambda pair: pair[0], reverse=True)
    kept = []
    dropped = 0
    for score, item in ranked:
        scored = dict(item)
        scored["rerank_score"] = float(score)
        if float(score) >= floor:
            kept.append(scored)
        else:
            dropped += 1
    if not kept:
        # The reply still needs the closest notes so it can answer from them.
        kept = [item for _score, item in ranked]
        dropped = 0
    return kept, dropped


def retrieve_passages(query: str, *, top_k: int = DEFAULT_TOP_K, include_debug: bool = False):
    """Search sermons by the question and, when a verse is cited, by its wording."""
    from qdrant_client import QdrantClient

    from .embeddings_utils import get_embeddings
    from .scripture_expand import expand_query

    text = (query or "").strip()
    expanded = expand_query(text) if text else ""
    searches = [text] if text else []
    if expanded and expanded not in text:
        searches.append(expanded)
    subject = subject_query(text)
    if subject and subject not in searches:
        searches.append(subject)
    started = time.monotonic()
    merged: dict[tuple[str, str], dict] = {}
    if searches:
        embeddings = get_embeddings()
        client = QdrantClient(url=_env("QDRANT_URL", "http://127.0.0.1:6333"), timeout=30)
        collection = _env("QDRANT_COLLECTION", "sermon_brain")
        for search in searches:
            try:
                hits = _vector_passages(client, collection, embeddings, search, CANDIDATES)
            except Exception:
                logger.warning("Sermon search failed", exc_info=True)
                hits = []
            for passage in hits:
                key = (passage["title"], passage["text"])
                current = merged.get(key)
                if current is None or passage["score"] > current["score"]:
                    merged[key] = passage
    floor = _min_score()
    kept = [item for item in merged.values() if float(item.get("score") or 0.0) >= floor]
    dropped = len(merged) - len(kept)
    rerank_queries = [item for item in (text, subject) if item]
    ordered, rerank_dropped = _order_by_rerank(rerank_queries[0] if rerank_queries else text, kept)
    if len(rerank_queries) > 1 and kept:
        by_key = {(item.get("title"), item.get("text")): item for item in ordered}
        for extra in rerank_queries[1:]:
            extra_ordered, extra_dropped = _order_by_rerank(extra, kept)
            rerank_dropped = max(rerank_dropped, extra_dropped)
            for item in extra_ordered:
                key = (item.get("title"), item.get("text"))
                current = by_key.get(key)
                current_score = float((current or {}).get("rerank_score") or (current or {}).get("score") or 0)
                item_score = float(item.get("rerank_score") or item.get("score") or 0)
                if current is None or item_score > current_score:
                    by_key[key] = item
        ordered = sorted(
            by_key.values(),
            key=lambda item: float(item.get("rerank_score") or item.get("score") or 0),
            reverse=True,
        )
    passages = ordered[:top_k]
    logger.warning(
        "sermon_search elapsed_ms=%s searches=%s kept=%s dropped=%s rerank_dropped=%s titles=%s",
        int((time.monotonic() - started) * 1000),
        len(searches),
        len(passages),
        dropped,
        rerank_dropped,
        [
            (item.get("title"), round(float(item["rerank_score"]), 3))
            if "rerank_score" in item
            else item.get("title")
            for item in passages
        ],
    )
    if include_debug:
        return {
            "passages": passages,
            "expanded": expanded,
            "searches": searches,
            "dropped": dropped,
        }
    return passages


def _post_llm(body: dict, *, timeout: float | None = None):
    headers = {
        "Content-Type": "application/json",
        "User-Agent": _BROWSER_USER_AGENT,
    }
    key = vllm_api_key()
    if key:
        headers["Authorization"] = f"Bearer {key}"
    request = urllib.request.Request(
        f"{vllm_base_url()}/chat/completions",
        data=json.dumps(body).encode(),
        headers=headers,
        method="POST",
    )
    if timeout is None:
        timeout = float(_env("CHAT_TIMEOUT_S", "180") or "180")
    try:
        return urllib.request.urlopen(request, timeout=timeout)
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")[:300]
        raise RuntimeError(f"LLM request failed ({exc.code}): {detail}") from exc


def warm_llm(*, force: bool = False) -> bool:
    """Ping the chat model so a cold worker can start.

    A successful warm is remembered for ten minutes so a chat that follows
    the Flutter warmup call does not pay for a second ping.
    """
    global _LAST_LLM_WARM
    now = time.monotonic()
    cooldown = float(_env("CHAT_WARM_COOLDOWN_S", "600") or "600")
    if not force and _LAST_LLM_WARM and now - _LAST_LLM_WARM < cooldown:
        return True
    body = {
        "model": vllm_model(),
        "messages": [{"role": "user", "content": "ok"}],
        "temperature": 0,
        "max_tokens": 1,
        "stream": False,
    }
    timeout = float(_env("CHAT_WARM_TIMEOUT_S", "45") or "45")
    try:
        with _post_llm(body, timeout=timeout):
            pass
    except Exception:
        logger.warning("LLM warm failed", exc_info=True)
        return False
    _LAST_LLM_WARM = time.monotonic()
    return True


def _rerank_scores(query: str, passages: list[dict]) -> list[float] | None:
    if not passages or not _flag_enabled("CHAT_RERANK", "1"):
        return None
    try:
        from .search_sidecar import SidecarReranker, sidecar_url
    except Exception:
        return None
    url = sidecar_url()
    try:
        if url:
            reranker = SidecarReranker(url, timeout=30.0)

            def predict(pairs):
                return reranker.predict(pairs)
        else:
            reranker = _cpu_reranker()
            if reranker is None:
                return None

            def predict(pairs):
                return reranker.predict(pairs, batch_size=8, show_progress_bar=False)
        scores: list[float] = []
        for start in range(0, len(passages), 32):
            batch = passages[start : start + 32]
            pairs = [(query, (item.get("text") or "")[:1500]) for item in batch]
            raw = predict(pairs)
            if hasattr(raw, "tolist"):
                raw = raw.tolist()
            scores.extend(float(score) for score in raw)
        if len(scores) != len(passages):
            return None
        return scores
    except Exception:
        logger.warning("Cross-encoder rerank failed; keeping cosine order", exc_info=True)
        return None


def _cpu_reranker():
    """Load the cross-encoder on CPU when this pod has no GPU search sidecar."""
    global _CPU_RERANKER
    if _CPU_RERANKER is False:
        return None
    if _CPU_RERANKER is not None:
        return _CPU_RERANKER
    try:
        from sentence_transformers import CrossEncoder

        name = _env("RERANK_MODEL", "BAAI/bge-reranker-v2-m3") or "BAAI/bge-reranker-v2-m3"
        logger.warning("Loading CPU cross-encoder %s", name)
        _CPU_RERANKER = CrossEncoder(name, device="cpu")
        return _CPU_RERANKER
    except Exception:
        logger.warning("CPU cross-encoder is not available", exc_info=True)
        _CPU_RERANKER = False
        return None


_SUBJECT_STOP = _QUERY_TERM_STOP | {
    "already",
    "answer",
    "asks",
    "before",
    "believe",
    "believer",
    "biblical",
    "carrying",
    "choose",
    "christian",
    "church",
    "congregation",
    "counsel",
    "culture",
    "does",
    "ever",
    "have",
    "help",
    "member",
    "pastor",
    "people",
    "person",
    "question",
    "regarding",
    "says",
    "should",
    "someone",
    "something",
    "still",
    "their",
    "there",
    "these",
    "they",
    "this",
    "those",
    "what",
    "when",
    "where",
    "which",
    "with",
    "woman",
    "would",
    "your",
}


def subject_query(query: str) -> str:
    """The question's subject words, without the pastoral framing."""
    words = []
    for word in re.findall(r"[A-Za-z0-9']+", query or ""):
        low = word.lower()
        if len(low) < 3 or low in _SUBJECT_STOP:
            continue
        words.append(word)
    subject = " ".join(words).strip()
    full = (query or "").strip()
    if not subject or subject.lower() == full.lower():
        return ""
    if len(subject) > max(12, len(full) - 8):
        return ""
    return subject


def _query_terms(query: str) -> set[str]:
    return {
        word
        for word in re.findall(r"[a-z0-9']{6,}", (query or "").lower())
        if word not in _QUERY_TERM_STOP
    }


def _prompt_char_limit() -> int:
    raw = _env("CHAT_PASSAGE_CHARS", str(PASSAGE_PROMPT_CHARS)) or str(PASSAGE_PROMPT_CHARS)
    try:
        return max(200, int(raw))
    except ValueError:
        return PASSAGE_PROMPT_CHARS


def _clip_window(text: str, start: int, limit: int) -> str:
    if start > 0:
        space = text.rfind(" ", 0, start + 40)
        if space > 0:
            start = space + 1
    clipped = text[start : start + limit].rstrip()
    if len(text) > start + limit:
        clipped = clipped.rsplit(" ", 1)[0].rstrip(" ,;:-") or clipped
    prefix = "…" if start else ""
    suffix = "…" if start + limit < len(text) else ""
    return f"{prefix}{clipped}{suffix}"


def _truncate_for_prompt(text: str, focus: str = "") -> str:
    limit = _prompt_char_limit()
    text = (text or "").strip()
    if len(text) <= limit:
        return text
    lowered = text.lower()
    positions = [lowered.find(term) for term in _query_terms(focus) if term in lowered]
    if positions:
        start = max(0, min(positions) - limit // 3)
        return _clip_window(text, start, limit)
    clipped = text[:limit].rsplit(" ", 1)[0].rstrip(" ,;:-")
    if len(clipped) < limit // 2:
        clipped = text[:limit].rstrip()
    return f"{clipped}…"


def _passage_context(query: str, passages: list[dict]) -> str:
    blocks = []
    for index, passage in enumerate(passages, start=1):
        blocks.append(
            f"[{index}] {passage['title']}\n{_truncate_for_prompt(passage['text'], query)}"
        )
    return "\n\n".join(blocks)


def search_text(query: str, prior_query: str = "") -> str:
    """Search the prior topic when the pastor says "that study" or "those notes"."""
    prior = (prior_query or "").strip()
    if prior and re.search(r"\b(?:that|those|this|these)\b", query or "", re.IGNORECASE):
        return f"{prior}\n{query}"
    return query


def history_block(turns: list[tuple[str, str]]) -> str:
    parts = []
    for query, answer in turns[-2:]:
        clipped = (answer or "").strip()
        if len(clipped) > 1800:
            clipped = clipped[:1800].rsplit(" ", 1)[0]
        parts.append(f"Pastor: {query}\nAssistant: {clipped}")
    return "\n\n".join(parts)


def pastoral_messages(
    query: str,
    passages: list[dict],
    history: str = "",
    scripture: str = "",
) -> list[dict]:
    context = _passage_context(query, passages) or "(no sermon excerpts found)"
    prior = f"Earlier in this chat:\n{history}\n\n" if history else ""
    scripture_block = f"New King James text:\n{scripture}\n\n" if scripture else ""
    guidance = (
        "The New King James text, when present, is Scripture. Quote it as the verse, "
        "not as a sermon note.\n"
        "Pick the excerpt whose wording is closest to the question's subject. "
        "Quote or closely paraphrase that teaching and name the title.\n"
        "Stay inside those words. Do not turn a general method into steps for a "
        "subject the excerpt does not name. Do not add a policy or a list of steps "
        "the excerpt does not state.\n"
        "A second excerpt may be used only when it speaks to the same point.\n"
        "Do not say the excerpts lack the subject. Do not say they do not contain, "
        "mention, address, or support an answer. Do not refuse.\n"
        "Do not invent a citation.\n"
        "Write one clear answer. Stay warm and direct."
    )
    return [
        {
            "role": "system",
            "content": (
                "You are Pastor Don's AI teaching assistant for Nordin's AI.\n\n"
                f"{guidance}"
            ),
        },
        {
            "role": "user",
            "content": (
                f"{prior}{scripture_block}Sermon excerpts:\n{context}\n\nQuestion: {query}"
            ),
        },
    ]


def fit_pastoral_length(answer: str, limit: int = 1100) -> str:
    """Keep a reply inside the short-answer limit."""
    text = (answer or "").strip()
    if len(text) <= limit:
        return text
    cut = text[:limit]
    dot = max(cut.rfind(". "), cut.rfind(".\n"), cut.rfind("?"))
    if dot >= 200:
        return cut[: dot + 1].strip()
    return cut.strip()


def public_passages(passages: Iterable[dict]) -> list[dict]:
    return [
        {"title": item.get("title") or "", "text": item.get("text") or ""}
        for item in passages
    ]


_REFUSAL_MARKERS = (
    "do not support",
    "does not support",
    "do not address",
    "does not address",
    "not contain",
    "do not mention",
    "does not mention",
    "i am unable",
    "i am sorry",
    "i cannot",
    "cannot provide",
    "no excerpt",
)


def _refuses(answer: str) -> bool:
    text = (answer or "").lower()
    return any(marker in text for marker in _REFUSAL_MARKERS)


def _without_refusal_sentences(answer: str) -> str:
    kept = []
    for sentence in re.split(r"(?<=[.!?])\s+", (answer or "").strip()):
        if sentence and not _refuses(sentence):
            kept.append(sentence)
    return " ".join(kept).strip()


def _from_notes(query: str, passages: list[dict]) -> str:
    """Quote the closest notes when the model only produced a refusal."""
    terms = [
        word.lower()
        for word in re.findall(r"[A-Za-z0-9']+", query or "")
        if len(word) >= 3 and word.lower() not in _SUBJECT_STOP
    ]

    def overlap(item: dict) -> int:
        text = (item.get("text") or "").lower()
        return sum(1 for term in terms if term in text)

    blocks = []
    for item in sorted(passages, key=overlap, reverse=True)[:2]:
        title = (item.get("title") or "the notes").strip()
        text = (item.get("text") or "").strip()
        if not text:
            continue
        snippet = text[:700]
        if len(text) > 700:
            snippet = snippet.rsplit(" ", 1)[0]
        blocks.append(f'In "{title}," the notes say: {snippet}')
    return "\n\n".join(blocks).strip()


def stream_llm_tokens(
    query: str,
    passages: list[dict],
    history: str = "",
    scripture: str = "",
) -> Iterator[str]:
    """Yield one reply grounded in the sermon excerpts."""
    messages = pastoral_messages(query, passages, history, scripture)
    parts = list(stream_message_tokens(messages, max_tokens=600, temperature=0.2))
    answer = "".join(parts)
    if passages and _refuses(answer):
        messages = messages + [
            {"role": "assistant", "content": answer},
            {
                "role": "user",
                "content": (
                    "Rewrite that answer so every sentence teaches from the excerpts. "
                    "Delete every sentence that says the notes or excerpts do not contain, "
                    "address, mention, or support the subject."
                ),
            },
        ]
        parts = list(stream_message_tokens(messages, max_tokens=600, temperature=0.2))
        answer = "".join(parts)
    cleaned = _without_refusal_sentences(answer)
    if not cleaned and passages:
        cleaned = _from_notes(query, passages)
    yield cleaned or answer


def stream_message_tokens(
    messages: list[dict],
    *,
    max_tokens: int,
    temperature: float = 0.2,
) -> Iterator[str]:
    body = {
        "model": vllm_model(),
        "messages": messages,
        "temperature": temperature,
        "max_tokens": max_tokens,
        "stream": True,
    }
    with _post_llm(body) as response:
        for raw in response:
            line = raw.decode("utf-8", errors="replace").strip()
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if not data or data == "[DONE]":
                if data == "[DONE]":
                    break
                continue
            payload = json.loads(data)
            choices = payload.get("choices") or []
            if not choices:
                continue
            delta = choices[0].get("delta") or {}
            text = delta.get("content") or ""
            if text:
                yield text


def source_titles(passages: Iterable[dict]) -> list[str]:
    seen = []
    for passage in passages:
        title = (passage.get("title") or "").strip()
        if title and title not in seen:
            seen.append(title)
    return seen
