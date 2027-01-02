from unittest.mock import patch

from django.conf import settings
from django.test import SimpleTestCase, TestCase, override_settings

from pastor_ai.robots import NOINDEX_HEADER_VALUE, path_requires_noindex


class PathRequiresNoindexTests(SimpleTestCase):
    def test_admin_paths(self):
        self.assertTrue(path_requires_noindex("/admin/"))
        self.assertTrue(path_requires_noindex("/admin/login/"))
        self.assertTrue(path_requires_noindex("/admin/core/ingestion/"))
        self.assertTrue(path_requires_noindex(f"/{settings.ADMIN_URL_PATH}/"))
        self.assertTrue(path_requires_noindex(f"/{settings.ADMIN_URL_PATH}/login/"))

    def test_api_paths(self):
        self.assertTrue(path_requires_noindex("/api/"))
        self.assertTrue(path_requires_noindex("/api/chat/"))
        self.assertTrue(path_requires_noindex("/api/auth/login/"))

    def test_public_paths(self):
        self.assertFalse(path_requires_noindex("/"))
        self.assertFalse(path_requires_noindex("/chat"))
        self.assertFalse(path_requires_noindex("/sermons/example.pdf"))


@override_settings(
    ROOT_URLCONF="pastor_ai.urls",
    DJANGO_USE_SQLITE="1",
    FRONTEND_BUILD_DIR="/nonexistent-frontend-for-robots-tests",
    STORAGES={
        "default": {"BACKEND": "django.core.files.storage.FileSystemStorage"},
        "staticfiles": {"BACKEND": "django.contrib.staticfiles.storage.StaticFilesStorage"},
    },
)
class RobotsAndNoindexIntegrationTests(TestCase):
    def test_robots_txt_blocks_admin_and_api_for_all_agents(self):
        response = self.client.get("/robots.txt")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "text/plain; charset=utf-8")
        body = response.content.decode()
        self.assertIn("User-agent: *", body)
        self.assertIn("Disallow: /admin/", body)
        self.assertIn("Disallow: /api/", body)

    def test_admin_login_has_noindex_header(self):
        response = self.client.get(f"/{settings.ADMIN_URL_PATH}/login/")
        self.assertEqual(response["X-Robots-Tag"], NOINDEX_HEADER_VALUE)

    def test_public_admin_decoy_has_noindex_header(self):
        response = self.client.get("/admin/login/")
        self.assertEqual(response.status_code, 404)
        self.assertEqual(response["X-Robots-Tag"], NOINDEX_HEADER_VALUE)

    def test_api_chat_has_noindex_header(self):
        response = self.client.post("/api/chat/", data={}, content_type="application/json")
        self.assertEqual(response["X-Robots-Tag"], NOINDEX_HEADER_VALUE)

    def test_chat_translate_and_legacy_chat_require_auth(self):
        # /api/chat/ is the basic retrieval stream and requires a Premium token.
        chat = self.client.post("/api/chat/", data={}, content_type="application/json")
        self.assertEqual(chat.status_code, 401)
        self.assertEqual(chat["X-Robots-Tag"], NOINDEX_HEADER_VALUE)
        with patch("core.basic_chat_views.warm_llm", return_value=True):
            warmup = self.client.post("/api/chat/warmup/", data={}, content_type="application/json")
        self.assertEqual(warmup.status_code, 200)
        self.assertTrue(warmup.json()["ok"])
        self.assertEqual(warmup["X-Robots-Tag"], NOINDEX_HEADER_VALUE)
        # /api/translate/ retranslates a visible reply when the display language changes.
        translate = self.client.post("/api/translate/", data={}, content_type="application/json")
        self.assertEqual(translate.status_code, 401)
        self.assertEqual(translate["X-Robots-Tag"], NOINDEX_HEADER_VALUE)
        # /chat/ is the legacy alias of the same Premium chat route.
        legacy = self.client.post("/chat/", data={}, content_type="application/json")
        self.assertEqual(legacy.status_code, 401)

    def test_home_does_not_have_noindex_header(self):
        response = self.client.get("/")
        self.assertNotIn("X-Robots-Tag", response)
