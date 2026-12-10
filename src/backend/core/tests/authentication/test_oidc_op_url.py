"""Tests for the OIDC issuer setting that the OIDC back-channel logout compares with `iss`."""

import os

import pytest


def test_oidc_op_url_is_a_setting(settings):
    """django-lasuite reads settings.OIDC_OP_URL to validate the logout token: it must exist."""
    assert hasattr(settings, "OIDC_OP_URL")


@pytest.mark.skipif("OIDC_OP_URL" in os.environ, reason="the environment sets the issuer")
def test_oidc_op_url_is_empty_by_default(settings):
    """Without OIDC_OP_URL in the environment the issuer is not set."""
    assert settings.OIDC_OP_URL is None
