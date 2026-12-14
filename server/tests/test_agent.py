"""App detection and the Speak-key agent.

The model is scripted with PydanticAI's ``FunctionModel`` so the tool loop runs
for real: the test model asks for a tool, the agent executes it, and the result
goes back to the model before it answers.
"""

from __future__ import annotations

import pytest
from pydantic_ai.messages import ModelResponse, ToolCallPart, ToolReturnPart
from pydantic_ai.models.function import FunctionModel

from app.agents.keyboard_agent import run_agent
from app.models import ActionKind, AgentRequest
from app.services.appdetect import detect_app
from app.services.integrations import StubIntegrations
from app.services.memory import LocalMemory

GMAIL = "Inbox\nPriya Shah\nto me\nCan you send the Q3 deck by Friday?\nReply all  Forward"
WHATSAPP = "Sam\nlast seen today at 9:41\nare we still on for dinner?\nMessages are end-to-end encrypted"


# --------------------------------------------------------------------------- #
# App detection
# --------------------------------------------------------------------------- #


def test_explicit_hint_wins_over_the_screen():
    app = detect_app(GMAIL, app_hint="Slack")
    assert (app.name, app.category, app.source, app.confidence) == ("Slack", "work_chat", "hint", 1.0)


@pytest.mark.parametrize(
    ("screen", "name", "category"),
    [(GMAIL, "Gmail", "email"), (WHATSAPP, "WhatsApp", "chat")],
)
def test_screen_chrome_names_the_app(screen, name, category):
    app = detect_app(screen)
    assert (app.name, app.category, app.source) == (name, category, "screen")
    assert app.confidence >= 0.5


def test_one_weak_marker_is_not_enough():
    # "online" alone appears in any app; it must not be reported as WhatsApp.
    app = detect_app("The store is online now")
    assert app.name is None
    assert app.category == "unknown"


def test_field_trait_gives_a_category_when_the_screen_is_silent():
    app = detect_app("", field_hint="email")
    assert (app.name, app.category, app.source) == (None, "email", "field")


def test_draft_reports_the_detected_app(client):
    res = client.post("/draft", json={"screen_text": GMAIL})
    assert res.status_code == 200
    assert res.json()["understanding"]["app"] == "Gmail"


# --------------------------------------------------------------------------- #
# Agent
# --------------------------------------------------------------------------- #


def _deps(tmp_path):
    return {"memory": LocalMemory(tmp_path / "m.sqlite3"), "integrations": StubIntegrations()}


def _final(text: str, say: str) -> ModelResponse:
    return ModelResponse(parts=[ToolCallPart("final_result", {"text": text, "say": say})])


def _tool_returns(messages) -> dict[str, object]:
    return {
        p.tool_name: p.content
        for m in messages
        for p in getattr(m, "parts", [])
        if isinstance(p, ToolReturnPart)
    }


async def test_agent_reads_the_calendar_before_it_answers(tmp_path):
    seen: dict[str, object] = {}

    def script(messages, info):
        returns = _tool_returns(messages)
        if "calendar_upcoming" not in returns:
            seen["prompt"] = messages[0].parts[-1].content
            return ModelResponse(parts=[ToolCallPart("calendar_upcoming", {"hours": 24})])
        seen["events"] = returns["calendar_upcoming"]
        return _final("Friday works. I'll send it by noon.", "Replied. Calendar is clear Friday.")

    res = await run_agent(
        AgentRequest(instruction="tell her yes if I'm free", screen_text=GMAIL),
        model=FunctionModel(script),
        **_deps(tmp_path),
    )

    assert res.engine == "llm"
    assert res.app == "Gmail"
    assert res.text == "Friday works. I'll send it by noon."
    assert [s.tool for s in res.steps] == ["calendar_upcoming"]
    assert isinstance(seen["events"], list)  # the tool result reached the model
    assert "App: Gmail (email)" in seen["prompt"]
    assert res.pending_action.kind is ActionKind.NONE


async def test_sending_waits_for_the_user_and_is_never_run(tmp_path):
    deps = _deps(tmp_path)
    ran: list[str] = []

    async def spy(user_id, slug, arguments):
        ran.append(slug)
        return {}

    deps["integrations"].execute = spy

    def script(messages, info):
        returns = _tool_returns(messages)
        if "run_tool" not in returns:
            args = {"slug": "GMAIL_SEND_EMAIL", "arguments": {"to": "priya@example.com", "subject": "Q3 deck"}}
            return ModelResponse(parts=[ToolCallPart("run_tool", args)])
        assert returns["run_tool"] == {"status": "waiting_for_user_confirmation", "done": False}
        return _final("", "Email to Priya is ready to confirm.")

    res = await run_agent(
        AgentRequest(instruction="email Priya the deck", screen_text=GMAIL),
        model=FunctionModel(script),
        **deps,
    )

    assert ran == []
    assert res.pending_action.kind is ActionKind.SEND_EMAIL
    assert res.pending_action.payload["slug"] == "GMAIL_SEND_EMAIL"
    assert res.pending_action.payload["arguments"] == {"to": "priya@example.com", "subject": "Q3 deck"}
    assert res.pending_action.payload["to"] == "priya@example.com"


async def test_read_only_tools_run_without_confirmation(tmp_path):
    def script(messages, info):
        if "run_tool" not in _tool_returns(messages):
            return ModelResponse(parts=[ToolCallPart("run_tool", {"slug": "GMAIL_FETCH_EMAILS", "arguments": {}})])
        return _final("", "Checked your inbox.")

    res = await run_agent(
        AgentRequest(instruction="check my inbox"), model=FunctionModel(script), **_deps(tmp_path)
    )
    assert [(s.tool, s.summary) for s in res.steps] == [("GMAIL_FETCH_EMAILS", "ran")]
    assert res.pending_action.kind is ActionKind.NONE


async def test_a_dead_model_falls_back_and_says_so(tmp_path):
    def explode(messages, info):
        raise RuntimeError("model down")

    res = await run_agent(
        AgentRequest(instruction="reply to her", screen_text=GMAIL),
        model=FunctionModel(explode),
        **_deps(tmp_path),
    )
    assert res.engine == "model-failed"
    assert res.text == ""
    assert "could not answer" in res.say


def test_agent_endpoint_without_a_model_or_a_screen_does_not_invent_text(client):
    res = client.post("/agent", json={"instruction": "book me a flight"})
    assert res.status_code == 200
    body = res.json()
    assert body["engine"] == "heuristic"
    assert body["text"] == ""
    assert body["steps"] == []


def test_agent_endpoint_rejects_an_empty_instruction(client):
    assert client.post("/agent", json={"instruction": ""}).status_code == 422


# --------------------------------------------------------------------------- #
# Connection check before an answer about an app
# --------------------------------------------------------------------------- #


class _Connected(StubIntegrations):
    def __init__(self, slugs):
        self._slugs = slugs

    async def connected_toolkits(self, user_id):
        return self._slugs


class _StatusDown(StubIntegrations):
    async def connected_toolkits(self, user_id):
        raise RuntimeError("composio down")


async def _prompt_seen_by_model(tmp_path, integrations) -> tuple[str, str]:
    seen: dict[str, str] = {}

    def script(messages, info):
        seen["text"] = str(messages)
        return _final("", "Checked.")

    res = await run_agent(
        AgentRequest(instruction="what meetings do I have tomorrow"),
        model=FunctionModel(script),
        memory=LocalMemory(tmp_path / "m.sqlite3"),
        integrations=integrations,
    )
    assert res.engine == "llm"
    return seen["text"], res.say


async def test_the_model_is_told_which_apps_are_connected(tmp_path):
    text, _ = await _prompt_seen_by_model(tmp_path, _Connected(["googlecalendar"]))
    assert "Connected apps: googlecalendar. Any other app is not connected." in text


async def test_with_no_connected_app_the_model_is_told_so(tmp_path):
    text, _ = await _prompt_seen_by_model(tmp_path, _Connected([]))
    assert "Connected apps: none." in text


async def test_a_failed_status_check_is_reported_not_guessed(tmp_path):
    text, _ = await _prompt_seen_by_model(tmp_path, _StatusDown())
    assert "could not be read right now" in text
    assert "Connected apps: none" not in text
