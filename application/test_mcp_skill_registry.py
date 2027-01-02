import unittest
from unittest import mock

import mcp_skills
import skill


def entry(server, name):
    return {
        "name": name,
        "description": f"{name} description",
        "server": server,
        "origin": f"mcp:{server}",
        "path": f"mcp://{server}/{name}",
        "uri": f"skill://{name}/SKILL.md",
        "connection": {},
        "frontmatter": {"name": name},
        "resources": [],
    }


class McpSkillRegistryTest(unittest.TestCase):
    def setUp(self):
        patcher = mock.patch.dict(skill.skill_managers, {}, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)

    def names(self, selected, mcp_names):
        return {s["name"] for s in skill.get_skill_info(selected, mcp_names)}

    def test_mcp_skills_are_listed_without_being_selected(self):
        names = skill.register_mcp_skills([entry("last30days", "mylast30days")])
        self.assertEqual(self.names(["docx"], names), {"docx", "mylast30days"})

    def test_deselected_server_skills_are_removed(self):
        skill.register_mcp_skills([entry("last30days", "mylast30days")])
        names = skill.register_mcp_skills([])
        self.assertEqual(self.names(["docx"], names), {"docx"})

    def test_local_skill_is_not_overwritten(self):
        names = skill.register_mcp_skills([entry("remote", "docx")])
        self.assertEqual(names, ["remote:docx"])
        self.assertEqual(skill.skill_managers["base"].registry["docx"].origin, "local")

    def test_body_is_loaded_once_on_demand(self):
        skill.register_mcp_skills([entry("last30days", "mylast30days")])
        with mock.patch.object(
            mcp_skills, "load_verified_skill_md_sync", return_value="BODY"
        ) as load:
            manager = skill.skill_managers["base"]
            load.assert_not_called()
            for _ in range(2):
                self.assertIn("BODY", manager.get_skill_instructions("mylast30days"))
        load.assert_called_once()


if __name__ == "__main__":
    unittest.main()
