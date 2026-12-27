# Changelog

The lines of a paragraph are not wrapped, as GitHub would show the line breaks in a release.

## 0.1.0

The first release.

- Guest accounts for Wi-Fi with WPA Enterprise (PEAP with MSCHAPv2), with a generated password and an end date
- A card for every guest, on the screen or printed
- A FreeRADIUS server of its own, separate from other RADIUS settings on the router
- A login for hosts that sees only the guests

Tested with OpenWrt 25.12.7 on an OpenWrt One, and with an iPhone. Android phones are not tested yet.

The package is not signed, so `apk` needs `--allow-untrusted`. See the [README](https://github.com/tinkivity/PEAPhole#readme) for the installation and setup.
