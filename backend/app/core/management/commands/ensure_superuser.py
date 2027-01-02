"""Ensure a Django admin superuser exists (idempotent).

Requires DJANGO_SUPERUSER_PASSWORD. The published default password is rejected.
Override the username and email with DJANGO_SUPERUSER_USERNAME /
DJANGO_SUPERUSER_EMAIL.

An existing superuser keeps the password already stored in Django. Changing
DJANGO_SUPERUSER_PASSWORD does not rewrite that password on restart.
"""
from __future__ import annotations

import os

from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand, CommandError

from core.postgres_sequences import reset_id_sequences

# Published in older install docs. Never accept it again.
_REJECTED_PASSWORDS = frozenset({"admin123"})


def require_superuser_password(password: str | None) -> str:
    value = (password or "").strip()
    if not value:
        raise CommandError(
            "DJANGO_SUPERUSER_PASSWORD must be set to a unique staff password."
        )
    if value in _REJECTED_PASSWORDS:
        raise CommandError(
            "DJANGO_SUPERUSER_PASSWORD must not be the published default password."
        )
    return value


class Command(BaseCommand):
    help = "Create the Django admin superuser if it does not already exist."

    def handle(self, *args, **options):
        # Heal sequences after a data-only catalog restore so ingest can insert jobs.
        reset_id_sequences()
        username = os.getenv("DJANGO_SUPERUSER_USERNAME", "admin")
        password = require_superuser_password(os.getenv("DJANGO_SUPERUSER_PASSWORD"))
        email = os.getenv("DJANGO_SUPERUSER_EMAIL", "admin@localhost")

        User = get_user_model()
        user = User.objects.filter(username=username).first()
        if user is None:
            User.objects.create_superuser(
                username=username,
                email=email,
                password=password,
            )
            self.stdout.write(self.style.SUCCESS(f"Created superuser '{username}'."))
            return

        changed = False
        if not user.is_staff:
            user.is_staff = True
            changed = True
        if not user.is_superuser:
            user.is_superuser = True
            changed = True
        if not user.has_usable_password():
            user.set_password(password)
            changed = True
        if email and user.email != email:
            user.email = email
            changed = True

        if changed:
            user.save()
            self.stdout.write(
                self.style.SUCCESS(f"Updated superuser '{username}' flags.")
            )
        else:
            self.stdout.write(f"Superuser '{username}' already present.")
