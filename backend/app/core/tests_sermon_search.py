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
    SEARCH_CHUNK_KINDS,
    _from_notes,
    _passage_context,
    _search_qdrant,
    answer_from_passages,
    pastoral_messages,
    retrieve_passages,
    subject_query,
    verify_attributed_claims,
)
from core.scripture_expand import expand_query

User = get_user_model()


@contextmanager
def _search_doubles(query_fn, rerank=None):
    with patch("core.scripture_expand._chapter_verses", return_value={}), patch(
        "core.embeddings_utils.get_embeddings", return_value=object()
    ), patch("qdrant_client.QdrantClient", return_value=object()), patch(
        "core.basic_chat._vector_passages", side_effect=query_fn
    ), patch("core.basic_chat._keyword_passages", return_value=[]), patch(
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
        self.assertIn("short paragraphs", system)
        self.assertIn("bullets", system)
        self.assertIn("figure of speech", system)
        self.assertIn("subject word", system)
        self.assertIn("closest to the question's subject", system)
        self.assertIn("Do not say the excerpts lack the subject", system)
        self.assertIn("Quote it as the verse", system)
        self.assertIn("New King James text:", user)
        self.assertIn("New King James text", system)
        self.assertIn("The Beatitudes", user)
        self.assertNotIn("study_sermon_draft", system)
        self.assertNotIn("pastoral_chat", system)

    def test_a_contemporary_hook_is_left_out_of_a_spiritual_answer(self):
        note = (
            "Acts 2:1-4. When the Day of Pentecost had fully come, they were all "
            "with one accord in one place. And suddenly there came a sound from "
            "heaven, as of a rushing mighty wind. Then there appeared to them "
            "divided tongues, as of fire. And they were all filled with the Holy "
            "Spirit and began to speak with other tongues, as the Spirit gave them utterance. "
            "Today I am going to be talking to you about downloading a spiritual app "
            "that will enhance your walk with God. "
            "You shall receive power when the Holy Spirit has come upon you."
        )
        passages = [{"title": "Download This", "text": note, "score": 0.8}]
        query = "Bible Study: Acts 2:1-4"
        shown = pastoral_messages(query, passages)[1]["content"]
        self.assertNotIn("spiritual app", shown.lower())
        self.assertIn("Holy Spirit", shown)
        self.assertIn("other tongues", shown)
        self.assertIn("spiritual teaching", pastoral_messages(query, passages)[0]["content"])
        draft = (
            'In "Download This," this moment is a time to download a spiritual app '
            "that will enhance your walk with God."
        )
        answer = answer_from_passages(draft, query, passages)
        self.assertNotRegex(answer.lower(), r"\bapps?\b")
        self.assertTrue(
            any(word in answer for word in ("Holy Spirit", "tongues", "Pentecost"))
        )
        asked = pastoral_messages("What did the sermon say about a phone app?", passages)
        self.assertIn("spiritual app", asked[1]["content"].lower())

    def test_a_note_that_names_the_subject_outranks_a_neighbor(self):
        altar = {
            "title": "Altar",
            "text": "Anoint the respondent with oil and bind the power of sickness.",
            "score": 0.8,
            "file_hash": "a",
        }
        note = {
            "title": "Defining Marriage",
            "text": "How do we respond to people who say that they were born gay?",
            "score": 0.55,
            "file_hash": "b",
        }

        def rerank(_query, passages):
            return [0.4 if "gay" in (item.get("text") or "").lower() else 0.01 for item in passages]

        with patch("core.basic_chat._keyword_passages", return_value=[note]), patch(
            "core.basic_chat._rerank_scores", side_effect=rerank
        ), patch("core.basic_chat._vector_passages", return_value=[altar]), patch(
            "qdrant_client.QdrantClient", return_value=object()
        ), patch("core.embeddings_utils.get_embeddings", return_value=object()), patch(
            "core.scripture_expand._chapter_verses", return_value={}
        ):
            found = retrieve_passages(
                "A church member says they are gay and asks if they can still follow Jesus. "
                "How should I answer?"
            )
        self.assertEqual(found[0]["title"], "Defining Marriage")

    def test_a_failed_subject_rerank_does_not_replace_the_real_scores(self):
        hits = [
            {"title": "First", "text": "alpha sermon note about prayer.", "score": 0.9, "file_hash": "a"},
            {"title": "Second", "text": "beta sermon note about prayer.", "score": 0.6, "file_hash": "b"},
        ]
        calls = {"n": 0}

        def rerank(_query, _passages):
            calls["n"] += 1
            if calls["n"] == 1:
                return [0.05, 0.4]
            return None

        with patch("core.basic_chat._keyword_passages", return_value=[]), patch(
            "core.basic_chat._rerank_scores", side_effect=rerank
        ), patch("core.basic_chat._vector_passages", return_value=hits), patch(
            "qdrant_client.QdrantClient", return_value=object()
        ), patch("core.embeddings_utils.get_embeddings", return_value=object()), patch(
            "core.scripture_expand._chapter_verses", return_value={}
        ):
            found = retrieve_passages("How do I help a believer who says they are trapped in pornography?")
        self.assertEqual(found[0]["title"], "Second")
        self.assertIn("rerank_score", found[0])

    def test_the_quote_uses_the_sentence_that_names_the_subject(self):
        passages = [
            {
                "title": "Altar",
                "text": "Anoint the respondent with oil. Bind the power of sickness and disease.",
                "rerank_score": 0.4,
            },
            {
                "title": "Breakthrough Anointing",
                "text": "Are you still fighting pornography? By my God I can leap over a wall.",
                "rerank_score": 0.05,
            },
        ]
        quote = _from_notes(
            "How do I help a believer who says they are trapped in pornography?",
            passages,
        )
        self.assertIn("Breakthrough Anointing", quote)
        self.assertIn("fighting pornography", quote)
        self.assertNotIn("Bind the power", quote)

    def test_a_quoted_website_is_not_taught_as_the_note(self):
        passages = [
            {
                "title": "It Is Time for Renewal",
                "text": (
                    "What I don't believe in is that agenda. "
                    "(the following is from the Black Lives Matter website) "
                    "We make space for transgender brothers and sisters to participate and lead."
                ),
                "rerank_score": 0.9,
            },
            {
                "title": "Defining Marriage",
                "text": (
                    "All of us are God's creation whether homosexual or transgendered. "
                    "Being a child of God is a choice to follow Him."
                ),
                "rerank_score": 0.2,
            },
        ]
        quote = _from_notes(
            "How should a pastor respond when someone says they are transgender?",
            passages,
        )
        self.assertIn("Defining Marriage", quote)
        self.assertIn("choice to follow Him", quote)
        self.assertNotIn("make space", quote)

    def test_invented_steps_are_replaced_with_the_subject_sentence(self):
        passages = [
            {
                "title": "Breakthrough Anointing",
                "text": "Are you still fighting pornography? By my God I can leap over a wall.",
                "rerank_score": 0.2,
            }
        ]
        query = "How do I help a believer who says they are trapped in pornography?"
        draft = (
            "The process for helping uses a simple outline. "
            "Anoint the respondent with oil and bind the power of sickness."
        )
        result = answer_from_passages(draft, query, passages)
        self.assertIn("fighting pornography", result)
        self.assertNotIn("bind the power", result)

        kept = answer_from_passages(
            "In Breakthrough Anointing, you are still fighting pornography, "
            "and by my God I can leap over a wall.",
            query,
            passages,
        )
        self.assertIn("leap over a wall", kept)

    def test_passage_context_keeps_the_sermon_title_on_each_excerpt(self):
        context = _passage_context(
            "first fruit",
            [{"title": "First Fruit", "text": "The tithe of first fruit belongs in the local church."}],
        )
        self.assertIn("Sermon: First Fruit", context)
        prompt = pastoral_messages(
            "What is the tithe of first fruit?",
            [{"title": "First Fruit", "text": "The tithe of first fruit belongs in the local church."}],
        )
        system = prompt[0]["content"]
        self.assertIn("Credit a sermon title only with teaching that is in that excerpt", system)
        self.assertIn("write that detail in your own voice", system)

    def test_production_style_first_fruit_rules_are_not_credited_to_generous_living(self):
        # Production-style distinction: only First Fruit contains the tithing rules.
        # The reply-test library can also store those lines under Generous Living.
        passages = [
            {
                "title": "First Fruit",
                "text": (
                    "The tithe of first fruit is 10% of total family income. "
                    "The tithe of first fruit belongs in the local church. "
                    "The tithe of first fruit should never be directed or earmarked. "
                    "The tithe of first fruit should be in God's house before one dime of the income is spent."
                ),
            },
            {
                "title": "Generous Living",
                "text": "Generous living means sharing what God has given and holding money with an open hand.",
            },
        ]
        draft = (
            'According to the teaching in "Generous Living," the tithe of first fruit '
            "is 10% of total family income. The tithe of first fruit belongs in the local church. "
            "The tithe of first fruit should never be directed or earmarked."
        )
        answer = answer_from_passages(
            draft,
            "What is the tithe of first fruit, and where do the notes say it belongs?",
            passages,
        )
        self.assertIn("First Fruit", answer)
        self.assertNotIn("Generous Living", answer)
        self.assertIn("local church", answer)

    def test_a_neighbor_sermon_is_not_folded_into_the_lazarus_story(self):
        passages = [
            {
                "title": "Lazarus",
                "text": (
                    "Lazarus is sick. Jesus is late. Lazarus is dead. "
                    "The reason Jesus tarried is because there was a need for those around him "
                    "to be taken to the next level, from a healing to a resurrection."
                ),
            },
            {
                "title": "The Fear Not's of Christmas",
                "text": (
                    "On His Mother's side, Jesus wept at the tomb of His friend Lazarus. "
                    "On His Father's side, He called Lazarus back to life and abolished death."
                ),
            },
        ]
        draft = (
            'In "Lazarus," Jesus tarried so those around him could be taken to the next level, '
            "from a healing to a resurrection.\n\n"
            'In "The Fear Not\'s of Christmas," Jesus wept at the tomb of His friend Lazarus '
            "and later called Lazarus back to life."
        )
        answer = answer_from_passages(
            draft,
            "Tell the story of Lazarus from Pastor Don's notes. What is the main point?",
            passages,
        )
        self.assertIn("next level", answer)
        self.assertNotIn("Fear Not", answer)
        self.assertNotIn("Mother's side", answer)

    def test_unnamed_christmas_lines_are_not_folded_into_the_lazarus_story(self):
        passages = [
            {
                "title": "Lazarus",
                "text": (
                    "Lazarus is sick. Jesus is late. Lazarus is dead. "
                    "Jesus wept at the tomb of His friend Lazarus and called Lazarus back to life. "
                    "The reason Jesus tarried is because there was a need for those around him "
                    "to be taken to the next level, from a healing to a resurrection."
                ),
            },
            {
                "title": "The Fear Not's of Christmas",
                "text": (
                    "On His Mothers side, Jesus wept at the tomb of His friend Lazarus. "
                    "On His Fathers side, He called Lazarus back to life and abolished death. "
                    "On His Mothers side, He was buried in a borrowed tomb."
                ),
            },
        ]
        draft = (
            "Lazarus was sick, Jesus tarried, and the delay took those around him "
            "to the next level, from a healing to a resurrection.\n\n"
            "**The Dual Nature of Christ**\n\n"
            "In the sermon The Fear Not's of Christmas, the life of Christ is viewed through two lenses. "
            "On His Mother's side, He wept at the tomb of His friend Lazarus. "
            "On His Father's side, He called Lazarus back to life and abolished death. "
            "On His Mother's side, He was buried in a borrowed tomb."
            "\n\n**The Dual Nature of Christ**\n\n"
            "This duality is seen even in the account of Lazarus:\n\n"
            "- On His Father's side, He called Lazarus back to life."
        )
        answer = answer_from_passages(
            draft,
            "Tell the story of Lazarus from Pastor Don's notes. What is the main point?",
            passages,
        )
        self.assertIn("next level", answer)
        self.assertNotIn("Mother's side", answer)
        self.assertNotIn("Mother’s side", answer)
        self.assertNotIn("borrowed tomb", answer)
        self.assertNotIn("abolished death", answer)
        self.assertNotIn("Dual Nature", answer)
        self.assertNotIn("Father's side", answer)

        named = answer_from_passages(
            'The delay took them to the next level. '
            'In the sermon "The Fear Not\'s of Christmas," the dual nature of Christ is highlighted. '
            "While He wept at the tomb as a man, He also called Lazarus back to life.",
            "Tell the story of Lazarus from Pastor Don's notes. What is the main point?",
            passages,
        )
        self.assertIn("next level", named)
        self.assertNotIn("Christmas", named)
        self.assertNotIn("dual nature", named.lower())

        closed = answer_from_passages(
            "The delay took those around him to the next level.\n\n"
            'In the sermon "Lazarus," it is noted that while Jesus wept at the tomb of His friend, '
            "He also possessed the power of His Father to call Lazarus back to life.",
            "Tell the story of Lazarus from Pastor Don's notes. What is the main point?",
            passages,
        )
        self.assertIn("call Lazarus back to life", closed)
        self.assertNotIn("Christmas", closed)

    def test_a_lazarus_paraphrase_stays_when_a_neighbor_shares_ordinary_words(self):
        passages = [
            {
                "title": "Lazarus",
                "text": (
                    "Lazarus is dead. Jesus tarried so those around him could be taken to the next level. "
                    "Jesus was glad he was not there so that they would believe. "
                    "God is excellent at taking what was meant for evil and using it for eternal good."
                ),
            },
            {
                "title": "The Fear Not's of Christmas",
                "text": (
                    "People experience the presence of God. On His Fathers side, He called Lazarus back to life. "
                    "The revelation of Christ includes his death and resurrection."
                ),
            },
        ]
        draft = (
            "The story of Lazarus reveals that Jesus sometimes delays so those around him can experience him in a new way.\n\n"
            "Jesus was glad that he was not present when Lazarus was sick so that the people would believe. "
            "God uses even the things that were meant for evil to achieve an eternal good."
        )
        answer = answer_from_passages(
            draft,
            "Using only the Lazarus sermon notes, what is the main point of that story?",
            passages,
        )
        self.assertIn("delays", answer)
        self.assertIn("believe", answer)
        self.assertIn("eternal good", answer)
        self.assertNotIn("Fathers side", answer)
        self.assertNotIn("Father's side", answer)

    def test_a_named_comparison_keeps_both_sermons(self):
        passages = [
            {
                "title": "Download This",
                "text": (
                    "You shall receive power when the Holy Spirit has come upon you, "
                    "and you shall be witnesses to Me. The promise of the Holy Spirit is for all who are called."
                ),
            },
            {
                "title": "Full Fledged Pentecostals",
                "text": (
                    "On the Day of Pentecost they were filled with the Holy Spirit and began to speak with other tongues. "
                    "Full-fledged people are people of prayer."
                ),
            },
        ]
        draft = (
            'In "Full Fledged Pentecostals," they were filled with the Holy Spirit and began to speak with other tongues. '
            'In "Download This," the Holy Spirit gives power to be witnesses, and the promise is for all who are called.'
        )
        answer = answer_from_passages(
            draft,
            "Compare what Download This and Full Fledged Pentecostals teach about Pentecost and the Holy Spirit.",
            passages,
        )
        self.assertIn("Download This", answer)
        self.assertIn("Full Fledged Pentecostals", answer)
        self.assertIn("witnesses", answer)

    def test_an_own_voice_detail_is_kept_when_it_is_not_credited_to_don(self):
        passages = [
            {
                "title": "First Fruit",
                "text": "The tithe of first fruit belongs in the local church before one dime is spent.",
            }
        ]
        draft = (
            'In "First Fruit," the tithe of first fruit belongs in the local church before one dime is spent. '
            "In my own words, a practical reminder is to set that first portion aside before the rest of the bills are paid."
        )
        answer = verify_attributed_claims(
            draft,
            "Where does the tithe of first fruit belong?",
            passages,
        )
        self.assertIn("local church", answer)
        self.assertIn("practical reminder", answer)
        self.assertIn("In my own words", answer)

    def test_an_unseparated_detail_is_not_left_as_pastor_dons_teaching(self):
        passages = [
            {
                "title": "First Fruit",
                "text": "The tithe of first fruit belongs in the local church before one dime is spent.",
            }
        ]
        draft = (
            'In "First Fruit," the tithe of first fruit belongs in the local church before one dime is spent. '
            "A household should open a separate missions bank account before writing the first check."
        )
        answer = verify_attributed_claims(
            draft,
            "Where does the tithe of first fruit belong?",
            passages,
        )
        self.assertIn("local church", answer)
        self.assertNotIn("missions bank account", answer)

    def test_a_false_credit_to_pastor_don_is_removed(self):
        passages = [
            {
                "title": "First Fruit",
                "text": "The tithe of first fruit belongs in the local church.",
            }
        ]
        draft = (
            'In "First Fruit," the tithe of first fruit belongs in the local church. '
            "Pastor Don teaches that first fruit must be wired to a missions agency."
        )
        answer = verify_attributed_claims(
            draft,
            "Where does the tithe of first fruit belong?",
            passages,
        )
        self.assertIn("local church", answer)
        self.assertNotIn("missions agency", answer)

    def test_a_passing_mention_loses_to_the_sentence_about_the_subject(self):
        passages = [
            {
                "title": "Kings and Priests",
                "text": (
                    "How about the difference between counseling a married couple on the brink "
                    "of a divorce and overseeing a multi-million dollar building expansion?"
                ),
                "rerank_score": 0.013,
            },
            {
                "title": "Fire",
                "text": (
                    "The couple in divorce court says the fire has gone out of our relationship! "
                    "What are the goals of the fire department?"
                ),
                "rerank_score": 0.01,
            },
            {
                "title": "Home Improvement",
                "text": "More than 50% of marriages end in divorce. Make a deliberate commitment.",
                "rerank_score": 0.001,
            },
        ]
        quote = _from_notes(
            "A couple wants to know if divorce is ever permitted. What should a pastor say?",
            passages,
        )
        self.assertIn("Home Improvement", quote)
        self.assertIn("end in divorce", quote)

    def test_the_more_specific_subject_word_is_quoted(self):
        passages = [
            {
                "title": "Shaken",
                "text": "People are losing everything they possess, some of them committing suicide.",
                "rerank_score": 0.002,
            },
            {
                "title": "Christian Boundaries",
                "text": (
                    "Abortion will not only be in vogue, but euthanasia will be viewed as a way "
                    "of dealing with the problem of the elderly."
                ),
                "rerank_score": 0.0008,
            },
        ]
        quote = _from_notes(
            "Is assisted suicide or euthanasia something a Christian can choose at the end of life?",
            passages,
        )
        self.assertIn("Christian Boundaries", quote)
        self.assertIn("euthanasia", quote.lower())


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

    def test_empty_search_still_asks_the_model(self):
        def fake_stream(query, passages, history="", scripture="", **kwargs):
            self.assertEqual(passages, [])
            self.assertIn("Matthew", query)
            yield "Blessed are the poor in spirit."

        with patch("core.basic_chat_views.retrieve_passages", return_value=[]), patch(
            "core.basic_chat_views.stream_llm_tokens",
            side_effect=fake_stream,
        ):
            res = self.client.post(
                "/api/chat/",
                {"query": "Sermon notes on Matthew 5:1-20", "session_id": "sermon"},
                format="json",
            )
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.data["answer"], "Blessed are the poor in spirit.")
        self.assertNotIn("do not support", res.data["answer"].lower())
        self.assertNotIn("pipeline", res.data)
        self.assertEqual(res.data["sources"], [])

    def test_a_cited_verse_still_calls_the_model_when_no_sermon_matches(self):
        def fake_stream(query, passages, history="", scripture="", **kwargs):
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
