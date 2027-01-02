import json
import threading

import utils


def test_parallel_saves_keep_both_changes(tmp_path, monkeypatch):
    path = tmp_path / "favorite_tools.json"
    monkeypatch.setattr(utils, "favorite_tools_path", str(path))
    servers = [f"server-{i}" for i in range(8)]
    for _ in range(100):
        utils.save_favorite_tools(skills=["docx"], mcp_servers=[])
        threads = [
            threading.Thread(target=utils.save_favorite_tools, kwargs={"skills": ["docx", "pptx"]}),
            threading.Thread(target=utils.save_favorite_tools, kwargs={"mcp_servers": servers}),
        ]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        assert json.loads(path.read_text()) == {"MCP": servers, "SKILL": ["docx", "pptx"]}
    assert list(tmp_path.iterdir()) == [path]
