"""Shared fixtures.

Every test gets its own data directory so the SQLite memory store never leaks
between tests (or into ``server/.data``). ``reset_deps()`` is what makes that
work: ``get_settings`` is lru_cached, so the new ``CUE_DATA_DIR`` is only seen
once the caches are cleared.
"""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from app.deps import reset_deps


@pytest.fixture(autouse=True)
def isolated_env(tmp_path, monkeypatch):
    """Point the app at a throwaway data dir and clear every cached singleton."""
    monkeypatch.setenv("CUE_DATA_DIR", str(tmp_path / "data"))
    reset_deps()
    yield
    reset_deps()


@pytest.fixture
def client():
    """A client that does not follow redirects, so ``/`` stays a 307 in tests."""
    from app.main import create_app

    with TestClient(create_app(), follow_redirects=False) as c:
        yield c
