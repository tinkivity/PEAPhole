"""Acceptance tests 1 and 14: install, upgrade and uninstall on a clean OpenWrt.

PACKAGE_OLD and PACKAGE_NEW are two versions of the package. Without them, test packages are built."""

import os
import subprocess
import tempfile
import time
import unittest

from router import OPENER, ROOT, SECRET, START, WEB, RouterTest, login, report, rpc, ssh, ubus, web_login


def find_package(variable, version):
    if os.environ.get(variable):
        return os.environ[variable]
    path = f"{ROOT}/build/test-{version}-{os.getpid()}.apk"
    subprocess.run([f"{ROOT}/tests/build-package.sh", version, path], check=True)
    return path


def install(path):
    with open(path, "rb") as file:
        subprocess.run([f"{ROOT}/tests/vm.sh", "ssh", "cat > /tmp/package.apk"], stdin=file, check=True)
    for attempt in range(5):
        # Downloads of the dependencies can fail
        output = ssh("apk update >/dev/null 2>&1; apk add --allow-untrusted /tmp/package.apk 2>&1; echo \"status $?\"")
        if output.endswith("status 0\n"):
            ssh("sleep 1; ubus -t 30 wait_for luci.peaphole")
            return output
        time.sleep(2)
    raise AssertionError(output)


class Package(RouterTest):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.old = find_package("PACKAGE_OLD", "0.0.1-r1")
        cls.new = find_package("PACKAGE_NEW", "0.0.2-r1")

    def test_life_of_a_package(self):
        # 1. Install, with all dependencies
        output = install(self.old)
        self.assertNotIn("ERROR", output)
        self.assertNotRegex(ssh("netstat -lnu"), r":1822\s")
        self.assertEqual(ubus("get_status")["enabled"], False)
        self.assertEqual(ssh("ls -l /etc/config/peaphole /etc/config/peaphole_guests | cut -c1-10"), "-rw-------\n" * 2)
        session = web_login("root", "")
        self.assertEqual(rpc(session, "luci.peaphole", "list_guests", {}), (0, {"guests": [], "reports": False}))
        for page in ["guests", "settings"]:
            answer = OPENER.open(f"{WEB}/luci-static/resources/view/peaphole/{page}.js")
            self.assertEqual(answer.status, 200)
        self.assertIn("peaphole/guests", ssh("cat /usr/share/luci/menu.d/luci-app-peaphole.json"))
        self.assertEqual(ssh("grep -c peaphole /etc/crontabs/root"), "1\n")
        self.assertIn("crond", ssh("ps w"))
        other_radius = ssh("find /etc/freeradius3 -type f | sort | xargs sha256sum")

        # In use
        self.assertEqual(self.settings(), {"ok": True})
        card = ubus("add_guest", name="exampleguest", expires=self.in_days(1), note="")["card"]
        self.assertAccepted(login(self.certs, card["name"], card["password"]))
        ssh("echo '0 0 * * * true' >> /etc/crontabs/root")
        before = ssh("sha256sum /etc/config/peaphole /etc/config/peaphole_guests")

        # 14. Upgrade
        output = install(self.new)
        self.assertNotIn("ERROR", output)
        self.assertEqual(ssh("sha256sum /etc/config/peaphole /etc/config/peaphole_guests"), before)
        self.assertEqual(ubus("get_card", name="exampleguest"), {"card": card})
        self.assertTrue(ubus("get_status")["running"])
        self.assertAccepted(login(self.certs, card["name"], card["password"]))
        self.assertTrue(report(START, user="exampleguest"))
        self.assertEqual(ubus("list_guests")["guests"][0]["online"], 1)
        self.assertEqual(ssh("grep -c peaphole /etc/crontabs/root"), "1\n")

        # It starts again after a reboot
        ssh("sync; reboot", check=False)
        time.sleep(5)
        subprocess.run([f"{ROOT}/tests/vm.sh", "wait"], check=True)
        for _ in range(40):
            if ubus("get_status")["running"]:
                break
            time.sleep(0.5)
        self.assertAccepted(login(self.certs, card["name"], card["password"]))

        # 14. Uninstall
        output = ssh("apk del luci-app-peaphole 2>&1")
        self.assertNotIn("ERROR", output)
        time.sleep(1)
        self.assertNotRegex(ssh("netstat -lnu"), r":1822\s")
        left = ssh("find / -xdev \\( -path /proc -o -path /sys \\) -prune -o -iname '*peaphole*' -print; ls -d /var/run/peaphole 2>/dev/null",
                   check=False).split()
        self.assertEqual(left, ["/etc/peaphole"])
        self.assertEqual(ssh("cat /etc/crontabs/root"), "0 0 * * * true\n")
        self.assertNotIn("peaphole", ssh("ps w"))
        self.assertNotIn("peaphole", ssh("ubus list; ubus call service list | grep -i peaphole || true"))
        self.assertEqual(ssh(f"grep -rlF -e '{SECRET}' -e '{card['password']}' /etc /usr /tmp 2>/dev/null", check=False), "")
        if ssh("[ -d /etc/freeradius3 ] && echo yes", check=False):
            self.assertEqual(ssh("find /etc/freeradius3 -type f | sort | xargs sha256sum"), other_radius)


if __name__ == "__main__":
    unittest.main()
