"""Acceptance tests 2 to 8: logins at the guest server, with UCI files written by hand."""

import os
import socket
import struct
import time
import unittest
from concurrent.futures import ThreadPoolExecutor

from router import GUEST_PORT, HERE, OTHER_PORT, SECRET, SERVER, RouterTest, login, ssh, ubus, write_file

PASSWORD = "acid-acorn-acre-acts-afar"


class GuestServer(RouterTest):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        now = int(time.time())
        guests = {
            "exampleguest": now + 10 * 86400,
            "example.guest_2-b": now + 10 * 86400,
            "ends-in-an-hour": now + 3600,
            "ended": now - 60,
        }
        write_file("/etc/config/peaphole", f"""
config peaphole 'main'
	option enabled '1'
	option ssid 'Example Guest'
	option listen_addr '{SERVER}'
	option cert '/etc/peaphole/server.pem'
	option key '/etc/peaphole/server.key'
	option ca '/etc/peaphole/ca.pem'

config ap
	option address '{HERE}'
	option secret '{SECRET}'
""")
        entries = [f"config guest\n\toption name '{name}'\n\toption password '{PASSWORD}'\n\toption expires '{end}'\n"
                   for name, end in guests.items()]
        # Entries that try to break out of the accounts file
        entries += ["config guest\n\toption name 'DEFAULT'\n\toption password 'default-default'\n\toption expires '4000000000'\n",
                    "config guest\n\toption name 'a\nDEFAULT Auth-Type := Accept\nb'\n\toption password 'default-default'\n"
                    "\toption expires '4000000000'\n"]
        write_file("/etc/config/peaphole_guests", "\n".join(entries))
        # Another RADIUS server on the same router, with an account of its own
        ssh(f"""cat >> /etc/freeradius3/clients.conf <<END
client tests {{
	ipaddr = {HERE}
	secret = {SECRET}
}}
END
sed -i '1i other Cleartext-Password := "other-password"' /etc/freeradius3/mods-config/files/authorize
/etc/init.d/radiusd restart; /etc/init.d/peaphole start; sleep 1""")

    def test_2_login(self):
        with ThreadPoolExecutor() as pool:
            results = list(pool.map(lambda name: login(self.certs, name, PASSWORD),
                                    ["exampleguest", "example.guest_2-b"]))
        for result in results:
            self.assertAccepted(result, timeout=8 * 3600, tolerance=0)

    def test_3_wrong_password_and_unknown_user(self):
        self.assertRejected(login(self.certs, "exampleguest", "wrong-password"))
        self.assertRejected(login(self.certs, "nobody", PASSWORD))
        self.assertRejected(login(self.certs, "DEFAULT", "default-default"))
        self.assertRejected(login(self.certs, "exampleguest", ""))

    def test_4_after_the_end_date(self):
        self.assertRejected(login(self.certs, "ended", PASSWORD))

    def test_5_ends_before_the_session(self):
        self.assertAccepted(login(self.certs, "ends-in-an-hour", PASSWORD), timeout=3600)

    def test_6_removed_guest(self):
        self.assertAccepted(login(self.certs, "example.guest_2-b", PASSWORD))
        self.assertTrue(ubus("remove_guest", name="example.guest_2-b")["ok"])
        self.assertRejected(login(self.certs, "example.guest_2-b", PASSWORD))
        self.assertAccepted(login(self.certs, "exampleguest", PASSWORD))

    def test_7_other_radius_server(self):
        # It has another certificate, which these logins do not check
        self.assertAccepted(login(self.certs, "other", "other-password", port=OTHER_PORT, ca=None))
        self.assertRejected(login(self.certs, "exampleguest", PASSWORD, port=OTHER_PORT, ca=None))
        self.assertRejected(login(self.certs, "other", "other-password"))

    def test_8_other_methods(self):
        methods = [("TLS", ""), ("TTLS", "auth=MSCHAPV2"), ("TTLS", "auth=PAP"), ("MD5", ""), ("MSCHAPV2", ""),
                   ("GTC", ""), ("PEAP", "auth=GTC"), ("PEAP", "auth=MD5")]
        for eap, phase2 in methods:
            with self.subTest(eap=eap, phase2=phase2):
                self.assertRejected(login(self.certs, "exampleguest", PASSWORD, eap=eap, phase2=phase2))

    def test_wrong_shared_secret(self):
        result = login(self.certs, "exampleguest", PASSWORD, secret="Another-Secret-0123456")
        self.assertFalse(result.accepted)

    def test_request_without_authenticator(self):
        """Without a Message-Authenticator, answers could be forged (CVE-2024-3596)"""
        attributes = b"\x01\x0eexampleguest"
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
            udp.settimeout(3)
            udp.sendto(struct.pack("!BBH", 1, 1, 20 + len(attributes)) + os.urandom(16) + attributes, ("127.0.0.1", GUEST_PORT))
            with self.assertRaises(TimeoutError):
                udp.recv(4096)

    def test_security_settings(self):
        """What a login cannot show"""
        text = ssh("cat /var/run/peaphole/active/radiusd.conf")
        self.assertEqual(text.count("\nclient "), text.count("require_message_authenticator = yes"))
        self.assertGreater(text.count("\nclient "), 0)
        self.assertRegex(text, r"cache \{\s+enable = no\s+\}")
        self.assertIn('tls_min_version = "1.2"', text)
        self.assertIn('tls_max_version = "1.2"', text)

    def test_invalid_entries_are_left_out(self):
        accounts = ssh("cat /var/run/peaphole/active/accounts")
        self.assertNotIn("DEFAULT", accounts)
        self.assertNotIn("Accept", accounts)
        self.assertIn("2 invalid entries", ssh("logread"))


if __name__ == "__main__":
    unittest.main()
