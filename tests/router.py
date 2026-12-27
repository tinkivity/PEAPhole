"""Helpers for tests that talk to an OpenWrt router in a virtual machine (tests/vm.sh)."""

import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PORT = int(os.environ.get("VM_PORT", "21000"))
WEB = f"http://127.0.0.1:{PORT}"
GUEST_PORT = PORT + 2
OTHER_PORT = PORT + 3
SECRET = "Example-Secret-0123456789"
# QEMU shows connections from this computer as this address
HERE = "192.168.1.2"
SERVER = "192.168.1.1"
# Tests must not depend on proxy settings of the computer
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def ssh(command, data=None, check=True):
    done = subprocess.run([f"{ROOT}/tests/vm.sh", "ssh", command], input=data, capture_output=True, text=True)
    if check and done.returncode:
        raise AssertionError(f"{command}\n{done.stdout}{done.stderr}")
    return done.stdout


def ubus(method, **params):
    """Calls a method of luci.peaphole as root."""
    quoted = json.dumps(params).replace("'", "'\\''")
    return json.loads(ssh(f"ubus call luci.peaphole {method} '{quoted}'"))


def rpc(session, target, method, params):
    """Calls a ubus method through the web server, as a browser does. Returns (status, data)."""
    body = {"jsonrpc": "2.0", "id": 1, "method": "call", "params": [session, target, method, params]}
    request = urllib.request.Request(f"{WEB}/ubus", json.dumps(body).encode(), {"Content-Type": "application/json"})
    answer = json.load(OPENER.open(request, timeout=40))
    if "error" in answer:
        return answer["error"]["code"], None
    result = answer["result"]
    return result[0], result[1] if len(result) > 1 else None


def web_login(user, password):
    status, data = rpc("0" * 32, "session", "login", {"username": user, "password": password})
    assert status == 0, f"login of {user} failed: {status}"
    return data["ubus_rpc_session"]


def write_file(path, content):
    ssh(f"umask 077; cat > {path}", content)


class Certificates:
    """A CA and server certificates for the tests, in a temporary directory."""

    def __init__(self):
        self.directory = tempfile.mkdtemp()
        self.make_ca("ca")
        self.make_ca("other-ca")
        self.make_server("server", "ca")
        self.make_server("renewed", "ca")
        self.make_server("client", "ca")

    def path(self, name):
        return os.path.join(self.directory, name)

    def openssl(self, *words):
        subprocess.run(["openssl", *words], check=True, capture_output=True, cwd=self.directory)

    def make_ca(self, name):
        self.openssl("req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-days", "3650",
                     "-keyout", f"{name}.key", "-out", f"{name}.pem", "-subj", f"/CN=Example {name}",
                     "-addext", "keyUsage=critical,keyCertSign,cRLSign")

    def make_server(self, name, ca, days=700):
        self.openssl("req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
                     "-keyout", f"{name}.key", "-out", f"{name}.csr", "-subj", "/O=Example/CN=radius.example.org")
        with open(self.path(f"{name}.ext"), "w", encoding="ascii") as file:
            file.write("subjectAltName=DNS:radius.example.org\nextendedKeyUsage=serverAuth,clientAuth\n"
                       "basicConstraints=CA:FALSE\n")
        self.openssl("x509", "-req", "-in", f"{name}.csr", "-CA", f"{ca}.pem", "-CAkey", f"{ca}.key",
                     "-CAcreateserial", "-days", str(days), "-extfile", f"{name}.ext", "-out", f"{name}.pem")

    def fingerprint(self, name):
        text = subprocess.run(["openssl", "x509", "-in", self.path(f"{name}.pem"), "-noout", "-fingerprint", "-sha256"],
                              check=True, capture_output=True, text=True).stdout
        return text.strip().split("=")[1]

    def install(self):
        # A new certificate is not valid yet if the router's clock is a second late
        ssh(f"date -s @{int(time.time()) + 1} >/dev/null; mkdir -p /etc/peaphole")
        for name in ["ca.pem", "other-ca.pem", "server.pem", "server.key", "renewed.pem", "renewed.key"]:
            with open(self.path(name), encoding="ascii") as file:
                write_file(f"/etc/peaphole/{name}", file.read())

    def remove(self):
        shutil.rmtree(self.directory)


SETTINGS = {
    "enabled": True,
    "ssid": "Example Guest",
    "listen_addr": SERVER,
    "listen_port": 1822,
    "cert": "/etc/peaphole/server.pem",
    "key": "/etc/peaphole/server.key",
    "ca": "/etc/peaphole/ca.pem",
    "aps": [{"address": HERE, "secret": SECRET}],
    "default_days": 7,
    "max_days": 90,
    "session_hours": 8,
    "retention_days": 30,
}


class Login:
    """The result of a login attempt: accepted, and the Session-Timeout in seconds."""

    def __init__(self, output):
        self.output = output
        self.accepted = output.rstrip().endswith("SUCCESS")
        self.rejected = "code=3 (Access-Reject)" in output
        found = re.search(r"Attribute 27 \(Session-Timeout\) length=6\s+Value: (\d+)", output)
        self.timeout = int(found[1]) if found else None


def login(certs, name, password, eap="PEAP", phase2="auth=MSCHAPV2", port=GUEST_PORT, secret=SECRET, ca="ca"):
    """Logs in like a guest device behind an access point."""
    lines = ['ssid="Example Guest"', "key_mgmt=WPA-EAP", f"eap={eap}", f'identity="{name}"']
    if ca:
        lines.append(f'ca_cert="{certs.path(ca + ".pem")}"')
    if eap in ("PEAP", "TTLS"):
        lines.append('anonymous_identity="anonymous"')
    if eap == "TLS":
        lines += [f'client_cert="{certs.path("client.pem")}"', f'private_key="{certs.path("client.key")}"']
    else:
        lines += [f'password="{password}"', f'phase2="{phase2}"']
    with tempfile.NamedTemporaryFile("w", suffix=".conf") as file:
        file.write("network={\n" + "\n".join(lines) + "\n}\n")
        file.flush()
        done = subprocess.run(["eapol_test", "-c", file.name, "-a", "127.0.0.1", "-p", str(port), "-s", secret,
                               "-t", "10", "-r", "0"], capture_output=True, text=True)
    return Login(done.stdout)


class RouterTest(unittest.TestCase):
    """Base class: certificates on the router, and shorter names for common checks."""

    @classmethod
    def setUpClass(cls):
        cls.certs = Certificates()
        cls.addClassCleanup(cls.certs.remove)
        cls.certs.install()

    def assertAccepted(self, result, timeout=None, tolerance=60):
        self.assertTrue(result.accepted, result.output[-3000:])
        if timeout is not None:
            self.assertIsNotNone(result.timeout, "no Session-Timeout")
            self.assertAlmostEqual(result.timeout, timeout, delta=tolerance)

    def assertRejected(self, result):
        self.assertFalse(result.accepted)
        self.assertTrue(result.rejected, "no Access-Reject:\n" + result.output[-3000:])

    def assertError(self, result, code):
        self.assertEqual(result.get("error"), code, result)

    def settings(self, **changes):
        return ubus("set_settings", settings={**SETTINGS, **changes})

    def in_days(self, days):
        return int(time.time() + days * 86400)
