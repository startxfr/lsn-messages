"""Tests for the configurable session engine (OIDC back-channel logout needs database sessions)."""

import os
from unittest import mock

from django.contrib.sessions.backends.cached_db import KEY_PREFIX
from django.contrib.sessions.models import Session
from django.core.cache import cache
from django.urls import reverse

import pytest
from rest_framework.test import APIClient

from core import factories

pytestmark = pytest.mark.django_db

CACHED_DB_ENGINE = "django.contrib.sessions.backends.cached_db"


@pytest.mark.skipif(
    "SESSION_ENGINE" in os.environ, reason="the environment sets the engine"
)
def test_session_engine_is_the_cache_by_default(settings):
    """Without a SESSION_ENGINE setting the sessions stay in the cache only."""
    assert settings.SESSION_ENGINE == "django.contrib.sessions.backends.cache"


def test_session_engine_cached_db_logs_in_and_writes_the_database(settings):
    """With cached_db a login writes a database session that the API accepts."""
    settings.SESSION_ENGINE = CACHED_DB_ENGINE
    user = factories.UserFactory()
    client = APIClient()
    client.force_login(user)

    assert Session.objects.count() == 1

    response = client.get(reverse("users-me"))
    assert response.status_code == 200
    assert response.json()["id"] == str(user.id)


@pytest.mark.skipif(
    "SESSION_ENGINE" in os.environ, reason="the environment sets the engine"
)
def test_session_engine_cache_only_writes_no_database_row(settings):
    """With the default engine no row is written in the session table."""
    user = factories.UserFactory()
    client = APIClient()
    client.force_login(user)

    assert client.get(reverse("users-me")).status_code == 200
    assert Session.objects.count() == 0


def test_session_engine_cached_db_cache_error_keeps_session(settings):
    """With cached_db, a session the cache fails to read is read from the database."""
    settings.SESSION_ENGINE = CACHED_DB_ENGINE
    user = factories.UserFactory()
    client = APIClient()
    client.force_login(user)
    cache_get = cache.get

    def get(key, *args, **kwargs):
        if key.startswith(KEY_PREFIX):
            raise ConnectionError("cache unreachable")
        return cache_get(key, *args, **kwargs)

    with mock.patch.object(cache, "get", side_effect=get):
        response = client.get(reverse("users-me"))

    assert response.status_code == 200
    assert response.json()["id"] == str(user.id)
    assert Session.objects.count() == 1


def test_session_engine_cached_db_deleted_session_logs_out(settings):
    """With cached_db, deleting the database session (back-channel logout) ends the login."""
    settings.SESSION_ENGINE = CACHED_DB_ENGINE
    user = factories.UserFactory()
    client = APIClient()
    client.force_login(user)
    assert client.get(reverse("users-me")).status_code == 200

    Session.objects.all().delete()
    cache.clear()

    assert client.get(reverse("users-me")).status_code == 401
