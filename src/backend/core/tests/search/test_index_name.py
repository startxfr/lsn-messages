"""Tests for the name of the OpenSearch index."""

from django.test import override_settings

import pytest

from core.services.search.mapping import get_message_index


@pytest.fixture(autouse=True)
def fixture_no_xdist_suffix(monkeypatch):
    """Under pytest-xdist the name carries the worker suffix: the tests set it themselves."""
    monkeypatch.setattr("core.services.search.mapping._XDIST_WORKER", "")


def test_message_index_default_name():
    """Without a prefix the index keeps the historical name."""
    assert get_message_index() == "messages"


@override_settings(OPENSEARCH_INDEX_PREFIX="")
def test_message_index_empty_prefix():
    """An empty prefix is the same as no prefix."""
    assert get_message_index() == "messages"


@override_settings(OPENSEARCH_INDEX_PREFIX="tenant-a_")
def test_message_index_with_prefix():
    """The prefix is used as it is, with no separator added."""
    assert get_message_index() == "tenant-a_messages"


@override_settings(OPENSEARCH_INDEX_PREFIX="tenant-a")
def test_message_index_prefix_is_verbatim():
    """A prefix without a separator is concatenated as well."""
    assert get_message_index() == "tenant-amessages"


def test_message_index_follows_the_setting_at_call_time(settings):
    """The name is read when used, so two instances never share an index."""
    settings.OPENSEARCH_INDEX_PREFIX = "one_"
    first = get_message_index()
    settings.OPENSEARCH_INDEX_PREFIX = "two_"
    assert first == "one_messages"
    assert get_message_index() == "two_messages"


def test_message_index_keeps_the_xdist_suffix(monkeypatch, settings):
    """The pytest-xdist worker suffix is still added, after the prefix."""
    monkeypatch.setattr("core.services.search.mapping._XDIST_WORKER", "gw3")
    assert get_message_index() == "messages_gw3"
    settings.OPENSEARCH_INDEX_PREFIX = "tenant-a_"
    assert get_message_index() == "tenant-a_messages_gw3"


@pytest.mark.parametrize("prefix", ["a_", "lasuite-prod_main_", "x1_"])
def test_message_index_is_a_valid_name(settings, prefix):
    """The result is lowercase with no space, as OpenSearch requires."""
    settings.OPENSEARCH_INDEX_PREFIX = prefix
    name = get_message_index()
    assert name == name.lower()
    assert " " not in name
