import unittest
from pathlib import Path
from a2xbus_host_console import load_config, commands
from a2xbus_radio import REPLAY_PORT


class Rc1Ports(unittest.TestCase):
    def test_profile(self):
        c = load_config(Path(__file__).with_name("rack-example.json"))
        self.assertEqual(REPLAY_PORT, 48727)
        self.assertEqual([c[k] for k in ("port", "control_port", "capture_port", "publish_port")],
                         [48722, 48723, 48724, 48725])
        commands(c)
        for port in (48721, 48724, 48726, REPLAY_PORT):
            with self.subTest(port=port), self.assertRaises(ValueError):
                commands(dict(c, publish_port=port))
