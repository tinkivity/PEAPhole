# PEAPhole

*See who's at the door before you let them in.*

PEAPhole (`luci-app-peaphole`) is an app for [LuCI](https://github.com/openwrt/luci), the web interface
of [OpenWrt](https://openwrt.org). It manages temporary guest accounts for a Wi-Fi network with 802.1X,
also called WPA Enterprise: add a guest, choose how long the access is valid, hand over a card.

![The guest list](docs/images/guests.png)

- Every guest has a user name, a generated password of five words, and an end date.
- The list shows who is online, and each guest has a connection history.
- The card shows everything a guest needs, on the screen or printed.
- A FreeRADIUS server of its own checks the logins. It accepts only PEAP with MSCHAPv2, and other
  RADIUS settings on the router stay untouched.
- Family or colleagues can get a login that sees only the guests, not the rest of the router.
- It works with every access point that supports WPA Enterprise with an external RADIUS server.
- No cloud, no telemetry, no connections to the outside.

<img src="docs/images/card.png" alt="A card for a guest" width="480">
<img src="docs/images/phone.png" alt="The guest list on a phone" width="240">

PEAPhole does not configure access points, VLANs or the firewall, and has no captive portal.

## Requirements

- OpenWrt 25.12. Other versions are not tested.
- About 10 MB of storage for FreeRADIUS and OpenSSL, if they are not installed yet, and 8 MB of memory.
- An access point with WPA Enterprise (WPA2 or WPA3).
- Guest devices that support PEAP with MSCHAPv2. Tested with an iPhone. Android phones are not tested
  yet, so reports are welcome.
- A server certificate, see below.

## Installation

Run on the router, which needs a connection to the internet:

```sh
cd /tmp
wget -O peaphole.apk https://github.com/tinkivity/PEAPhole/releases/download/v0.2.0/luci-app-peaphole-0.2.0-r1.apk
apk update
apk add --allow-untrusted ./peaphole.apk
```

All versions and their checksums are on the
[releases page](https://github.com/tinkivity/PEAPhole/releases). The package is not signed, which is
why `apk` needs `--allow-untrusted`.

If you build OpenWrt or packages yourself, you can add this repository as a feed instead. Add the line
to `feeds.conf`, and then run the commands:

```
src-git peaphole https://github.com/tinkivity/PEAPhole.git;main
```

```sh
./scripts/feeds update -a
./scripts/feeds install luci-app-peaphole
```

Log out of LuCI and log in again. The app then appears under **Services → PEAPhole**. Nothing listens
until you switch the guest server on.

FreeRADIUS brings a service of its own, `radiusd`, which PEAPhole does not use. If you do not use it
either, you can switch it off: `/etc/init.d/radiusd disable; /etc/init.d/radiusd stop`

## Setup

### 1. Certificate

Guests recognize your network by the certificate of the guest server. If you have a CA of your own,
use it. Otherwise, create one with OpenSSL on your computer, **not** on the router:

```sh
# The CA, valid for ten years. Keep ca.key in a safe place. The router never needs it
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 \
  -keyout ca.key -out ca.pem -subj "/CN=Example Guest CA" \
  -addext "keyUsage=critical,keyCertSign,cRLSign"

# The server certificate. iPhones accept at most 825 days
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -keyout server.key -out server.csr -subj "/CN=radius.example.org"
printf 'subjectAltName=DNS:radius.example.org\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' > server.ext
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 800 \
  -extfile server.ext -out server.pem
```

The name does not have to exist in DNS. Copy three files to the router:

```sh
ssh root@192.168.1.1 'mkdir -p /etc/peaphole'
scp -O ca.pem server.pem server.key root@192.168.1.1:/etc/peaphole/
ssh root@192.168.1.1 'chmod 600 /etc/peaphole/server.key'
```

PEAPhole warns 60 days before the server certificate expires. After you have replaced the files, run
`/etc/init.d/peaphole reload`. Without it, the change takes effect within a day. The fingerprint on the
cards changes too, and devices ask their owners again.

### 2. Settings

![The settings](docs/images/settings.png)

Fill in **Services → PEAPhole → Settings**, tick "Switched on" and save. If something is wrong, for
example a certificate that does not belong to the key, PEAPhole says so and keeps the settings that
worked.

The listen address is the address of the router in the network of the access points. PEAPhole does not
change the firewall. In OpenWrt's default settings, devices in the `lan` zone can reach the router. For
another zone, allow UDP ports 1822 and 1823 from the access points only.

### 3. Access points

Create a Wi-Fi network with WPA Enterprise, and enter the address of the router, port 1822 and the
shared secret as the RADIUS authentication server.

To see who is online, also enter an accounting server: the same address and shared secret, and port 1823.
Without it, PEAPhole knows only when a guest last logged in. Data of connections is kept in memory, for 30
days at most, and is gone after a restart of the router.

![The history of a guest](docs/images/history.png)

The router itself can be the access point, too. OpenWrt's standard Wi-Fi package cannot do WPA Enterprise,
so replace it first. All Wi-Fi networks of the router are off for some seconds, so use a cable:

```sh
apk update
apk add --cache-packages --cache-predownload wpad-mbedtls '!wpad-basic-mbedtls'
/etc/init.d/wpad restart
wifi reload
```

Without the restart, the old program keeps running and the network does not start. In PEAPhole's
settings, add the listen address as the address of the access point.

### 4. A login for hosts (optional)

A host can add, extend and remove guests and show their cards, but sees nothing else of the router. Run
on the router:

```sh
uci set rpcd.peaphole_host=login
uci set rpcd.peaphole_host.username='host'
uci set rpcd.peaphole_host.password="$(openssl passwd -6)"
uci add_list rpcd.peaphole_host.read='luci-app-peaphole-guests'
uci add_list rpcd.peaphole_host.write='luci-app-peaphole-guests'
uci commit rpcd
/etc/init.d/rpcd reload
```

It asks for a password. The host then logs in to LuCI with the user name `host`, and lands on the guest
list. Use HTTPS for LuCI, as the page shows the passwords of guests.

Without the line with `write`, the login can see the list, but no passwords, and cannot change anything.

## Good to know

- **The certificate check matters.** MSCHAPv2 is weak by itself. Somebody who imitates your network can
  attack the password of a guest who taps "Trust" without comparing the certificate with the card.
- **Removing a guest does not end a running session.** New logins fail immediately, but a device that is
  online can stay until its session ends, after 8 hours by default. The access point must support the
  RADIUS attribute `Session-Timeout`.
- **Backups contain passwords.** `/etc/config/peaphole_guests` has the passwords of the guests in clear
  text, and `/etc/config/peaphole` the shared secrets. Both are part of every backup of the router.
- **The clock matters.** End dates only work if the time of the router is right. The page shows whether
  it is synchronized.
- **The history and the log contain personal data.** Administrators can see when guests were online, and
  with which device. Tell your guests, as the law may require it. Hosts see only whether a guest is online,
  and when they were last seen.
- **Uninstalling deletes the guests and settings.** Your certificates in `/etc/peaphole/` stay.

## Changing the configuration by hand

Everything is stored in `/etc/config/peaphole` and `/etc/config/peaphole_guests`. After a change, run
`/etc/init.d/peaphole reload`. If the new configuration does not work, the server keeps running with the
previous one, and the command shows the reason.

## Development

[docs/SPEC.md](docs/SPEC.md) describes how PEAPhole works and why. The tests run on OpenWrt in QEMU,
with `eapol_test` in the role of an access point and a guest. They need `qemu`, `qemu-utils`,
`eapoltest`, Python 3, Node.js and, on computers that are not x86-64, Docker.

```sh
npm ci && npm run install-browser
npm run lint
tests/check-translations.sh    # --update after a change of the texts
tests/run.sh                   # all tests, on several virtual machines at once
tests/run.sh roles.Roles ui    # only some
```

To publish a version, set `PKG_VERSION`, describe it in `CHANGELOG.md` and push a tag such as `v0.2.0`.
GitHub Actions then builds and tests the package, and creates the release if everything passes.

To try it out, start a machine and copy the app to it:

```sh
tests/vm.sh start              # LuCI is at http://127.0.0.1:21000, user root, no password
tests/deploy.sh tests/vm.sh ssh
```

## License

[Apache License 2.0](LICENSE), like LuCI.

The passwords are made from the [EFF Short Wordlist 1](https://www.eff.org/dice) by the Electronic
Frontier Foundation, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The dice
numbers and the word "yo-yo" were removed.
