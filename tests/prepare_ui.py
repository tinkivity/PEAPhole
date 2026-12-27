"""Sets up a router for the browser tests and the screenshots: certificates, settings, a host login."""

from router import SETTINGS, Certificates, ssh, ubus

HOST_PASSWORD = "example-host-password"
ROOT_PASSWORD = "example-root-password"


def add_host_login():
    """As described in the README."""
    ssh(f"""uci -q delete rpcd.peaphole_host
hash=$(printf %s '{HOST_PASSWORD}' | openssl passwd -6 -stdin)
uci batch <<END
set rpcd.peaphole_host=login
set rpcd.peaphole_host.username='host'
set rpcd.peaphole_host.password='$hash'
add_list rpcd.peaphole_host.read='luci-app-peaphole-guests'
add_list rpcd.peaphole_host.write='luci-app-peaphole-guests'
commit rpcd
END
/etc/init.d/rpcd reload; sleep 1; ubus -t 30 wait_for luci.peaphole""")


if __name__ == "__main__":
    certs = Certificates()
    certs.install()
    certs.remove()
    add_host_login()
    # An access point with an example address
    result = ubus("set_settings", settings={**SETTINGS, "aps": [{"address": "192.0.2.10", "secret": "Example-Secret-0123456789"}]})
    assert result == {"ok": True}, result
    # Last, as SSH then needs the password too. Without a password, LuCI shows a warning on every page
    ssh(f"printf '%s\\n%s\\n' '{ROOT_PASSWORD}' '{ROOT_PASSWORD}' | passwd root")
