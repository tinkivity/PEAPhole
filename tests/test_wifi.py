"""A real login: the router is the access point, with a simulated radio. A second one is the phone."""

import subprocess
import time
import unittest

from router import ROOT, SECRET, SERVER, RouterTest, ssh, ubus

PHONE = "02:00:00:00:01:00"
# The beginning looks like a part of an address, which the access point puts in front of the name
NETWORK = "Cafe:Guest"


class Wifi(RouterTest):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        # OpenWrt recognizes the radios only at the next start
        # The internet connection comes up after the web server
        ssh("""n=0
until apk update >/dev/null && apk add wpad-mbedtls kmod-mac80211-hwsim iw >/dev/null; do
	n=$((n + 1)); [ $n -lt 15 ] || exit 1; sleep 2
done""")
        ssh("""wifi config
uci -q delete wireless.radio0.country; uci -q delete wireless.radio1.country
uci batch <<END
set wireless.radio0.band=2g
set wireless.radio0.channel=1
set wireless.radio0.htmode=HT20
set wireless.guests=wifi-iface
set wireless.guests.device=radio0
set wireless.guests.ifname=guests
set wireless.guests.network=lan
set wireless.guests.mode=ap
set wireless.guests.ssid='%(network)s'
set wireless.guests.encryption=wpa2
set wireless.guests.auth_server=%(server)s
set wireless.guests.auth_port=1822
set wireless.guests.auth_secret=%(secret)s
set wireless.guests.acct_server=%(server)s
set wireless.guests.acct_port=1823
set wireless.guests.acct_secret=%(secret)s
set wireless.guests.dae_client=%(server)s
set wireless.guests.dae_port=3799
set wireless.guests.dae_secret=%(secret)s
commit wireless
END
sync; reboot""" % {"server": SERVER, "secret": SECRET, "network": NETWORK}, check=False)
        time.sleep(5)
        subprocess.run([f"{ROOT}/tests/vm.sh", "wait"], check=True)
        cls.certs.install()

    def wait_for(self, what, test, seconds=40):
        end = time.time() + seconds
        while not test():
            self.assertLess(time.time(), end, f"{what}\n" + ssh("logread | tail -n 40; tail -n 20 /tmp/phone.log", check=False))
            time.sleep(1)

    def guest(self):
        return ubus("list_guests")["guests"][0]

    def add_guest(self):
        return ubus("add_guest", name="exampleguest", expires=self.in_days(3), note="")["card"]

    def connect(self, card):
        ssh(f"""[ ! -e /tmp/phone.pid ] || kill $(cat /tmp/phone.pid); sleep 1
cat > /tmp/phone.conf <<END
network={{
	ssid="{NETWORK}"
	key_mgmt=WPA-EAP
	eap=PEAP
	identity="exampleguest"
	anonymous_identity="anonymous"
	password="{card["password"]}"
	phase2="auth=MSCHAPV2"
	ca_cert="/etc/peaphole/ca.pem"
}}
END
[ -e /sys/class/net/phone ] || iw phy phy1 interface add phone type managed
wpa_supplicant -B -P /tmp/phone.pid -i phone -c /tmp/phone.conf </dev/null >/tmp/phone.log 2>&1""")
        self.wait_for("The phone is not online", lambda: self.guest()["online"] == 1)
        self.assertTrue(self.on_wifi())

    def on_wifi(self):
        return '"authorized": true' in ssh("ubus call hostapd.guests get_clients", check=False)

    def remove(self):
        """Removes the guest, whose phone must then be offline, and stay offline when it tries again."""
        result = ubus("remove_guest", name="exampleguest")
        self.assertEqual((result["ok"], result["still_online"]), (True, 0))
        for _ in range(12):
            self.assertFalse(self.on_wifi())
            time.sleep(1)
        self.assertIn("Login incorrect", ssh("logread | tail -n 60"))

    def test_a_visit(self):
        # The name for the cards is found automatically
        self.assertEqual(self.settings(ssid="", router_is_ap=True, router_name="Office", aps=[]), {"ok": True})
        self.wait_for("The network is not on the air", lambda: '"ENABLED"' in ssh("ubus call hostapd.guests get_status", check=False))
        card = self.add_guest()
        self.assertEqual(card["ssid"], NETWORK)
        self.assertEqual(ubus("get_problems"), {"problems": []})
        self.connect(card)
        found = ubus("get_connections", name="exampleguest")["connections"]
        self.assertEqual([(c["kind"], c["end"], c["device"], c["network"], c["ap"], c["ap_name"], c["router"]) for c in found],
                         [("session", 0, PHONE, NETWORK, SERVER, "Office", True)])
        self.assertEqual(ubus("get_settings")["networks"], [NETWORK])

        ssh("kill $(cat /tmp/phone.pid)")
        self.wait_for("The phone is still online", lambda: self.guest()["online"] == 0)
        found = ubus("get_connections", name="exampleguest")["connections"]
        self.assertEqual(len(found), 1)
        self.assertGreaterEqual(found[0]["end"], found[0]["start"])
        self.assertGreater(int(found[0]["downloaded"]), 0)

        # This router disconnects a removed guest without any other setting
        self.connect(card)
        self.remove()

        # Also if the Wi-Fi service remembers the keys, so that a phone could come back without a login
        ssh("uci set wireless.guests.rsn_preauth=1; uci commit wireless; wifi reload")
        self.wait_for("The keys are not remembered", lambda: "okc=1" in ssh("cat /var/run/hostapd-*.conf"))
        self.wait_for("The network is not on the air", lambda: '"ENABLED"' in ssh("ubus call hostapd.guests get_status", check=False))
        self.connect(self.add_guest())
        self.remove()
        self.assertNotIn("PMKSA cache", ssh("logread"))
        ssh("uci delete wireless.guests.rsn_preauth; uci commit wireless; wifi reload")
        self.wait_for("The keys are still remembered", lambda: "okc=1" not in ssh("cat /var/run/hostapd-*.conf"))
        self.wait_for("The network is not on the air", lambda: '"ENABLED"' in ssh("ubus call hostapd.guests get_status", check=False))

        # Like an access point elsewhere, which gets a Disconnect-Request
        self.assertEqual(self.settings(ssid=NETWORK, aps=[{"address": SERVER.rsplit(".", 1)[0] + ".0/24"}]), {"ok": True})
        # The page says that this router should be switched on instead
        self.assertEqual(ubus("get_problems"), {"problems": [{"kind": "router_off", "network": NETWORK}]})
        self.connect(self.add_guest())
        # After an earlier end date, the phone logs in again by itself
        self.assertEqual(ubus("extend_guest", name="exampleguest", expires=self.in_days(1))["still_online"], 0)
        self.wait_for("The phone does not come back", lambda: len(ubus("get_connections", name="exampleguest")["connections"]) == 2
                      and self.guest()["online"] == 1)
        self.remove()

        # A wrong secret in the Wi-Fi settings is noticed before a phone tries to log in
        self.assertEqual(self.settings(ssid=NETWORK, router_is_ap=True, aps=[]), {"ok": True})
        ssh("uci set wireless.guests.auth_secret=/etc/peaphole/server.pem; uci commit wireless")
        self.assertEqual(ubus("get_problems"), {"problems": [{"kind": "wifi_secret", "network": NETWORK}]})
        # And another server
        ssh("uci set wireless.guests.auth_server=192.0.2.9; uci commit wireless")
        self.assertEqual(ubus("get_problems"), {"problems": [{"kind": "wifi_server", "network": NETWORK}]})
        self.assertEqual(self.settings(ssid="", router_is_ap=True, aps=[]), {"ok": True})
        self.assertEqual(ubus("get_problems"), {"problems": [{"kind": "wifi_none"}]})


if __name__ == "__main__":
    unittest.main()
