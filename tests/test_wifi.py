"""A real login: the router is the access point, with a simulated radio. A second one is the phone."""

import subprocess
import time
import unittest

from router import ROOT, SECRET, SERVER, RouterTest, ssh, ubus

PHONE = "02:00:00:00:01:00"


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
set wireless.guests.ssid='Example Guest'
set wireless.guests.encryption=wpa2
set wireless.guests.auth_server=%(server)s
set wireless.guests.auth_port=1822
set wireless.guests.auth_secret=%(secret)s
set wireless.guests.acct_server=%(server)s
set wireless.guests.acct_port=1823
set wireless.guests.acct_secret=%(secret)s
commit wireless
END
sync; reboot""" % {"server": SERVER, "secret": SECRET}, check=False)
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

    def test_a_visit(self):
        self.assertEqual(self.settings(router_is_ap=True, router_name="Office", aps=[]), {"ok": True})
        card = ubus("add_guest", name="exampleguest", expires=self.in_days(1), note="")["card"]
        self.wait_for("The network is not on the air", lambda: '"ENABLED"' in ssh("ubus call hostapd.guests get_status", check=False))

        ssh(f"""cat > /tmp/phone.conf <<END
network={{
	ssid="Example Guest"
	key_mgmt=WPA-EAP
	eap=PEAP
	identity="exampleguest"
	anonymous_identity="anonymous"
	password="{card["password"]}"
	phase2="auth=MSCHAPV2"
	ca_cert="/etc/peaphole/ca.pem"
}}
END
iw phy phy1 interface add phone type managed
wpa_supplicant -B -P /tmp/phone.pid -i phone -c /tmp/phone.conf </dev/null >/tmp/phone.log 2>&1""")
        self.wait_for("The phone is not online", lambda: self.guest()["online"] == 1)
        found = ubus("get_connections", name="exampleguest")["connections"]
        self.assertEqual([(c["kind"], c["end"], c["device"], c["network"], c["ap"], c["ap_name"], c["router"]) for c in found],
                         [("session", 0, PHONE, "Example Guest", SERVER, "Office", True)])
        self.assertEqual(ubus("get_settings")["networks"], ["Example Guest"])

        ssh("kill $(cat /tmp/phone.pid)")
        self.wait_for("The phone is still online", lambda: self.guest()["online"] == 0)
        found = ubus("get_connections", name="exampleguest")["connections"]
        self.assertEqual(len(found), 1)
        self.assertGreaterEqual(found[0]["end"], found[0]["start"])
        self.assertGreater(int(found[0]["downloaded"]), 0)


if __name__ == "__main__":
    unittest.main()
