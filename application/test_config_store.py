import json
import os
import tempfile
import unittest
from unittest import mock

import utils


class ConfigStoreTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "config.json")
        for patcher in (
            mock.patch.object(utils, "config_path", self.path),
            mock.patch.object(utils, "_last_good_config", {}),
            mock.patch.object(utils, "_default_config", lambda: {"region": "us-west-2"}),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)
        self.addCleanup(self.dir.cleanup)

    def write(self, text):
        with open(self.path, "w", encoding="utf-8") as f:
            f.write(text)

    def read(self, path=None):
        with open(path or self.path, encoding="utf-8") as f:
            return f.read()

    def test_missing_file_is_created(self):
        self.assertEqual(utils.load_config(), {"region": "us-west-2"})
        self.assertEqual(json.loads(self.read()), {"region": "us-west-2"})

    def test_broken_file_is_kept_and_backed_up(self):
        self.write('{"knowledge_base_id": "abc",')
        self.assertEqual(utils.load_config(), {"region": "us-west-2"})
        self.assertEqual(self.read(), '{"knowledge_base_id": "abc",')
        self.assertEqual(self.read(self.path + ".corrupt"), '{"knowledge_base_id": "abc",')

    def test_empty_file_uses_last_good_values(self):
        utils.save_config({"region": "us-east-1", "memory_id": "m1"})
        self.write("")
        self.assertEqual(utils.load_config(), {"region": "us-east-1", "memory_id": "m1"})

    def test_failed_save_leaves_old_file(self):
        utils.save_config({"region": "us-east-1"})
        with self.assertRaises(TypeError):
            utils.save_config({"region": object()})
        self.assertEqual(json.loads(self.read()), {"region": "us-east-1"})
        self.assertEqual(os.listdir(self.dir.name), ["config.json"])


if __name__ == "__main__":
    unittest.main()
