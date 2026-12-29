import asyncio
import json

import httpx
import pytest

from vehicle_intel import copilot
from vehicle_intel.copilot import MODELS, Copilot, unsupported_numbers
from vehicle_intel.drive import run_drive
from vehicle_intel.providers import Place, Providers, Weather
from vehicle_intel.simulator import SCENARIOS

SEED = SCENARIOS["cooling_failure"].demo_seed


def say(text):
    return httpx.Response(200, json={"choices": [{"message": {"content": text}}]})


def call(name, args="{}"):
    return httpx.Response(
        200,
        json={
            "choices": [
                {
                    "message": {
                        "content": "",
                        "tool_calls": [
                            {
                                "id": "1",
                                "type": "function",
                                "function": {"name": name, "arguments": args},
                            }
                        ],
                    }
                }
            ]
        },
    )


def ask(replies, question="How is the truck?", key="test", t=700):
    """Runs the copilot against scripted model replies. Returns the answer and requests sent."""
    queue, sent = list(replies), []

    def handler(request):
        sent.append(json.loads(request.content))
        return queue.pop(0)

    async def go():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            bot = Copilot(client, Providers(client), key)
            return await bot.ask(
                [{"role": "user", "content": question}], run_drive("cooling_failure", SEED), t
            )

    return asyncio.run(go()), sent


@pytest.mark.parametrize(
    "answer,source,bad",
    [
        ("Charge is 74%.", '{"soc": 73.6}', []),
        ("About 1,204 miles.", '{"m": 1204}', []),
        ("It is 12.4 kWh.", '{"k": 12.41}', []),
        ("You have 300 miles.", '{"m": 210}', ["300"]),
    ],
)
def test_number_check(answer, source, bad):
    assert unsupported_numbers(answer, [source]) == bad


def test_tool_result_reaches_the_model_and_answer_is_verified():
    answer, sent = ask([call("get_vehicle_status"), say("Motor cooling is failing. Ease off.")])
    assert answer.verified and answer.tools == ["get_vehicle_status"]
    assert "Motor cooling is failing" in sent[1]["messages"][-1]["content"]


def test_invented_number_is_retried_then_flagged():
    made_up = "You have 987 miles left."
    answer, sent = ask([call("get_vehicle_status"), say(made_up), say(made_up)])
    assert not answer.verified and answer.unsupported == ["987"]
    assert "987" in sent[2]["messages"][-1]["content"]


def test_rate_limit_moves_to_the_next_model():
    answer, sent = ask([httpx.Response(429), say("All good.")])
    assert answer.model == MODELS[1]
    assert [s["model"] for s in sent] == list(MODELS[:2])


def test_all_models_down_still_gives_the_real_alert():
    answer, _ = ask([httpx.Response(500)] * len(MODELS))
    assert answer.model is None and "cooling" in answer.text


def test_repeated_answer_is_shown_once():
    answer, _ = ask([say("All good here.All good here.")])
    assert answer.text.count("All good here.") == 1


def test_no_key_makes_no_calls():
    answer, sent = ask([], key="")
    assert sent == [] and "cooling" in answer.text


def test_bad_tool_arguments_do_not_crash():
    answer, sent = ask([call("estimate_range", '{"speed_mph": "fast"}'), say("Try again.")])
    assert answer.text.startswith("Try again.")
    assert "not valid" in sent[1]["messages"][-1]["content"]


def test_real_alerts_are_sent_even_if_the_model_never_looks_them_up():
    _, sent = ask([say("Fine.")])
    assert "Motor cooling is failing" in sent[0]["messages"][0]["content"]


def test_forgotten_alert_is_added_to_the_answer():
    answer, _ = ask([say("The trip is fine.")])
    assert "Active alert: Motor cooling is failing" in answer.text


def test_mentioned_alert_is_not_repeated():
    answer, _ = ask([say("Your motor cooling is failing, ease off.")])
    assert "Active alert:" not in answer.text


def test_copilot_cannot_see_the_future():
    _, sent = ask([call("get_vehicle_status"), say("Fine.")], t=60)
    assert json.loads(sent[1]["messages"][-1]["content"])["active_alerts"] == "none"
    assert "cooling" not in sent[0]["messages"][0]["content"].lower()


def test_a_requested_chart_is_returned_with_the_answer():
    args = json.dumps({"kind": "line", "signals": ["motor_temp", "speed"], "last_minutes": 5})
    answer, sent = ask([call("make_chart", args), say("Motor cooling is failing; see the chart.")])
    assert answer.chart["kind"] == "line" and answer.verified
    # The model gets a summary, not every data point.
    assert len(sent[1]["messages"][-1]["content"]) < 900


@pytest.mark.parametrize(
    "args", ['{"kind": "line", "signals": ["passwords"]}', '{"kind": "drop table"}', "not json"]
)
def test_invalid_chart_requests_reach_the_model_as_errors(args):
    answer, sent = ask([call("make_chart", args), say("I could not draw that. Cooling failing.")])
    assert answer.chart is None
    assert "error" in sent[1]["messages"][-1]["content"]


@pytest.mark.parametrize(
    "tool,args,expect",
    [
        ("get_history", '{"signal": "voltage", "last_minutes": 5}', "Battery voltage"),
        ("predict_risk", "{}", "alarm already active"),
        ("compare_drives", '{"drives": ["city", "highway"]}', "Healthy highway drive"),
        ("model_performance", "{}", "false alarms per hour of driving"),
    ],
)
def test_new_tools_answer_from_real_calculations(tool, args, expect):
    answer, sent = ask([call(tool, args), say("Cooling is failing.")])
    assert expect in sent[1]["messages"][-1]["content"]
    assert answer.tools == [tool]


def test_engineer_mode_changes_only_the_style():
    _, simple = ask([say("Cooling.")])
    assert "everyday words" in simple[0]["messages"][0]["content"]


def test_a_short_rate_limit_is_waited_out():
    busy = [httpx.Response(429, headers={"retry-after": "0.01"}) for _ in MODELS]
    answer, sent = ask([*busy, say("Cooling is failing.")])
    assert answer.model == MODELS[0] and len(sent) == len(MODELS) + 1


def test_a_long_rate_limit_gives_the_offline_answer_at_once():
    busy = [httpx.Response(429, headers={"retry-after": "600"}) for _ in MODELS]
    answer, sent = ask(busy)
    assert answer.model is None and len(sent) == len(MODELS)


def test_forecast_survives_two_chargers_at_the_same_distance(monkeypatch):
    """Seen live: sorting (distance, station) pairs crashed when two distances were equal."""
    updated, stations = copilot.load_stations()
    monkeypatch.setattr(copilot, "load_stations", lambda: (updated, [stations[0]] * 4))

    class Fake:
        async def geocode(self, place, count):
            return [Place(39.3, -120.2, "Truckee, California")]

        async def weather(self, points, hours):
            return [Weather(0.0, 5.0, 0.0) for _ in points]

    bot = Copilot(None, Fake(), "key")
    drive = run_drive("normal", 1)
    out = asyncio.run(bot._run_tool("get_forecast", {"place": "Truckee, CA"}, drive, 300))
    assert out["forecast"][0]["temp_f"] == 32 and len(out["nearest_fast_chargers"]) == 3


def test_a_chart_that_was_never_drawn_is_not_described():
    """Seen live with the smaller model."""
    answer, _ = ask([say("Motor cooling is failing. The chart shows the energy use.")])
    assert answer.text == "Motor cooling is failing."
