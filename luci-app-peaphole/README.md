# luci-app-peaphole

Temporary guest accounts for Wi-Fi with 802.1X (WPA Enterprise). The app runs a FreeRADIUS process of its own, which
accepts only PEAP with MSCHAPv2.

The [project page](https://github.com/tinkivity/PEAPhole#readme) has the complete instructions, and
[its specification](https://github.com/tinkivity/PEAPhole/blob/main/docs/SPEC.md) explains the design. In short:

1. Copy a server certificate, its key and the CA certificate to `/etc/peaphole/`.
2. Open **Services → PEAPhole → Settings**, fill in the paths, the listen address and the access points, and switch
   the server on.
3. In the access point, create a network with WPA Enterprise that uses the listen address, UDP ports 1822
   (authentication) and 1823 (accounting), and the shared secret. On OpenWrt, this needs `wpad-mbedtls` instead of
   `wpad-basic-mbedtls`.
4. Open **Services → PEAPhole → Guests** and add a guest.

What may look unusual:

- **Two ACL groups.** `luci-app-peaphole-guests` is for a login that only manages guests, and `luci-app-peaphole` for
  the settings. An administrator who is not `root` needs both.
- **The backend registers the service with procd itself,** through ubus. It must wait until the server really listens,
  and go back to the previous configuration if not. The lock of `USE_PROCD` and its own lock could block each other.
- **Removing the package deletes settings and guests,** as they contain clear text passwords. An upgrade keeps them.
- **The configuration of FreeRADIUS is generated** in `/var/run/peaphole`. The files of the package `freeradius3` are
  not changed.
