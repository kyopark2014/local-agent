import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from application.api.routes_chat import _track_tool_event


def call(tool_use_id, command):
    return {"type": "tool", "tool": "bash", "input": {"command": command}, "toolUseId": tool_use_id}


def result(tool_use_id):
    return {"type": "tool_result", "toolUseId": tool_use_id, "data": "ok"}


class ToolTimelineTest(unittest.TestCase):
    def track(self, *events):
        timeline, meta = [], {}
        for event in events:
            _track_tool_event(timeline, meta, dict(event))
        return [(e["type"], e["toolUseId"], e.get("input")) for e in timeline]

    def test_repeated_tool_keeps_every_input(self):
        timeline = self.track(call("a", "ls"), call("b", "pwd"), result("a"), result("b"))
        self.assertEqual(
            [(i, inp) for kind, i, inp in timeline if kind == "tool"],
            [("a", {"command": "ls"}), ("b", {"command": "pwd"})],
        )

    def test_streamed_input_updates_one_row(self):
        timeline = self.track(call("a", "l"), call("a", "ls"))
        self.assertEqual(timeline, [("tool", "a", {"command": "ls"})])


if __name__ == "__main__":
    unittest.main()
