import unittest
from types import SimpleNamespace

import chat


def tool(ui):
    return SimpleNamespace(metadata={"mcp": {"tool": {"_meta": {"ui": ui}}}})


class AppOnlyToolTest(unittest.TestCase):
    def test_viewer_only_tool_is_hidden(self):
        self.assertTrue(chat._is_app_only_tool(tool({"visibility": ["app"]})))

    def test_model_tools_are_kept(self):
        self.assertFalse(chat._is_app_only_tool(tool({"resourceUri": "ui://x"})))
        self.assertFalse(chat._is_app_only_tool(tool({"visibility": ["model", "app"]})))
        self.assertFalse(chat._is_app_only_tool(SimpleNamespace(metadata=None)))


if __name__ == "__main__":
    unittest.main()
