"""Acceptance test 10: what a host can and cannot do, through the web server like a browser."""

import unittest

from prepare_ui import HOST_PASSWORD, add_host_login
from router import SECRET, RouterTest, rpc, ssh, ubus, web_login

OK = 0
PERMISSION_DENIED = 6
ACCESS_DENIED = -32002


class Roles(RouterTest):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        add_host_login()
        cls.host = web_login("host", HOST_PASSWORD)

    def setUp(self):
        self.assertEqual(self.settings(), {"ok": True})
        for guest in ubus("list_guests")["guests"]:
            ubus("remove_guest", name=guest["name"])

    def call(self, method, target="luci.peaphole", **params):
        return rpc(self.host, target, method, params)

    def test_host_methods(self):
        end = self.in_days(1)
        status, data = self.call("add_guest", name="exampleguest", expires=end, note="")
        self.assertEqual(status, OK)
        card = data["card"]
        self.assertEqual(self.call("get_card", name="exampleguest"), (OK, {"card": card}))
        self.assertEqual(self.call("extend_guest", name="exampleguest", expires=end + 60), (OK, {"ok": True}))
        listed = self.call("list_guests")[1]["guests"][0]
        self.assertEqual((listed["expires"], listed["online"], listed["last_seen"]), (end + 60, 0, 0))
        self.assertEqual(self.call("get_status")[1]["running"], True)
        status, result = self.call("remove_guest", name="exampleguest")
        self.assertEqual(status, OK)
        # Nothing about devices and access points
        self.assertEqual({**result, "until": 0}, {"ok": True, "still_online": 0, "until": 0})

    def test_10_no_administrator_methods(self):
        before = ssh("sha256sum /etc/config/*")
        self.assertEqual(self.call("get_settings")[0], ACCESS_DENIED)
        self.assertEqual(self.call("get_connections", name="exampleguest")[0], ACCESS_DENIED)
        self.assertEqual(self.call("set_settings", settings={"enabled": False})[0], ACCESS_DENIED)
        for config in ["peaphole", "peaphole_guests", "rpcd", "network", "wireless", "system"]:
            with self.subTest(config=config):
                self.assertEqual(self.call("get", "uci", config=config), (PERMISSION_DENIED, None))
        for target, method, params in [
            ("uci", "set", {"config": "peaphole", "section": "main", "values": {"enabled": "0"}}),
            ("uci", "set", {"config": "luci", "section": "main", "values": {"lang": "en"}}),
            ("uci", "commit", {"config": "peaphole"}),
            ("uci", "configs", {}),
            ("file", "read", {"path": "/etc/config/peaphole_guests"}),
            ("file", "list", {"path": "/etc"}),
            ("file", "exec", {"command": "/bin/ls"}),
            ("service", "list", {}),
            ("system", "board", {}),
            ("session", "list", {}),
        ]:
            with self.subTest(target=target, method=method):
                self.assertEqual(self.call(method, target, **params), (ACCESS_DENIED, None))
        self.assertEqual(ssh("sha256sum /etc/config/*"), before)
        self.assertNotIn(SECRET, str(self.call("get", "uci", config="luci")))

    def test_without_login(self):
        for method in ["list_guests", "get_status", "get_settings", "get_connections"]:
            self.assertEqual(rpc("0" * 32, "luci.peaphole", method, {})[0], ACCESS_DENIED)

    def test_read_only_host(self):
        ssh("uci -q del_list rpcd.peaphole_host.write=luci-app-peaphole-guests; uci commit rpcd; /etc/init.d/rpcd reload; sleep 1; ubus -t 30 wait_for luci.peaphole")
        try:
            session = web_login("host", HOST_PASSWORD)
            self.assertEqual(rpc(session, "luci.peaphole", "list_guests", {})[0], OK)
            for method in ["get_card", "remove_guest"]:
                self.assertEqual(rpc(session, "luci.peaphole", method, {"name": "exampleguest"})[0], ACCESS_DENIED)
        finally:
            add_host_login()
            type(self).host = web_login("host", HOST_PASSWORD)


if __name__ == "__main__":
    unittest.main()
