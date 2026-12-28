# Changelog

The lines of a paragraph are not wrapped, as GitHub would show the line breaks in a release.

## 0.3.0

- Removing a guest disconnects their devices. On the router itself, this works without any setting. Other access points must allow it (RFC 5176, "CoA" or "DAE"). An earlier end date takes effect immediately, too
- Warnings when an access point uses a different shared secret, is not in the list, or when the Wi-Fi settings of the router do not match
- PEAPhole generates the shared secret, and administrators can look at it
- The settings page explains errors where you can see them, and "Reset" brings back the saved settings
- One shared secret for all access points, instead of one for each
- Access points can have names, such as "Office". The history of a guest shows them
- A switch for "This router is an access point". If no other device sends out the guest Wi-Fi, no other access point is needed. PEAPhole says so if the router is in the wrong place, or if the switch was forgotten
- The network name on the cards has a section of its own. If this router is an access point, it is found automatically or chosen from a list
- New choices for the validity of a guest: 1 hour and 1 month
- If settings are missing when you switch on the guest server, the message names them
- The README helps if a phone cannot connect, and explains step by step how to set up the Wi-Fi network, on the router itself or on another access point

Corrected after an audit of the whole code:

- With a full storage, a change could delete all guests or settings. An error in one of the files could lock out all guests
- Forged reports, or many refused logins, could block LuCI for minutes
- Hosts no longer see addresses and paths in error messages
- A guest server that was stopped by hand is no longer started again by the daily task or by a host
- Changes by hand also take effect with OpenWrt's command `reload_config`
- The dialog for the end date no longer suggests a date that shortens the access

Settings of earlier versions are taken over. An access point with a different secret keeps it, until you let it use the shared one.

## 0.2.0

- The guest list shows who is online, and when the others were last seen
- Every guest has a history: when, how long, with which device, through which access point, how much data, and refused logins. Only administrators see it. It is kept in memory, until the router restarts

To use it, enter an accounting server in your access points: the address of the router, the same shared secret, and UDP port 1823. After the upgrade, log out of LuCI and log in again.

## 0.1.0

The first release.

- Guest accounts for Wi-Fi with WPA Enterprise (PEAP with MSCHAPv2), with a generated password and an end date
- A card for every guest, on the screen or printed
- A FreeRADIUS server of its own, separate from other RADIUS settings on the router
- A login for hosts that sees only the guests

Tested with OpenWrt 25.12.7 on an OpenWrt One, and with an iPhone. Android phones are not tested yet.

The package is not signed, so `apk` needs `--allow-untrusted`. See the [README](https://github.com/tinkivity/PEAPhole#readme) for the installation and setup.
