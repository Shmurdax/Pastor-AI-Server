from django.contrib.auth.models import User
from django.test import RequestFactory, TestCase
from rest_framework.authtoken.models import Token
from rest_framework.test import APIClient

from api.models import Profile
from core.models import ChatMessage, ResponseReport
from core.views import _scoped_session_id


class ResponseReportOwnershipTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.owner = self._premium_user("owner@church.org")
        self.other = self._premium_user("other@church.org")
        self.owner_token = Token.objects.create(user=self.owner)
        self.other_token = Token.objects.create(user=self.other)
        self.owner_message = ChatMessage.objects.create(
            session_id="s:owner",
            user=self.owner,
            user_query="What is faith?",
            ai_response="Faith is trust in God.",
        )
        self.other_message = ChatMessage.objects.create(
            session_id="s:other",
            user=self.other,
            user_query="Private question",
            ai_response="Private answer",
        )

    def _premium_user(self, email):
        user = User.objects.create_user(
            username=email,
            email=email,
            password="MemberPass123!",
        )
        user.profile.subscription_status = Profile.SubscriptionStatus.ACTIVE
        user.profile.email_verified = True
        user.profile.save(update_fields=["subscription_status", "email_verified"])
        return user

    def _report(self, token, message_id, session_id="chat-1"):
        self.client.credentials(HTTP_AUTHORIZATION=f"Token {token.key}")
        return self.client.post(
            "/api/response-reports/",
            {
                "message_id": message_id,
                "reason": "inaccurate",
                "details": "Please review this reply.",
                "session_id": session_id,
            },
            format="json",
        )

    def test_member_can_report_their_own_reply(self):
        res = self._report(self.owner_token, self.owner_message.id)
        self.assertEqual(res.status_code, 201, res.data)
        report = ResponseReport.objects.get(pk=res.data["id"])
        self.assertEqual(report.user_id, self.owner.id)
        self.assertEqual(report.user_query_snapshot, "What is faith?")
        self.assertEqual(report.ai_response_snapshot, "Faith is trust in God.")

    def test_member_cannot_report_another_members_reply(self):
        res = self._report(self.owner_token, self.other_message.id)
        self.assertEqual(res.status_code, 404, res.data)
        self.assertFalse(ResponseReport.objects.exists())

    def test_legacy_unowned_message_requires_the_reporters_session(self):
        request = RequestFactory().post("/api/response-reports/")
        request.user = self.owner
        session_id = _scoped_session_id(request, "legacy-chat")
        legacy = ChatMessage.objects.create(
            session_id=session_id,
            user=None,
            user_query="Old question",
            ai_response="Old answer",
        )
        denied = self._report(self.other_token, legacy.id, session_id="legacy-chat")
        self.assertEqual(denied.status_code, 404, denied.data)
        allowed = self._report(self.owner_token, legacy.id, session_id="legacy-chat")
        self.assertEqual(allowed.status_code, 201, allowed.data)
