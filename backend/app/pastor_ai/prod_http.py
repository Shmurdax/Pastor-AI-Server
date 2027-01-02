"""Reject public HTTP settings that are unsafe when Django debug is off."""

from __future__ import annotations


def production_http_problems(
    *,
    debug: bool,
    allowed_hosts: list[str],
    cors_allow_all: bool,
) -> list[str]:
    """Return reasons a non-debug process must not serve HTTP."""
    if debug:
        return []

    problems: list[str] = []
    hosts = [host.strip() for host in allowed_hosts if host and host.strip()]
    if not hosts or "*" in hosts:
        problems.append(
            "DJANGO_ALLOWED_HOSTS must list explicit hosts when DJANGO_DEBUG is false"
        )
    if cors_allow_all:
        problems.append(
            "DJANGO_CORS_ALLOW_ALL_ORIGINS must be false when DJANGO_DEBUG is false"
        )
    return problems


def assert_production_http(
    *,
    debug: bool,
    allowed_hosts: list[str],
    cors_allow_all: bool,
) -> None:
    problems = production_http_problems(
        debug=debug,
        allowed_hosts=allowed_hosts,
        cors_allow_all=cors_allow_all,
    )
    if problems:
        raise ValueError("; ".join(problems))
