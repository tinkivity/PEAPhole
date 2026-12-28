"""Who is connected: logins, and reports as an access point sends them."""

import json
import time
import unittest
from concurrent.futures import ThreadPoolExecutor

from router import ACCESS_POINT_OFF, HERE, SECRET, START, STOP, UPDATE, login, report, ssh, ubus
from test_backend import Backend

DEVICE = "b2:db:78:11:fe:76"
OLD_DEVICE = "02:00:00:00:00:01"


def guest(name="exampleguest"):
    return next(guest for guest in ubus("list_guests")["guests"] if guest["name"] == name)


def connections(name="exampleguest"):
    return ubus("get_connections", name=name)["connections"]


class Connections(Backend):
    def setUp(self):
        ssh("rm -f /var/run/peaphole/events /var/run/peaphole/sessions.json /tmp/dhcp.leases")
        super().setUp()
        self.card = self.add("exampleguest")

    def log_in(self, card=None, password=None):
        card = card or self.card
        return login(self.certs, card["name"], password or card["password"])

    def test_a_connection(self):
        self.assertEqual((guest()["online"], guest()["last_seen"]), (0, 0))
        self.assertFalse(ubus("list_guests")["reports"])
        # The access point gets the real name and the class to repeat them. The device used "anonymous"
        done = self.log_in()
        self.assertEqual(done.user, "exampleguest")
        self.assertEqual(done.interval, 300)
        self.assertEqual([c["kind"] for c in connections()], ["login"])
        self.assertEqual(guest()["online"], 0)
        self.assertAlmostEqual(guest()["last_seen"], time.time(), delta=10)

        same = {"user": done.user, "guest_class": done.guest_class, "device": "02-00-00-00-00-01"}
        self.assertTrue(report(START, **same))
        self.assertTrue(ubus("list_guests")["reports"])
        self.assertEqual(guest()["online"], 1)
        self.assertTrue(report(UPDATE, seconds=1, received=1000, sent=4_000_000_000, **same))
        ssh(f"echo '1 {OLD_DEVICE} 192.168.1.100 Example-iPhone *' > /tmp/dhcp.leases")
        found = connections()
        self.assertEqual(len(found), 1, found)
        self.assertEqual({key: found[0][key] for key in found[0] if key != "start"}, {
            "kind": "session", "end": 0, "device": OLD_DEVICE, "device_name": "Example-iPhone", "ap": HERE, "ap_name": "", "router": False,
            "network": "Example Guest", "downloaded": "4000000000", "uploaded": "1000", "reason": "", "count": 1})

        self.assertTrue(report(STOP, seconds=2, **same))
        self.assertEqual(guest()["online"], 0)
        self.assertGreater(connections()[0]["end"], 0)
        # It survives a restart of the server
        ssh("/etc/init.d/peaphole restart")
        self.assertEqual(len(connections()), 1)
        modes = ssh("cd /var/run/peaphole; ls -l sessions.json").split()
        self.assertEqual(modes[0], "-rw-------")

    def test_access_point_restarts(self):
        report(START, user="exampleguest")
        self.assertEqual(guest()["online"], 1)
        self.assertTrue(report(ACCESS_POINT_OFF, session=None, device=None))
        self.assertEqual(guest()["online"], 0)

    def test_refused_logins(self):
        for _ in range(2):
            self.assertRejected(self.log_in(password="wrong-password-0123"))
        self.assertRejected(login(self.certs, "nobody", "wrong-password-0123"))
        found = connections()
        self.assertEqual([(c["kind"], c["reason"], c["count"]) for c in found], [("refused", "password", 2)])
        self.assertEqual(guest()["last_seen"], 0)
        self.assertTrue(ubus("extend_guest", name="exampleguest", expires=int(time.time()) + 2)["ok"])
        time.sleep(3)
        self.assertRejected(self.log_in())
        self.assertEqual(connections()[0]["reason"], "expired")
        self.assertNotIn("nobody", ssh("cat /var/run/peaphole/sessions.json"))

    def test_hostile_reports(self):
        now = int(time.time())
        name = "exampleguest"
        line = f"{now}\tStart\t\t{name.encode().hex()}\t{DEVICE.encode().hex()}\t\t{HERE}\t01\t\t\t\t\t\t\t"
        for text in [f"x\n{line}\n", f"x\r\n{line}", f"{name}\n", f"{name}\t", "%{User-Name}", "${run_dir}", "\"'\\", "\0", "ä" * 100]:
            with self.subTest(text=text):
                for field in ["user", "device", "radio", "session"]:
                    self.assertTrue(report(START, **{"user": "nobody", field: text}), field)
        self.assertEqual(connections(), [])
        # In the name of a guest, only the texts can be strange
        report(START, user=name, device="<b>x</b>\n", radio="02-00-00-00-00-00:<i>y</i>\t\\")
        self.assertEqual([(c["device"], c["network"]) for c in connections()], [("<b>x</b>?", "<i>y</i>?\\")])

    def test_hostile_names_at_login(self):
        now = int(time.time())
        name = "exampleguest".encode().hex()
        for text in [f"x\n{now}\tAccess-Accept\t\t{name}\t\t\t\t\t\t\t\t\t\t\t\nx", "exampleguest\n", "%{User-Name}"]:
            with self.subTest(text=text):
                self.assertRejected(login(self.certs, text, "wrong-password-0123"))
        self.assertEqual(connections(), [])

    def test_wrong_secret(self):
        self.assertFalse(report(START, user="exampleguest", secret="Another-Secret-0123456", tries=1))
        self.assertEqual(guest()["online"], 0)
        self.assertFalse(ubus("list_guests")["reports"])

    def test_a_new_guest_with_the_same_name(self):
        done = self.log_in()
        old = {"user": done.user, "guest_class": done.guest_class}
        report(START, **old)
        self.assertEqual(guest()["online"], 1)
        self.assertTrue(ubus("remove_guest", name="exampleguest")["ok"])
        self.assertError(ubus("get_connections", name="exampleguest"), "not_found")
        self.card = self.add("exampleguest")
        # The device of the earlier guest is still connected
        self.assertTrue(report(UPDATE, seconds=9, **old))
        self.assertEqual(connections(), [])
        self.assertEqual(guest()["online"], 0)
        self.assertNotEqual(self.log_in().guest_class, done.guest_class)

    def test_nothing_is_lost_during_changes(self):
        """Access points repeat a report without an answer, for example while the server restarts"""
        numbers = range(90)

        def send(number):
            return report(STOP, user="exampleguest", session=f"S{number}", device=f"{number:012x}", seconds=5, tries=8)

        def change(number):
            self.add(f"guest{number}")
            return len(ubus("list_guests")["guests"])

        with ThreadPoolExecutor(8) as pool:
            changes = [pool.submit(change, number) for number in range(3)]
            confirmed = list(pool.map(send, numbers))
            for task in changes:
                task.result()
        self.assertTrue(all(confirmed))
        ssh("/usr/libexec/peaphole collect")
        self.assertEqual({c["device"].replace(":", "") for c in connections()}, {f"{number:012x}" for number in numbers})

    def test_collector(self):
        """The file of the server is emptied, also if nobody looks at the page"""
        service = json.loads(ssh("ubus call service list '{\"name\":\"peaphole\"}'"))["peaphole"]["instances"]
        self.assertTrue(service["collector"]["running"])
        self.assertIn("-ge 300 ]", " ".join(service["collector"]["command"]))
        report(START, user="exampleguest")
        ssh("[ -s /var/run/peaphole/events ] && /usr/libexec/peaphole collect && [ ! -e /var/run/peaphole/events ]")
        self.assertEqual(guest()["online"], 1)
        self.assertEqual(self.settings(enabled=False), {"ok": True})
        self.assertNotIn("peaphole collect", ssh("ps w"))
        self.assertEqual(guest()["online"], 1)

    def test_no_passwords(self):
        self.log_in()
        self.log_in(password="wrong-password-0123")
        text = ssh("cat /var/run/peaphole/events")
        self.assertIn("exampleguest".encode().hex(), text)
        for secret in [self.card["password"], "wrong-password-0123", SECRET]:
            self.assertNotIn(secret, text)
            self.assertNotIn(secret.encode().hex(), text)


if __name__ == "__main__":
    unittest.main()
