import os
from io import StringIO
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.core.management.base import CommandError
from django.test import TestCase

_STRONG_PASSWORD = "unique-staff-password"


class EnsureSuperuserCommandTests(TestCase):
    def test_creates_admin_superuser_from_env_password(self):
        out = StringIO()
        with patch.dict(os.environ, {"DJANGO_SUPERUSER_PASSWORD": _STRONG_PASSWORD}):
            call_command("ensure_superuser", stdout=out)

        user = get_user_model().objects.get(username="admin")
        self.assertTrue(user.is_staff)
        self.assertTrue(user.is_superuser)
        self.assertTrue(user.check_password(_STRONG_PASSWORD))
        self.assertIn("Created superuser", out.getvalue())

    def test_does_not_reset_an_existing_password(self):
        User = get_user_model()
        User.objects.create_user(username="admin", password="old-password")

        out = StringIO()
        with patch.dict(os.environ, {"DJANGO_SUPERUSER_PASSWORD": _STRONG_PASSWORD}):
            call_command("ensure_superuser", stdout=out)

        user = User.objects.get(username="admin")
        self.assertTrue(user.is_staff)
        self.assertTrue(user.is_superuser)
        self.assertTrue(user.check_password("old-password"))
        self.assertFalse(user.check_password(_STRONG_PASSWORD))
        self.assertIn("Updated superuser", out.getvalue())

    def test_is_idempotent_when_superuser_already_exists(self):
        User = get_user_model()
        User.objects.create_superuser(
            username="admin",
            email="admin@localhost",
            password=_STRONG_PASSWORD,
        )

        out = StringIO()
        with patch.dict(os.environ, {"DJANGO_SUPERUSER_PASSWORD": _STRONG_PASSWORD}):
            call_command("ensure_superuser", stdout=out)

        self.assertEqual(User.objects.filter(username="admin").count(), 1)
        self.assertIn("already present", out.getvalue())

    def test_rejects_missing_password(self):
        with patch.dict(os.environ, {"DJANGO_SUPERUSER_PASSWORD": ""}):
            with self.assertRaises(CommandError):
                call_command("ensure_superuser")
        self.assertFalse(get_user_model().objects.filter(username="admin").exists())

    def test_rejects_published_default_password(self):
        with patch.dict(os.environ, {"DJANGO_SUPERUSER_PASSWORD": "admin123"}):
            with self.assertRaises(CommandError):
                call_command("ensure_superuser")
        self.assertFalse(get_user_model().objects.filter(username="admin").exists())
