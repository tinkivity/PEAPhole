"""Tests with an access point that this computer plays: disconnecting devices, and problems that the page shows."""

import hashlib
import hmac
import socket
import struct
import threading
import time
import unittest

from router import DISCONNECT_PORT, HERE, SECRET, START, RouterTest, login, report, ssh, ubus

DEVICE = "B2-DB-78-11-FE-76"
ACK, NAK = 41, 42


class AccessPoint(threading.Thread):
    """Receives Disconnect-Requests (RFC 5176) and answers them. Independent of the code in the package."""

    def __init__(self, answer, secret=SECRET, skip=0):
        super().__init__(daemon=True)
        self.answer, self.secret, self.skip = answer, secret.encode(), skip
        self.requests = []
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.bind(("127.0.0.1", DISCONNECT_PORT))
        self.udp.settimeout(0.1)
        self.done = False

    def __enter__(self):
        self.start()
        return self

    def __exit__(self, *_):
        self.done = True
        self.join()
        self.udp.close()

    def run(self):
        while not self.done:
            try:
                packet, sender = self.udp.recvfrom(4096)
            except TimeoutError:
                continue
            self.requests.append(self.read(packet))
            if len(self.requests) <= self.skip or not self.answer:
                continue
            code, cause = self.answer
            attributes = struct.pack("!BBI", 101, 6, cause) if cause else b""
            head = struct.pack("!BBH", code, packet[1], 20 + len(attributes))
            check = hashlib.md5(head + packet[4:20] + attributes + self.secret).digest()
            self.udp.sendto(head + check + attributes, sender)

    def read(self, packet):
        code, _, length = struct.unpack("!BBH", packet[:4])
        assert length == len(packet)
        good = hashlib.md5(packet[:4] + bytes(16) + packet[20:] + SECRET.encode()).digest() == packet[4:20]
        found, position, unsigned = {}, 20, packet[:4] + bytes(16) + packet[20:]
        while position < length:
            number, size = packet[position], packet[position + 1]
            found[number] = packet[position + 2:position + size]
            if number == 80:
                unsigned = unsigned[:position + 2] + bytes(16) + unsigned[position + 18:]
            position += size
        genuine = found[80] == hmac.new(SECRET.encode(), unsigned, "md5").digest()
        return {"code": code, "genuine": good and genuine, "device": found[31].decode(), "session": found.get(44, b"").decode(),
                "age": abs(struct.unpack("!I", found[55])[0] - time.time())}


class AccessPoints(RouterTest):
    def setUp(self):
        ssh("/etc/init.d/peaphole stop; : > /etc/config/peaphole_guests")
        self.assertEqual(self.settings(disconnect_port=DISCONNECT_PORT, aps=[{"name": "Office", "address": HERE}]), {"ok": True})
        self.card = ubus("add_guest", name="exampleguest", expires=self.in_days(3), note="")["card"]

    def remove(self):
        started = time.time()
        result = ubus("remove_guest", name="exampleguest")
        self.assertLess(time.time() - started, 7)
        self.assertTrue(result["ok"], result)
        self.assertEqual(ubus("list_guests")["guests"], [])
        return result

    def test_disconnect(self):
        self.assertTrue(report(START, user="exampleguest", device=DEVICE, session="S1"))
        self.assertTrue(report(START, user="exampleguest", device="02-00-00-00-00-02", session="S2"))
        with AccessPoint((ACK, None)) as ap:
            result = self.remove()
        self.assertEqual(result["still_online"], 0)
        self.assertEqual(sorted((r["code"], r["genuine"], r["device"], r["session"]) for r in ap.requests),
                         [(40, True, "02-00-00-00-00-02", "S2"), (40, True, DEVICE, "S1")])
        self.assertLess(max(r["age"] for r in ap.requests), 30)

    def test_answers(self):
        for name, options, left in [
            ("lost request", {"answer": (ACK, None), "skip": 1}, 0),
            ("not connected anymore", {"answer": (NAK, 503)}, 0),
            ("not allowed", {"answer": (NAK, 501)}, 1),
            ("wrong secret", {"answer": (ACK, None), "secret": "Another-Secret-0123456789"}, 1),
            ("no answer", {"answer": None}, 1),
        ]:
            with self.subTest(name):
                self.setUp()
                self.assertTrue(report(START, user="exampleguest", device=DEVICE, session="S1"))
                with AccessPoint(**options):
                    result = self.remove()
                self.assertEqual(result["still_online"], left)
                if left:
                    self.assertAlmostEqual(result["until"], time.time() + 8 * 3600, delta=60)
                    self.assertIn(f"access point {HERE} did not disconnect b2:db:78:11:fe:76", ssh("logread | tail -n 20"))

    def test_only_a_login(self):
        """An access point that does not report connections can still disconnect devices."""
        self.assertAccepted(login(self.certs, self.card["name"], self.card["password"]))
        with AccessPoint((ACK, None)) as ap:
            self.assertEqual(self.remove()["still_online"], 0)
        self.assertEqual([(r["genuine"], r["session"]) for r in ap.requests], [(True, "")])

    def test_new_end_date(self):
        self.assertTrue(report(START, user="exampleguest", device=DEVICE, session="S1"))
        with AccessPoint((ACK, None)) as ap:
            self.assertEqual(ubus("extend_guest", name="exampleguest", expires=self.in_days(4)), {"ok": True})
            self.assertEqual(ap.requests, [])
            self.assertEqual(ubus("extend_guest", name="exampleguest", expires=self.in_days(1))["still_online"], 0)
            self.assertEqual(len(ap.requests), 1)

    def test_nobody_online(self):
        with AccessPoint((ACK, None)) as ap:
            self.assertEqual(self.remove()["still_online"], 0)
        self.assertEqual(ap.requests, [])

    def problems(self):
        return [(p["kind"], p.get("ap"), p.get("ap_name")) for p in ubus("get_problems")["problems"]]

    def test_problems(self):
        ssh("/etc/init.d/log restart; sleep 1; /etc/init.d/peaphole restart")
        self.assertEqual(self.problems(), [])
        for test in [lambda: login(self.certs, "x", "y", secret="Another-Secret-0123456789").accepted,
                     lambda: report(START, user="exampleguest", secret="Another-Secret-0123456789")]:
            self.assertFalse(test())
            self.assertEqual(self.problems(), [("secret", HERE, "Office")])
            # Solved. The times have whole seconds
            time.sleep(1.1)
            self.assertTrue(report(START, user="exampleguest"))
            self.assertEqual(self.problems(), [])
            time.sleep(1.1)
        self.assertEqual(self.settings(aps=[{"address": "192.0.2.10"}]), {"ok": True})
        self.assertFalse(report(START, user="exampleguest"))
        self.assertEqual(self.problems(), [("unknown", HERE, "")])
        self.assertNotIn(SECRET, str(ubus("get_problems")))


if __name__ == "__main__":
    unittest.main()
