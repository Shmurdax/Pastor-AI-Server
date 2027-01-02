from django.test import SimpleTestCase

from pastor_ai.prod_http import assert_production_http, production_http_problems


class ProductionHttpSettingsTests(SimpleTestCase):
    def test_debug_mode_allows_wildcard_hosts_and_open_cors(self):
        self.assertEqual(
            production_http_problems(
                debug=True,
                allowed_hosts=["*"],
                cors_allow_all=True,
            ),
            [],
        )

    def test_non_debug_rejects_wildcard_hosts(self):
        problems = production_http_problems(
            debug=False,
            allowed_hosts=["*"],
            cors_allow_all=False,
        )
        self.assertTrue(any("DJANGO_ALLOWED_HOSTS" in item for item in problems))
        with self.assertRaises(ValueError):
            assert_production_http(
                debug=False,
                allowed_hosts=["*"],
                cors_allow_all=False,
            )

    def test_non_debug_rejects_open_cors(self):
        problems = production_http_problems(
            debug=False,
            allowed_hosts=["christianaiapophatictestdomain.com"],
            cors_allow_all=True,
        )
        self.assertTrue(any("DJANGO_CORS_ALLOW_ALL_ORIGINS" in item for item in problems))

    def test_non_debug_accepts_explicit_hosts_and_closed_cors(self):
        self.assertEqual(
            production_http_problems(
                debug=False,
                allowed_hosts=["christianaiapophatictestdomain.com", "localhost"],
                cors_allow_all=False,
            ),
            [],
        )
