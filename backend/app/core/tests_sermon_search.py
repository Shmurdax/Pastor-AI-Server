"""Cottle-style sermon search: verse expansion, cosine floor, one reply."""

import os
from contextlib import contextmanager
from types import SimpleNamespace
from unittest.mock import patch

from django.contrib.auth import get_user_model
from rest_framework.authtoken.models import Token
from rest_framework.test import APITestCase

from api.models import Profile
from core.basic_chat import (
    REFUSAL,
    SEARCH_CHUNK_KINDS,
    _search_qdrant,
    pastoral_messages,
    retrieve_passages,
    subject_query,
)
from core.scripture_expand import expand_query

User = get_user_model()


@contextmanager
def _search_doubles(query_fn, rerank=None):
    with patch("core.scripture_expand._chapter_verses", return_value={}), patch(
        "core.embeddings_utils.get_embeddings", return_value=object()
    ), patch("qdrant_client.QdrantClient", return_value=object()), patch(
        "core.basic_chat._vector_passages", side_effect=query_fn
    ), patch(
        "core.basic_chat._rerank_scores", return_value=rerank
    ):
        yield


class ScriptureExpandTests(APITestCase):
    def test_matthew_expansion_includes_the_sermon_and_the_nkjv_verse(self):
        def chapter(_book, _chapter):
            return {3: "Blessed are the poor in spirit, For theirs is the kingdom of heaven."}

        with patch("core.scripture_expand._chapter_verses", side_effect=chapter):
            expanded = expand_query("Bible study: Matthew 5:1-20")
        self.assertIn("Sermon on the Mount", expanded)
        self.assertIn("Blessed are the poor in spirit, For theirs is the kingdom of heaven.", expanded)

    def test_subject_query_keeps_gay_and_drops_the_pastoral_frame(self):
        subject = subject_query(
            "A church member says they are gay and asks if they can still follow Jesus. How should I answer?"
        )
        self.assertIn("gay", subject.lower())
        self.assertIn("Jesus", subject)
        self.assertNotIn("church", subject.lower())
        self.assertNotIn("pastor", subject.lower())


class SermonSearchTests(APITestCase):
    def test_matthew_search_also_uses_the_sermon_wording(self):
        seen = []

        def fake_query(client, collection, embeddings, text, limit):
            seen.append(text)
            if "Sermon on the Mount" in text:
                return [
                    {
                        "title": "The Beatitudes",
                        "text": "Oh, the blessedness of the poor in spirit.",
                        "score": 0.8,
                        "file_hash": "beatitudes",
                    }
                ]
            return [
                {
                    "title": "Pray for them",
                    "text": "Matthew 5:44 says, pray for those who despitefully use you.",
                    "score": 0.7,
                    "file_hash": "pray",
                }
            ]

        with _search_doubles(fake_query):
            found = retrieve_passages("Bible study: Matthew 5:1-20")
        self.assertTrue(any("Sermon on the Mount" in text for text in seen))
        self.assertEqual(found[0]["title"], "The Beatitudes")
        self.assertEqual(found[0]["file_hash"], "beatitudes")

    def test_unrelated_question_below_the_floor_returns_nothing(self):
        with _search_doubles(
            lambda *args, **kwargs: [
                {"title": "Note", "text": "A sermon about Joshua.", "score": 0.2, "file_hash": ""}
            ]
        ):
            self.assertEqual(retrieve_passages("What is the capital of France?"), [])

    def test_rerank_puts_the_higher_score_first(self):
        hits = [
            {"title": "First", "text": "alpha sermon note", "score": 0.9, "file_hash": "a"},
            {"title": "Second", "text": "beta sermon note", "score": 0.6, "file_hash": "b"},
        ]
        with patch.dict(os.environ, {"CHAT_RERANK_MIN": "-10"}), _search_doubles(
            lambda *args, **kwargs: hits, rerank=[0.1, 0.9]
        ):
            found = retrieve_passages("What is faith?")
        self.assertEqual([item["title"] for item in found], ["Second", "First"])

    def test_rerank_drops_a_high_cosine_chunk_below_the_cutoff(self):
        hits = [
            {"title": "Near", "text": "An opening slide about marriage.", "score": 0.9, "file_hash": "a"},
            {"title": "Answer", "text": "The teaching itself.", "score": 0.6, "file_hash": "b"},
        ]
        with patch.dict(os.environ, {"CHAT_RERANK_MIN": "0"}), _search_doubles(
            lambda *args, **kwargs: hits, rerank=[-1.0, 2.0]
        ):
            found = retrieve_passages("What about divorce?")
        self.assertEqual([item["title"] for item in found], ["Answer"])

    def test_lone_chunk_below_the_rerank_cutoff_is_still_returned(self):
        hits = [{"title": "Altar", "text": "A story about weeping.", "score": 0.8, "file_hash": "a"}]
        with patch.dict(os.environ, {"CHAT_RERANK_MIN": "0"}), _search_doubles(
            lambda *args, **kwargs: hits, rerank=[-3.0]
        ):
            found = retrieve_passages("How should a pastor counsel?")
        self.assertEqual([item["title"] for item in found], ["Altar"])

    def test_rerank_failure_keeps_cosine_order(self):
        hits = [
            {"title": "First", "text": "alpha sermon note", "score": 0.9, "file_hash": "a"},
            {"title": "Second", "text": "beta sermon note", "score": 0.6, "file_hash": "b"},
        ]
        with patch.dict(os.environ, {"CHAT_RERANK_MIN": "0"}), _search_doubles(
            lambda *args, **kwargs: hits, rerank=None
        ):
            found = retrieve_passages("What is faith?")
        self.assertEqual([item["title"] for item in found], ["First", "Second"])

    def test_search_keeps_sermon_notes_and_transcripts(self):
        seen = {}

        class Client:
            def query_points(self, **kwargs):
                seen.update(kwargs)
                return SimpleNamespace(points=[])

        _search_qdrant(Client(), "sermon_brain", [0.1], 4)
        match = seen["query_filter"].must[0].match
        self.assertEqual(seen["query_filter"].must[0].key, "chunk_kind")
        self.assertEqual(set(match.any), set(SEARCH_CHUNK_KINDS))
        self.assertEqual(seen["limit"], 4)

    def test_legacy_search_api_uses_the_same_filter(self):
        seen = {}

        class Client:
            def search(self, **kwargs):
                seen.update(kwargs)
                return []

        _search_qdrant(Client(), "sermon_brain", [0.1], 3)
        self.assertEqual(set(seen["query_filter"].must[0].match.any), set(SEARCH_CHUNK_KINDS))

    def test_prompt_names_the_excerpt_and_keeps_scripture_separate(self):
        messages = pastoral_messages(
            "What does Matthew 5:3 mean?",
            [{"title": "The Beatitudes", "text": "Poor in spirit means depending on God."}],
            scripture="Matthew 5:3\n3 Blessed are the poor in spirit, For theirs is the kingdom of heaven.",
        )
        system = messages[0]["content"]
        user = messages[1]["content"]
        self.assertIn("name the title", system)
        self.assertIn("closest to the question's subject", system)
        self.assertIn("Do not say the excerpts lack the subject", system)
        self.assertIn("Quote it as the verse", system)
        self.assertIn("New King James text:", user)
        self.assertIn("New King James text", system)
        self.assertIn("The Beatitudes", user)
        self.assertNotIn("study_sermon_draft", system)
        self.assertNotIn("pastoral_chat", system)


class SingleReplyAPITests(APITestCase):
    def setUp(self):
        self.user = User.objects.create_user(
            username="search@example.com",
            email="search@example.com",
            password="pass12345",
        )
        profile = self.user.profile
        profile.subscription_status = Profile.SubscriptionStatus.ACTIVE
        profile.email_verified = True
        profile.save(update_fields=["subscription_status", "email_verified"])
        Token.objects.create(user=self.user)
        token = Token.objects.get(user=self.user)
        self.client.credentials(HTTP_AUTHORIZATION=f"Token {token.key}")

    def test_empty_search_refuses_without_calling_the_model(self):
        with patch("core.basic_chat_views.retrieve_passages", return_value=[]), patch(
            "core.basic_chat_views.stream_llm_tokens",
            side_effect=AssertionError("model"),
        ):
            res = self.client.post(
                "/api/chat/",
                {"query": "What is the capital of France?", "session_id": "refuse"},
                format="json",
            )
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.data["answer"], REFUSAL)
        self.assertNotIn("pipeline", res.data)
        self.assertEqual(res.data["sources"], [])

    def test_a_cited_verse_still_calls_the_model_when_no_sermon_matches(self):
        def fake_stream(query, passages, history="", scripture=""):
            self.assertIn("For theirs is the kingdom of heaven.", scripture)
            self.assertEqual(passages, [])
            yield "Blessed are the poor in spirit."

        def chapter(book, chapter_number):
            if book == "matthew" and chapter_number == 5:
                return {3: "Blessed are the poor in spirit, For theirs is the kingdom of heaven."}
            return {}

        with patch("core.scripture_expand._chapter_verses", side_effect=chapter), patch(
            "core.basic_chat_views.retrieve_passages", return_value=[]
        ), patch(
            "core.basic_chat_views.stream_llm_tokens", side_effect=fake_stream
        ):
            res = self.client.post(
                "/api/chat/",
                {"query": "What does Matthew 5:3 mean?", "session_id": "verse"},
                format="json",
            )
        self.assertEqual(res.status_code, 200)
        self.assertIn("poor in spirit", res.data["answer"])
        self.assertNotIn("pipeline", res.data)
