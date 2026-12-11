"""Memory: what gets kept, what comes back, and what never leaks."""

from __future__ import annotations

import pytest

from app.models import MemoryHit
from app.services.memory import (
    LocalMemory,
    Mem0Memory,
    _tokens,
    build_memory_context,
    should_remember,
)


def test_tokens_lowercase_and_drop_short_words():
    assert _tokens("My name is Priya, ok?") == {"name", "priya"}


def test_tokens_of_punctuation_only_is_empty():
    assert _tokens("!!! ,,, ...") == set()


def test_backends_report_their_names():
    assert LocalMemory.name == "local"
    assert Mem0Memory.name == "mem0"


async def test_add_then_all_returns_newest_first(tmp_path):
    memory = LocalMemory(tmp_path / "m.sqlite3")
    await memory.add("demo", "My name is Priya")
    await memory.add("demo", "I prefer morning meetings")
    facts = await memory.all("demo")
    assert [h.text for h in facts] == ["I prefer morning meetings", "My name is Priya"]
    assert all(h.score == 1.0 for h in facts)
    assert all(h.source == "local" for h in facts)


async def test_add_skips_too_short_and_duplicate_facts(tmp_path):
    memory = LocalMemory(tmp_path / "m.sqlite3")
    await memory.add("demo", "abc")  # under four characters
    await memory.add("demo", "My name is Priya")
    await memory.add("demo", "my name IS priya")  # case-insensitive duplicate
    assert [h.text for h in await memory.all("demo")] == ["My name is Priya"]


async def test_facts_are_isolated_per_user(tmp_path):
    memory = LocalMemory(tmp_path / "m.sqlite3")
    await memory.add("alice", "My name is Alice")
    await memory.add("bob", "My name is Bob")
    assert [h.text for h in await memory.all("alice")] == ["My name is Alice"]
    assert [h.text for h in await memory.all("bob")] == ["My name is Bob"]


async def test_search_ranks_by_token_overlap(tmp_path):
    memory = LocalMemory(tmp_path / "m.sqlite3")
    await memory.add("demo", "My name is Priya")
    await memory.add("demo", "I prefer morning meetings")
    hits = await memory.search("demo", "Priya")
    assert [(h.text, h.score) for h in hits] == [("My name is Priya", 1.0)]


async def test_search_with_no_query_returns_everything_by_recency(tmp_path):
    memory = LocalMemory(tmp_path / "m.sqlite3")
    await memory.add("demo", "My name is Priya")
    await memory.add("demo", "I prefer morning meetings")
    hits = await memory.search("demo", "")
    assert {h.text: h.score for h in hits} == {
        "My name is Priya": 0.2,
        "I prefer morning meetings": 0.2,
    }


async def test_search_honours_the_limit(tmp_path):
    memory = LocalMemory(tmp_path / "m.sqlite3")
    await memory.add("demo", "I like espresso")
    await memory.add("demo", "I like filter coffee")
    hits = await memory.search("demo", "coffee", limit=1)
    assert len(hits) == 1


@pytest.mark.parametrize(
    "text",
    [
        "My name is Priya",
        "I prefer morning meetings",
        "deadline is Friday",
        "I work at Northwind",
        "call me P",
    ],
)
def test_should_remember_keeps_personal_facts(text):
    assert should_remember(text) is True


@pytest.mark.parametrize("text", ["hello there", "ok", "thanks!", "x" * 500])
def test_should_remember_drops_noise_and_oversized_facts(text):
    assert should_remember(text) is False


def test_build_memory_context_is_empty_without_hits():
    assert build_memory_context([]) == ""


def test_build_memory_context_formats_a_bullet_list():
    hits = [MemoryHit(text="My name is Priya", score=1.0), MemoryHit(text="I use Arc", score=0.9)]
    assert build_memory_context(hits) == (
        "Known facts about this user (use for voice and context, never quote verbatim):\n"
        "- My name is Priya\n"
        "- I use Arc"
    )


def test_build_memory_context_honours_the_limit():
    hits = [MemoryHit(text=f"fact {i}", score=1.0) for i in range(10)]
    rendered = build_memory_context(hits, limit=2)
    assert rendered.endswith("- fact 0\n- fact 1")
    assert "fact 2" not in rendered
