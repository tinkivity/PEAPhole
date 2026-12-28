"""Unit tests, and acceptance tests 9, 11, 12 and 13: the ubus methods."""

import json
import textwrap
import time
import unittest
from concurrent.futures import ThreadPoolExecutor

from router import HERE, ROOT, SECRET, SERVER, RouterTest, login, ssh, ubus, write_file

FILES = "/etc/config/peaphole /etc/config/peaphole_guests /var/run/peaphole/active/accounts /var/run/peaphole/active/radiusd.conf"


def snapshot():
    return ssh(f"sha256sum {FILES}; ubus call service list '{{\"name\":\"peaphole\"}}' | grep pid")


def guest_names():
    return sorted(guest["name"] for guest in ubus("list_guests")["guests"])


class Backend(RouterTest):
    """Base class: switched on, and no guests, before every test."""

    def setUp(self):
        ssh("/etc/init.d/peaphole stop; : > /etc/config/peaphole_guests")
        self.assertEqual(self.settings(), {"ok": True})

    def add(self, name, days=1, **more):
        result = ubus("add_guest", name=name, expires=self.in_days(days), **more)
        self.assertNotIn("error", result)
        return result["card"]


class Guests(Backend):
    """Adding, changing and removing guests, and what may be seen"""

    def test_unit(self):
        with open(f"{ROOT}/tests/unit.uc", encoding="utf-8") as file:
            write_file("/tmp/unit.uc", file.read())
        self.assertIn("All unit checks passed", ssh("ucode /tmp/unit.uc"))

    def test_card(self):
        card = self.add("exampleguest", note="Example")
        self.assertEqual(card["ssid"], "Example Guest")
        self.assertEqual(card["cert_name"], "radius.example.org")
        self.assertEqual(card["cert_fingerprint"], self.certs.fingerprint("server"))
        self.assertEqual(ubus("get_card", name="exampleguest"), {"card": card})
        self.assertAccepted(login(self.certs, card["name"], card["password"]), timeout=8 * 3600)
        listed = ubus("list_guests")["guests"]
        self.assertEqual(listed, [{"name": "exampleguest", "note": "Example", "expires": card["expires"],
                                   "online": 0, "last_seen": listed[0]["last_seen"]}])

    def test_9_bad_names(self):
        self.add("exampleguest")
        before = snapshot()
        for name in ["DEFAULT", "$INCLUDE x", "a\"b", "a'b", "a\nb", "abc\nDEFAULT", "abc\n", "<b>x</b>", "", "x" * 33, "ä"]:
            with self.subTest(name=name):
                self.assertError(ubus("add_guest", name=name, expires=self.in_days(1)), "invalid_name")
                self.assertError(ubus("extend_guest", name=name, expires=self.in_days(1)), "invalid_name")
                self.assertError(ubus("remove_guest", name=name), "invalid_name")
                self.assertError(ubus("get_card", name=name), "invalid_name")
        self.assertError(ubus("add_guest", expires=self.in_days(1)), "invalid_name")
        self.assertError(ubus("add_guest", name="exampleguest", expires=self.in_days(1)), "exists")
        self.assertError(ubus("add_guest", name="late", expires=self.in_days(92)), "invalid_expires")
        self.assertError(ubus("add_guest", name="past", expires=self.in_days(-1)), "invalid_expires")
        self.assertError(ubus("add_guest", name="none"), "invalid_expires")
        self.assertError(ubus("add_guest", name="note", expires=self.in_days(1), note="a\nb"), "invalid_note")
        self.assertError(ubus("extend_guest", name="nobody", expires=self.in_days(1)), "not_found")
        self.assertError(ubus("remove_guest", name="nobody"), "not_found")
        self.assertError(ubus("get_card", name="nobody"), "not_found")
        self.assertEqual(snapshot(), before)

    def test_extend(self):
        card = self.add("exampleguest", days=1, note="Example")
        end = int(time.time()) + 1800
        self.assertTrue(ubus("extend_guest", name="exampleguest", expires=end)["ok"])
        self.assertEqual(ubus("get_card", name="exampleguest")["card"], {**card, "expires": end})
        self.assertAccepted(login(self.certs, card["name"], card["password"]), timeout=1800)

    def test_12_changes_at_the_same_time(self):
        names = [f"guest{number}" for number in range(4)]
        with ThreadPoolExecutor() as pool:
            task = pool.submit(ssh, "for i in 1 2 3; do /usr/libexec/peaphole maintain; done")
            cards = list(pool.map(self.add, names))
            task.result()
        self.assertEqual(guest_names(), names)
        for card in cards:
            self.assertAccepted(login(self.certs, card["name"], card["password"]))

    def test_12_many_writers(self):
        """Processes that start in the same moment. Without the lock, some guests are lost"""
        names = [f"guest{number}" for number in range(6)]
        code = f"import * as api from 'peaphole.api'; exit(api.add_guest(ARGV[0], {self.in_days(1)}, '').card ? 0 : 1);"
        write_file("/tmp/add.uc", code)
        ssh(f"for name in {' '.join(names)}; do ucode /tmp/add.uc $name & done; wait")
        self.assertEqual(guest_names(), names)
        accounts = ssh("cat /var/run/peaphole/active/accounts")
        for name in names:
            self.assertIn(f"\n{name} ", accounts)

    def test_remove_the_first_of_three(self):
        """UCI then gives new names to the other sections"""
        for name in ["a", "b", "c"]:
            self.add(name)
        self.assertTrue(ubus("remove_guest", name="a")["ok"])
        self.assertEqual(guest_names(), ["b", "c"])

    def test_the_same_name_twice(self):
        """Only after a change by hand. Removing the guest must not make the other entry valid"""
        self.add("exampleguest")
        ssh("""cat >> /etc/config/peaphole_guests; /etc/init.d/peaphole reload""", textwrap.dedent(f"""
            config guest
            	option name 'exampleguest'
            	option password 'acid-acorn-acre'
            	option expires '{self.in_days(1)}'
            """))
        self.assertTrue(ubus("remove_guest", name="exampleguest")["ok"])
        ssh("/etc/init.d/peaphole reload")
        self.assertEqual(guest_names(), [])
        self.assertRejected(login(self.certs, "exampleguest", "acid-acorn-acre"))

    def test_13_no_secrets_in_logs(self):
        card = self.add("exampleguest")
        ssh("(while [ ! -e /tmp/stop ]; do cat /proc/[0-9]*/cmdline 2>/dev/null | tr '\\0' ' '; done) > /tmp/ps.log 2>&1 &")
        login(self.certs, card["name"], card["password"])
        login(self.certs, card["name"], "wrong-password-0123")
        ubus("extend_guest", name="exampleguest", expires=self.in_days(3))
        self.settings(key="/etc/peaphole/renewed.key")
        self.settings(session_hours=4)
        ssh("touch /tmp/stop; sleep 1; rm /tmp/stop")
        found = ssh(f"logread > /tmp/logread; grep -rlsF -e {card['password']} -e wrong-password-0123 "
                    f"/tmp/logread /tmp/ps.log /var/log /var/run/peaphole/state.json", check=False)
        self.assertEqual(found.split(), [])
        self.assertNotIn(SECRET, ssh("logread"))
        self.assertIn("Login OK", ssh("logread"))

    def test_secrets_and_modes(self):
        self.add("exampleguest")
        for method in ["get_settings", "list_guests", "get_status"]:
            text = json.dumps(ubus(method))
            self.assertNotIn(SECRET, text)
            self.assertNotIn("password", text)
        modes = ssh(f"cd /var/run/peaphole; ls -ldL . active uci {FILES} state.json").splitlines()
        for line in modes:
            self.assertRegex(line, r"^(drwx------|-rw-------)", line)


class Failures(Backend):
    """Changes that fail leave everything as it was"""

    def test_11_broken_settings(self):
        card = self.add("exampleguest")
        before = snapshot()
        for changes, code, field in [
            ({"cert": "/etc/peaphole/missing.pem"}, "cert_invalid", "cert"),
            # Reading it would never end
            ({"cert": "/dev/zero"}, "cert_invalid", "cert"),
            ({"key": "/dev/zero"}, "cert_invalid", "key"),
            ({"ca": "/etc/peaphole"}, "cert_invalid", "ca"),
            ({"cert": "/etc/peaphole/server.key"}, "cert_invalid", "cert"),
            ({"key": "/etc/peaphole/renewed.key"}, "check_failed", None),
            ({"ca": "/etc/peaphole/other-ca.pem"}, "cert_invalid", "ca"),
            ({"ssid": "x" * 33}, "invalid_settings", "ssid"),
            ({"secret": "short"}, "invalid_settings", "secret"),
            ({"aps": []}, "invalid_settings", "aps"),
        ]:
            with self.subTest(changes=changes):
                result = self.settings(**changes)
                self.assertError(result, code)
                self.assertEqual(result.get("field"), field)
                self.assertTrue(result["message"])
                self.assertEqual(snapshot(), before)
        # Passes FreeRADIUS's own check, and fails only at the start
        for changes in [{"listen_addr": "192.0.2.99"}, {"listen_port": 1812}, {"listen_addr": "192.0.2.99", "listen_port": 1900}]:
            with self.subTest(changes=changes):
                self.assertError(self.settings(**changes), "start_failed")
                self.assertEqual(ssh(f"sha256sum {FILES}"), before[:before.index('\t\t\t\t"pid"')])
                self.assertTrue(ubus("get_status")["running"])
                self.assertTrue(ubus("get_status")["check"])
        self.assertAccepted(login(self.certs, card["name"], card["password"]))

    def test_failed_save(self):
        card = self.add("exampleguest")
        before = ssh(f"sha256sum {FILES}")
        # UCI cannot create its temporary file while the directory is a read-only mount
        ssh("mount --bind /etc/config /etc/config && mount -o remount,ro,bind /etc/config")
        try:
            result = ubus("remove_guest", name="exampleguest")
        finally:
            ssh("umount /etc/config")
        self.assertError(result, "save_failed")
        self.assertEqual(ssh(f"sha256sum {FILES}"), before)
        self.assertAccepted(login(self.certs, card["name"], card["password"]))
        # The failed change must not take effect later
        self.assertEqual(guest_names(), ["exampleguest"])
        self.add("another")
        self.assertEqual(guest_names(), ["another", "exampleguest"])

    def test_full_storage(self):
        """UCI reports success then, but leaves an empty file"""
        for name in ["exampleguest", "another"]:
            self.add(name)
        before = ssh(f"sha256sum {FILES}")
        ssh("""mkdir /tmp/full; mount -t tmpfs -o size=128k tmpfs /tmp/full; cp -p /etc/config/* /tmp/full/
            mount --bind /tmp/full /etc/config; dd if=/dev/zero of=/etc/config/.fill bs=1k 2>/dev/null || true""")
        try:
            self.assertError(ubus("add_guest", name="third", expires=self.in_days(1), note="x" * 800), "save_failed")
            self.assertError(ubus("remove_guest", name="another"), "save_failed")
            self.assertError(self.settings(session_hours=4), "save_failed")
            self.assertEqual(ssh(f"sha256sum {FILES}"), before)
            self.assertEqual(ssh("ls -A /etc/config | grep new || true"), "")
        finally:
            ssh("umount /etc/config; umount /tmp/full; rmdir /tmp/full")
        self.assertEqual(guest_names(), ["another", "exampleguest"])

    def test_error_in_a_file(self):
        """An unfinished line must not look like an empty file, which would lock out everybody"""
        card = self.add("exampleguest")
        for config in ["peaphole_guests", "peaphole"]:
            with self.subTest(config=config):
                ssh(f"cp -p /etc/config/{config} /tmp/saved; echo \"config guest 'x\" >> /etc/config/{config}; ! /etc/init.d/peaphole reload")
                try:
                    self.assertAccepted(login(self.certs, card["name"], card["password"]))
                    self.assertEqual(ubus("list_guests")["error"], "internal")
                    self.assertEqual(ubus("add_guest", name="another", expires=self.in_days(1))["error"], "internal")
                    problem = ubus("get_problems")["problems"][0]
                    self.assertEqual(problem["kind"], "config")
                    self.assertIn(f"/etc/config/{config}", problem["message"])
                finally:
                    ssh(f"cp -p /tmp/saved /etc/config/{config}; /etc/init.d/peaphole reload")
                self.assertEqual(ubus("get_problems"), {"problems": []})
                self.assertEqual(guest_names(), ["exampleguest"])

    def test_change_guests_while_the_certificate_is_broken(self):
        card = self.add("exampleguest")
        self.add("another")
        ssh("cp /etc/peaphole/renewed.key /etc/peaphole/server.key")
        try:
            self.assertTrue(ubus("remove_guest", name="exampleguest")["ok"])
            self.assertRejected(login(self.certs, card["name"], card["password"]))
            self.assertEqual(self.add("third")["cert_name"], "radius.example.org")
            # The administrator sees the reason, and hosts do not
            ssh("! /etc/init.d/peaphole reload")
            self.assertEqual(ubus("get_problems")["problems"][0]["kind"], "config")
            self.assertNotIn("message", ubus("get_status"))
        finally:
            self.certs.install()
        ssh("/etc/init.d/peaphole reload")

    def test_missing_settings_file(self):
        ssh("rm /etc/config/peaphole; /etc/init.d/peaphole reload")
        self.assertFalse(ubus("get_status")["enabled"])
        self.assertEqual(self.settings(), {"ok": True})
        self.assertTrue(ubus("get_status")["running"])

    def test_change_while_the_server_restarts(self):
        for _ in range(3):
            # procd starts it again after five seconds
            started = time.time()
            found = ssh("kill -9 $(ubus call service list '{\"name\":\"peaphole\"}' | jsonfilter -e '@.peaphole.instances.guests.pid'); "
                        "sleep 1; /etc/init.d/peaphole running || echo stopped; /etc/init.d/peaphole reload")
            self.assertEqual(found.strip(), "stopped")
            self.assertLess(time.time() - started, 9)
            self.assertTrue(ubus("get_status")["running"])


class Service(Backend):
    """Settings, and the server as a service"""

    def test_access_points(self):
        stored = ubus("get_settings")["settings"]
        self.assertNotIn("secret", stored)
        self.assertEqual(ubus("get_secret"), {"secret": SECRET})
        ap = stored["aps"][0]
        self.assertEqual({**ap, "id": ""}, {"id": "", "name": "", "address": HERE, "own_secret": False})
        # Without a new secret, the stored one stays
        aps = [{"id": ap["id"], "name": "Office", "address": HERE}, {"name": "", "address": "192.0.2.0/24"}]
        self.assertEqual(self.settings(secret=None, aps=aps), {"ok": True})
        card = self.add("exampleguest")
        self.assertAccepted(login(self.certs, card["name"], card["password"]))
        self.assertEqual([ap["name"] for ap in ubus("get_settings")["settings"]["aps"]], ["Office", ""])
        self.assertEqual({c["ap_name"] for c in ubus("get_connections", name="exampleguest")["connections"]}, {"Office"})
        # A new one is for all of them
        self.assertEqual(self.settings(secret="Another-Secret-0123456789", aps=aps[:1]), {"ok": True})
        self.assertFalse(login(self.certs, card["name"], card["password"]).accepted)
        self.assertAccepted(login(self.certs, card["name"], card["password"], secret="Another-Secret-0123456789"))
        # Only this router
        self.assertEqual(self.settings(router_is_ap=True, aps=[]), {"ok": True})
        self.assertIn(f"ipv4addr = {SERVER}\n", ssh("cat /var/run/peaphole/active/radiusd.conf"))
        for on in [True, False]:
            answer = self.settings(router_is_ap=on, aps=[{"address": SERVER}])
            self.assertEqual((answer["error"], answer["field"], answer["reason"]), ("invalid_settings", "aps", "is_router"))

    def test_settings_of_version_0_2(self):
        def store(*aps):
            sections = "".join(f"config ap 'ap_{i}'\n\toption address '{address}'\n\toption secret '{secret}'\n"
                               for i, (address, secret) in enumerate(aps))
            write_file("/etc/config/peaphole", f"""config peaphole 'main'
	option enabled '1'
	option ssid 'Example Guest'
	option listen_addr '{SERVER}'
	option cert '/etc/peaphole/server.pem'
	option key '/etc/peaphole/server.key'
	option ca '/etc/peaphole/ca.pem'
{sections}""")
            ssh("/etc/init.d/peaphole reload")
            self.assertTrue(ubus("get_status")["check"])
            found = ubus("get_settings")["settings"]
            return found["router_is_ap"], [(ap["address"], ap["own_secret"]) for ap in found["aps"]]

        other = "Another-Secret-0123456789"
        # The router itself becomes the switch
        self.assertEqual(store((SERVER, SECRET), (HERE, SECRET)), (True, [(HERE, False)]))
        card = self.add("exampleguest")
        self.assertAccepted(login(self.certs, card["name"], card["password"]))
        # Different secrets go on working, also after saving
        self.assertEqual(store((SERVER, other), (HERE, SECRET)), (True, [(HERE, True)]))
        self.assertAccepted(login(self.certs, card["name"], card["password"]))
        found = ubus("get_settings")["settings"]
        self.assertEqual(self.settings(secret=None, router_is_ap=True, aps=found["aps"]), {"ok": True})
        self.assertAccepted(login(self.certs, card["name"], card["password"]))
        self.assertNotIn(SECRET, json.dumps(ubus("get_settings")))
        # And can then use the shared one
        self.assertEqual(self.settings(secret=None, router_is_ap=True, aps=[{**found["aps"][0], "own_secret": False}]), {"ok": True})
        self.assertAccepted(login(self.certs, card["name"], card["password"], secret=other))
        self.assertNotIn(SECRET, ssh("cat /etc/config/peaphole"))

    def test_networks(self):
        self.addCleanup(ssh, "rm -f /etc/config/wireless")
        write_file("/etc/config/wireless", "".join(
            f"config wifi-iface\n\toption mode '{mode}'\n\toption ssid '{ssid}'\n\toption encryption '{encryption}'\n"
            for ssid, mode, encryption in [("Guests B", "ap", "wpa2"), ("Guests A", "ap", "wpa3-mixed"), ("Guests A", "ap", "wpa2+ccmp"),
                                           ("Home", "ap", "psk2"), ("Open", "ap", "none"), ("Uplink", "sta", "wpa2")]))
        found = ubus("get_settings")
        self.assertEqual((found["networks"], found["automatic"]), (["Guests A", "Guests B"], ""))

    def test_switch_off(self):
        card = self.add("exampleguest")
        self.assertEqual(self.settings(enabled=False), {"ok": True})
        self.assertFalse(ubus("get_status")["running"])
        self.assertNotIn(":1822 ", ssh("netstat -lnu"))
        self.assertError(ubus("add_guest", name="another", expires=self.in_days(1)), "disabled")
        self.assertEqual(ubus("get_card", name="exampleguest")["card"]["password"], card["password"])
        self.assertTrue(ubus("remove_guest", name="exampleguest")["ok"])
        self.assertEqual(guest_names(), [])
        self.assertEqual(self.settings(), {"ok": True})
        self.assertRejected(login(self.certs, card["name"], card["password"]))

    def test_daily_task(self):
        now = int(time.time())
        entries = "".join(f"config guest\n\toption name '{name}'\n\toption password 'acid-acorn-acre'\n\toption expires '{end}'\n\n"
                          for name, end in [("old", now - 31 * 86400), ("recent", now - 29 * 86400), ("valid", now + 86400)])
        write_file("/etc/config/peaphole_guests", entries)
        before = ssh("ubus call service list '{\"name\":\"peaphole\"}' | grep pid")
        ssh("/usr/libexec/peaphole maintain")
        self.assertEqual(guest_names(), ["recent", "valid"])
        self.assertAccepted(login(self.certs, "valid", "acid-acorn-acre"))
        # Nothing has changed: no restart
        between = ssh("ubus call service list '{\"name\":\"peaphole\"}' | grep pid")
        self.assertNotEqual(before, between)
        ssh("/usr/libexec/peaphole maintain")
        self.assertEqual(ssh("ubus call service list '{\"name\":\"peaphole\"}' | grep pid"), between)
        # A renewed certificate is taken over
        ssh("cd /etc/peaphole; cp renewed.pem server.pem; cp renewed.key server.key; /usr/libexec/peaphole maintain")
        self.assertEqual(ubus("get_status")["cert"]["fingerprint"], self.certs.fingerprint("renewed"))
        self.certs.install()

    def test_change_by_hand(self):
        ssh("uci set peaphole.main.session_hours=2; uci commit peaphole; /etc/init.d/peaphole reload")
        card = self.add("exampleguest")
        self.assertAccepted(login(self.certs, card["name"], card["password"]), timeout=7200)
        ssh("uci set peaphole.main.session_hours=abc; uci commit peaphole; ! /etc/init.d/peaphole reload")
        status = ubus("get_status")
        self.assertTrue(status["running"])
        self.assertFalse(status["check"])
        self.assertIn("session", ubus("get_problems")["problems"][0]["message"])
        ssh("uci set peaphole.main.session_hours=8; uci commit peaphole; /etc/init.d/peaphole reload")
        self.assertTrue(ubus("get_status")["check"])
        self.assertEqual(ubus("get_problems"), {"problems": []})

    def wait_for(self, message, test, seconds=20):
        end = time.time() + seconds
        while not test():
            self.assertLess(time.time(), end, message)
            time.sleep(0.5)

    def test_reload_config(self):
        """OpenWrt's usual way to apply changes by hand"""
        ssh("reload_config; sleep 2")
        for changes, wanted in [("listen_port=1899", ":1899 "), ("enabled=0", None), ("enabled=1", ":1899 "), ("listen_port=1822", ":1822 ")]:
            with self.subTest(changes=changes):
                ssh(f"uci set peaphole.main.{changes}; uci commit peaphole; reload_config")
                self.wait_for(changes, lambda: wanted in ssh("netstat -lnu") if wanted else not ubus("get_status")["running"])

    def test_stopped_by_hand(self):
        """The daily task and hosts do not start it again"""
        self.add("exampleguest")
        ssh("/etc/init.d/peaphole stop; /usr/libexec/peaphole maintain")
        self.assertFalse(ubus("get_status")["running"])
        self.assertError(ubus("add_guest", name="another", expires=self.in_days(1)), "stopped")
        self.assertTrue(ubus("remove_guest", name="exampleguest")["ok"])
        self.assertEqual(guest_names(), [])
        self.assertNotIn(":1822 ", ssh("netstat -lnu"))
        ssh("/etc/init.d/peaphole start")
        self.assertTrue(ubus("get_status")["running"])

    def test_addresses_in_another_notation(self):
        self.assertEqual(self.settings(aps=[{"address": "192.168.1.77/24"}, {"address": "2001:DB8:0::1"}]), {"ok": True})
        self.assertEqual([ap["address"] for ap in ubus("get_settings")["settings"]["aps"]], ["192.168.1.0/24", "2001:db8::1"])
        self.assertEqual(self.settings(aps=[{"address": "2001:DB8:0::1"}, {"address": "2001:db8::1"}])["reason"], "duplicate")
        self.assertEqual(self.settings(aps=[{"address": "0.0.0.0"}])["reason"], "any_address")

    def test_crontab_without_line_break(self):
        with open(f"{ROOT}/luci-app-peaphole/root/etc/uci-defaults/80_peaphole", encoding="utf-8") as file:
            write_file("/tmp/80_peaphole", file.read())
        found = ssh("""cp /etc/crontabs/root /tmp/crontab; printf '0 5 * * * /bin/true' > /etc/crontabs/root
            sh /tmp/80_peaphole; cat /etc/crontabs/root; cp /tmp/crontab /etc/crontabs/root""")
        self.assertEqual(found.splitlines(), ["0 5 * * * /bin/true", "17 4 * * * /usr/libexec/peaphole maintain"])

    def test_clock(self):
        script = "/etc/hotplug.d/ntp/80-peaphole"
        ssh("rm -f /var/state/dnsmasqsec")
        for event, clock in [("ACTION=stratum stratum=3", True), ("ACTION=unsync stratum=16", False),
                             ("ACTION=periodic stratum=2", True), ("ACTION=unsync", False), ("ACTION=step stratum=16", False)]:
            with self.subTest(event=event):
                ssh(f"{event} sh -c '. {script}'")
                self.assertEqual(ubus("get_status")["clock"], clock)

    def test_restart_after_crash(self):
        ssh("kill -9 $(ubus call service list '{\"name\":\"peaphole\"}' | jsonfilter -e '@.peaphole.instances.guests.pid')")
        time.sleep(7)
        self.assertTrue(ubus("get_status")["running"])


if __name__ == "__main__":
    unittest.main()
