import os
import time
import unittest
from unittest.mock import patch

from django.contrib.auth import get_user_model
from rest_framework.authtoken.models import Token
from rest_framework.test import APITestCase

from api.models import Profile
from core.models import ChatMessage, UserChatHistory

User = get_user_model()


class BasicChatAPITests(APITestCase):
    def setUp(self):
        self.premium = self._user("premium@example.com", premium=True)
        self.free = self._user("free@example.com", premium=False)
        self.passages = [
            {"title": "Faith That Moves", "text": "Faith is trust in God."},
            {"title": "Faith That Moves", "text": "Hope follows faith."},
        ]

    def _user(self, email, *, premium):
        user = User.objects.create_user(username=email, email=email, password="pass12345")
        profile = user.profile
        profile.subscription_status = (
            Profile.SubscriptionStatus.ACTIVE if premium else Profile.SubscriptionStatus.FREE
        )
        profile.email_verified = True
        profile.save(update_fields=["subscription_status", "email_verified"])
        Token.objects.create(user=user)
        return user

    def _auth(self, user):
        token = Token.objects.get(user=user)
        self.client.credentials(HTTP_AUTHORIZATION=f"Token {token.key}")

    def test_get_is_hidden(self):
        self._auth(self.premium)
        res = self.client.get("/api/chat/")
        self.assertEqual(res.status_code, 404)

    def test_requires_login(self):
        res = self.client.post("/api/chat/", {"query": "What is faith?"}, format="json")
        self.assertEqual(res.status_code, 401)

    def test_free_account_is_paywalled(self):
        self._auth(self.free)
        res = self.client.post("/api/chat/", {"query": "What is faith?"}, format="json")
        self.assertEqual(res.status_code, 403)

    def test_sse_streams_deltas_and_saves_reply(self):
        self._auth(self.premium)
        tokens = iter(["Faith ", "is trust."])

        def fake_retrieve(query, **kwargs):
            self.assertIn("faith", query.lower())
            return list(self.passages)

        def fake_stream(query, passages, history="", scripture="", **kwargs):
            self.assertEqual(passages[0]["title"], "Faith That Moves")
            yield from tokens

        with patch("core.basic_chat_views.retrieve_passages", fake_retrieve), patch(
            "core.basic_chat_views.stream_llm_tokens", fake_stream
        ):
            res = self.client.post(
                "/api/chat/",
                {"query": "What is faith?", "session_id": "s1", "stream": True},
                format="json",
                HTTP_ACCEPT="text/event-stream",
            )
            self.assertEqual(res.status_code, 200)
            self.assertIn("text/event-stream", res["Content-Type"])
            body = b"".join(res.streaming_content).decode()
        self.assertIn('"phase": "retrieving"', body)
        self.assertIn('"type": "delta"', body)
        self.assertIn("Faith ", body)
        self.assertIn("is trust.", body)
        self.assertIn('"type": "done"', body)
        self.assertIn("Faith That Moves", body)
        saved = ChatMessage.objects.get(session_id="s1")
        self.assertEqual(saved.ai_response, "Faith is trust.")
        self.assertEqual(saved.user, self.premium)
        history = self.client.get("/api/chat/history/")
        self.assertEqual(history.status_code, 200)
        entry = history.data["entries"][0]
        self.assertEqual(entry["sessionId"], "s1")
        self.assertEqual(entry["messages"][0]["text"], "What is faith?")
        self.assertEqual(entry["messages"][1]["text"], "Faith is trust.")
        self.assertEqual(entry["messages"][1]["sources"], ["Faith That Moves"])
        self.assertEqual(
            UserChatHistory.objects.get(user=self.premium).active_session_id,
            "s1",
        )

    def test_json_reply_without_stream_flag(self):
        self._auth(self.premium)

        with patch(
            "core.basic_chat_views.retrieve_passages", return_value=self.passages
        ), patch(
            "core.basic_chat_views.stream_llm_tokens",
            return_value=iter(["Hello."]),
        ):
            res = self.client.post(
                "/api/chat/",
                {"query": "What is faith?"},
                format="json",
            )
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.data["answer"], "Hello.")
        self.assertEqual(res.data["sources"], ["Faith That Moves"])

    def test_sse_keepalives_while_retrieval_is_slow(self):
        self._auth(self.premium)

        def slow_retrieve(query, **kwargs):
            time.sleep(0.3)
            return list(self.passages)

        with patch.dict(os.environ, {"CHAT_KEEPALIVE_S": "0.05"}), patch(
            "core.basic_chat_views.retrieve_passages", slow_retrieve
        ), patch(
            "core.basic_chat_views.stream_llm_tokens",
            return_value=iter(["Hello."]),
        ):
            res = self.client.post(
                "/api/chat/",
                {"query": "What is faith?", "stream": True},
                format="json",
                HTTP_ACCEPT="text/event-stream",
            )
            body = b"".join(res.streaming_content).decode()
        self.assertEqual(res.status_code, 200)
        self.assertGreaterEqual(body.count(": keepalive"), 2)
        self.assertIn("Hello.", body)


class ReplyLengthTests(unittest.TestCase):
    def test_a_reply_past_the_old_ceiling_is_kept(self):
        from core.basic_chat import fit_pastoral_length

        sentence = "Worship is bringing the gift of ourselves to God. "
        answer = sentence * 40
        self.assertGreater(len(answer), 1100)
        self.assertLess(len(answer), 6500)
        self.assertEqual(fit_pastoral_length(answer), answer.strip())

    def test_a_reply_past_the_new_ceiling_ends_on_a_sentence(self):
        from core.basic_chat import fit_pastoral_length

        sentence = "The notes say to serve as a demonstration of God's love. "
        answer = sentence * 200
        self.assertGreater(len(answer), 6500)
        kept = fit_pastoral_length(answer)
        self.assertLessEqual(len(kept), 6500)
        self.assertTrue(kept.endswith("."))
        self.assertGreater(len(kept), 200)

    def test_generation_allows_fourteen_hundred_tokens(self):
        from core.basic_chat import stream_llm_tokens

        with patch(
            "core.basic_chat.stream_message_tokens", return_value=iter(["A full note."])
        ) as generate:
            self.assertEqual(list(stream_llm_tokens("worship", [])), ["A full note."])
        self.assertEqual(generate.call_args.kwargs["max_tokens"], 1400)

    def test_a_missing_subject_is_not_renamed_as_another_sermon(self):
        from core.basic_chat import answer_from_passages

        passages = [{
            "title": "Christian Boundaries",
            "text": "Life is divine. The power to decide who lives belongs to God alone. Abortion is above every human pay grade.",
            "score": 0.8,
        }]
        draft = "Regarding euthanasia, a Christian should not vote for a pro-abortion candidate."
        answer = answer_from_passages(draft, "What should a Christian believe about euthanasia?", passages)
        self.assertNotIn("do not use the word", answer)
        self.assertIn("Christian Boundaries", answer)
        self.assertIn("Life is divine", answer)
        self.assertNotIn("pro-abortion candidate", answer)

    def test_a_subject_that_is_in_the_notes_keeps_the_reply(self):
        from core.basic_chat import answer_from_passages

        passages = [{
            "title": "Faith Lift",
            "text": "God has given to every person the measure of faith. Faithfulness is exercised when a person trusts a pilot.",
            "score": 0.8,
        }]
        draft = "In \"Faith Lift,\" God has given every person the measure of faith."
        answer = answer_from_passages(draft, "Sermon notes on faithfulness", passages)
        self.assertIn("measure of faith", answer)
        self.assertNotIn("do not use the word", answer)

    def test_a_shorter_word_does_not_hide_a_missing_subject(self):
        from core.basic_chat import answer_from_passages

        passages = [{
            "title": "Stop Tithing",
            "text": "Giving should be to a spouse what intimacy is to a married couple.",
            "score": 0.8,
        }]
        draft = "In \"Stop Tithing,\" giving builds trust."
        answer = answer_from_passages(
            draft,
            "What if my spouse has been unfaithful?",
            passages,
        )
        self.assertNotIn("do not use the word", answer)
        self.assertIn("married couple", answer)
        self.assertNotIn("builds trust", answer)

    def test_a_request_to_prepare_notes_is_not_a_missing_subject(self):
        from core.basic_chat import answer_from_passages

        passages = [{
            "title": "The Cross and the Resurrection",
            "text": (
                "The cross is where Jesus paid for sin. "
                "The resurrection is the proof that the payment was accepted. "
                "Because the tomb is empty, the believer has a living hope."
            ),
            "score": 0.8,
        }]
        draft = (
            "In \"The Cross and the Resurrection,\" the cross is where Jesus paid for sin. "
            "The resurrection is the proof that the payment was accepted, and the empty tomb "
            "gives the believer a living hope."
        )
        answer = answer_from_passages(
            draft,
            "Prepare a Bible study on the cross from Pastor Don's notes.",
            passages,
        )
        self.assertNotIn('do not use the word "prepare."', answer)
        self.assertNotIn('do not use the word "sermon."', answer)
        self.assertIn("resurrection", answer.lower())

    def test_a_developed_paraphrase_is_not_replaced_by_the_short_window(self):
        from core.basic_chat import answer_from_passages

        passages = [{
            "title": "Baptism of the Holy Spirit",
            "text": (
                "This word means to speak from the spirit, or to speak from within. "
                "Glossolalia is the word for speaking in other tongues. "
                "This is not a rational kind of speaking, but a speaking forth from the spirit man. "
                "On the day of Pentecost they were filled with the Holy Spirit and began to speak. "
                "The gift edifies the believer and blesses the church when it is interpreted. "
                "Paul thanks God that he speaks with tongues more than the Corinthians. "
                "Tongues are a sign to the unbeliever and a prayer language of the spirit. "
                "Do not forbid speaking in tongues, and do not treat the gift as the whole of the Spirit."
            ),
            "score": 0.8,
        }]
        draft = (
            "Speaking in tongues is speech that comes from the spirit rather than from the reasoning mind. "
            "Pastor Don calls that gift glossolalia, a speaking forth from the spirit man.\n\n"
            "Pentecost\n"
            "- They were filled with the Holy Spirit and began to speak as the Spirit gave them utterance.\n"
            "- The gift edifies the believer when someone interprets it for the church.\n\n"
            "The church\n"
            "- Paul thanks God that he speaks with tongues more than the Corinthians.\n"
            "- Do not forbid speaking in tongues.\n"
            "- Tongues are a sign to the unbeliever and a prayer language of the spirit.\n"
            "- The gift is a blessing to the church, and it is not the whole of the Holy Spirit."
        )
        answer = answer_from_passages(draft, "What does the Bible say about speaking in tongues?", passages)
        self.assertIn("reasoning mind", answer)
        self.assertIn("prayer language", answer)
        self.assertGreater(len(answer), 400)
        self.assertNotIn('The notes do not use the word', answer)

    def test_a_plain_explanation_is_not_followed_by_the_raw_notes(self):
        from core.basic_chat import answer_from_passages

        passages = [{
            "title": "Serving Well",
            "text": (
                "INTRO: Someone said most people would like to serve God only in an advisory capacity. "
                "There are two non-negotiable elements to serving: Serving requires hands-on activity. "
                "Serving requires commitment. "
                "I Peter 4:10-12 Each of you has been blessed with one of God's many wonderful gifts."
            ),
            "score": 0.8,
        }]
        draft = (
            "Finding a Place to Serve names two elements that cannot be skipped.\n\n"
            "Serving requires hands-on activity, and serving requires commitment. "
            "There are two non-negotiable elements to serving. "
            "Serving requires hands-on activity and serving requires commitment from the church."
        )
        answer = answer_from_passages(
            draft,
            "What two non-negotiable elements of serving does Finding a Place to Serve name?",
            passages,
        )
        self.assertIn("hands-on", answer)
        self.assertIn("commitment", answer)
        self.assertNotIn("the notes say", answer)
        self.assertNotIn("INTRO:", answer)

    def test_the_shared_prompt_asks_for_a_plain_explanation(self):
        from core.basic_chat import pastoral_messages

        system = pastoral_messages(
            "Which giant did Jonathan conquer?",
            [{"title": "Facing the Giants of Life", "text": "Jonathan conquered the giant of greed."}],
        )[0]["content"]
        self.assertIn("Explain what that teaching means in plain language", system)
        self.assertIn("Do not paste a full Bible passage", system)
        self.assertIn("Never answer with a text dump from the search", system)
        self.assertIn("Reference the Scripture the notes cite", system)
        short = pastoral_messages(
            "Repeat the two elements I asked about, in one short sentence.",
            [{"title": "Finding a Place to Serve", "text": "Serving requires hands-on activity and commitment."}],
        )[0]["content"]
        self.assertIn("give only that short answer", short)
        self.assertIn("End with a brief conclusion", system)
        self.assertIn("one relevant follow-up question", system)

    def test_a_one_sentence_draft_opens_the_rest_of_the_note(self):
        from core.basic_chat import answer_from_passages

        passages = [{
            "title": "Baptism of the Holy Spirit",
            "text": (
                "Glossolalia is the word for speaking in other tongues. "
                "This is not a rational kind of speaking, but a speaking forth from the spirit man. "
                "On the day of Pentecost they were filled with the Holy Spirit and began to speak. "
                "The gift edifies the believer and blesses the church when it is interpreted. "
                "Paul thanks God that he speaks with tongues more than the Corinthians."
            ),
            "score": 0.8,
        }]
        draft = "Glossolalia is the word for speaking in other tongues."
        answer = answer_from_passages(draft, "What does the Bible say about speaking in tongues?", passages)
        self.assertIn("Pentecost", answer)
        self.assertIn("edifies the believer", answer)
        self.assertNotIn("the notes say", answer)
        self.assertNotIn("TEXT:", answer)
        self.assertGreater(len(answer), len(draft) + 80)

    def test_a_short_follow_up_is_not_expanded_with_the_raw_notes(self):
        from core.basic_chat import answer_from_passages

        passages = [{
            "title": "Finding a Place to Serve",
            "text": (
                "FINDING A PLACE TO SERVE TEXT: I Peter 4:10-12 (CEV) "
                "Each of you has been blessed with one of God's many wonderful gifts. "
                "There are two non-negotiable elements to serving: Serving requires hands-on activity. "
                "Serving requires commitment."
            ),
            "score": 0.8,
        }]
        draft = (
            "The two non-negotiable elements of serving are hands-on activity and commitment, "
            "as taught in the sermon Finding a Place to Serve."
        )
        answer = answer_from_passages(
            draft,
            "Repeat the two elements I asked about, in one short sentence.",
            passages,
        )
        self.assertIn("hands-on activity", answer)
        self.assertIn("commitment", answer)
        self.assertNotIn("the notes say", answer)
        self.assertNotIn("TEXT:", answer)
        self.assertNotIn("I Peter 4:10-12", answer)
        self.assertLess(len(answer), 280)

    def test_a_follow_up_that_says_i_asked_keeps_the_opening_subject(self):
        from core.basic_chat import search_text

        looked = search_text(
            "Repeat the two elements I asked about, in one short sentence.",
            ["What two non-negotiable elements of serving does Finding a Place to Serve name?"],
        )
        self.assertIn("Finding a Place to Serve", looked)

    def test_inline_marks_become_a_heading_and_a_paragraph(self):
        from core.basic_chat import shape_reply

        raw = (
            'The notes do not use the word "prepare." The closest teaching is '
            "these notes on the vital calling of service. ### The Nature of Service "
            "To serve effectively requires active, physical participation. "
            "* **Commitment:** Service requires both good times and difficult times. "
            "☐ Some doors have keys."
        )
        answer = shape_reply(raw)
        self.assertNotIn("do not use the word", answer)
        self.assertNotIn("#", answer)
        self.assertNotIn("☐", answer)
        self.assertNotRegex(answer, r"(?<!\*)\*(?!\*)")
        self.assertIn("**The Nature of Service**", answer)
        self.assertIn("\n\nTo serve effectively", answer)
        self.assertIn("\n- Commitment:", answer)
        plain = shape_reply("According to the teaching in *The Giver and His Gifts Full*, tongues are a sign.")
        self.assertNotIn("*", plain)
        self.assertIn("The Giver and His Gifts Full", plain)

    def test_an_empty_heading_becomes_a_bullet_and_a_line_star_does_not_remain(self):
        from core.basic_chat import shape_reply

        raw = (
            "**Maintaining Joy in Difficult Circumstances**\n\n"
            "It is possible to maintain a level of joy.\n\n"
            "**Be sober**\n\n"
            "**Hope to the end**\n\n"
            "**Ways to Stay Full of Joy**\n\n"
            "To keep joy in your heart, you can focus on your perspective:\n"
            "* Keep a God-perspective of yourself.\n"
        )
        answer = shape_reply(raw)
        self.assertIn("**Ways to Stay Full of Joy**", answer)
        self.assertIn("- Be sober", answer)
        self.assertIn("- Hope to the end", answer)
        self.assertIn("- Keep a God-perspective of yourself.", answer)
        self.assertNotRegex(answer, r"(?<!\*)\*(?!\*)")
        self.assertLess(answer.index("**Ways to Stay Full of Joy**"), answer.index("To keep joy"))

    def test_a_thin_sermon_brings_in_the_neighboring_chunk(self):
        from core.basic_chat import _fill_thin_sermon

        class Point:
            def __init__(self, text, position):
                self.payload = {
                    "title": "Resurrection Moms",
                    "text": text,
                    "file_hash": "moms",
                    "position": position,
                    "chunk_kind": "sermon_quote",
                }

        class Client:
            def scroll(self, **_kwargs):
                return [
                    Point("The father saw the son afar off.", 2),
                    Point("A different sermon about tithing.", 9),
                    Point("For this my son was dead and is alive again.", 4),
                ], None

        seed = [{
            "title": "Resurrection Moms",
            "text": "He was lost and is found.",
            "file_hash": "moms",
            "position": 3,
            "score": 0.8,
        }]
        filled = _fill_thin_sermon(Client(), "sermon_brain", seed, ["prodigal", "son"])
        blob = " ".join(item["text"] for item in filled)
        self.assertIn("afar off", blob)
        self.assertIn("alive again", blob)
        self.assertNotIn("tithing", blob)

    def test_a_follow_up_searches_the_subject_that_opened_the_chat(self):
        from core.basic_chat import search_text

        priors = [
            "What does Pastor Don teach about the prodigal son?",
            "Say more about that from the same notes. Use a point you have not covered yet.",
        ]
        looked = search_text("What scripture does that teaching use? Quote it.", priors)
        self.assertIn("prodigal son", looked.lower())
        self.assertIn("scripture", looked.lower())

        fresh = search_text("What does Pastor Don teach about tithing?", priors)
        self.assertIn("tithing", fresh.lower())
        self.assertNotIn("prodigal", fresh.lower())

        back = search_text(
            "Return to your first answer and include the part you did not use.",
            priors,
        )
        self.assertIn("prodigal son", back.lower())

        short = search_text(
            "Which verse does that lesson quote?",
            ["Tell me what the notes teach about the lost son who came home."],
        )
        self.assertIn("lost son", short.lower())

    def test_history_keeps_later_turns_until_the_budget(self):
        from core.basic_chat import history_block

        turns = [(f"Question {index}", "Word " * 400) for index in range(8)]
        block = history_block(turns)
        self.assertIn("Question 7", block)
        self.assertLess(len(block), 17000)
        self.assertGreater(len(block), 2000)

    def test_a_clipped_word_and_an_editor_mark_stay_out_of_the_reply(self):
        from core.basic_chat import _plain_marks, shape_reply

        note = _plain_marks(
            "stinence from alcoholic beverages is the only acceptable way of life for the Christian. "
            "We call upon every member to abstain. "
            "Pastor Mark edit / Page 15 of 30"
        )
        self.assertTrue(note.startswith("We call upon"))
        self.assertNotIn("stinence", note)
        self.assertNotIn("Page 15", note)
        shown = shape_reply(
            'In "Community," the notes say: n vain. Remember the Sabbath day. '
            "Pastor Mark edit Page 4 of 30 Moses sat to judge the people."
        )
        self.assertNotIn("Pastor Mark", shown)
        self.assertNotIn("Page 4", shown)
