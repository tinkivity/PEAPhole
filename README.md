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
wget -O peaphole.apk https://github.com/tinkivity/PEAPhole/releases/download/v0.3.0/luci-app-peaphole-0.3.0-r1.apk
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
either, you can switch it off: `/etc/init.d/radiusd disable; /etc/init.d/radiusd stop`. With only the modules that
PEAPhole needs, it cannot start, and the system log reports a crash loop. This does not affect PEAPhole.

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

Open **Services → PEAPhole → Settings** and fill in:

- **Listen address:** the address of this router in the network of the access points, often `192.168.1.1`.
- **Shared secret:** the password between the access points and PEAPhole, the same for all of them. PEAPhole has
  already made one up. You need it in step 3, and can come back and look at it with the button next to the
  field. Guests never see it.
- **Certificate, private key and CA certificate:** the paths of the three files from step 1:
  `/etc/peaphole/server.pem`, `/etc/peaphole/server.key` and `/etc/peaphole/ca.pem`. The gray text in the empty
  fields is only an example, so type the paths in.
- **Access points:** the devices that send out the Wi-Fi. A phone never talks to PEAPhole directly. The access
  point asks for it, and PEAPhole answers only the ones you list here.

  | Who sends out the guest Wi-Fi? | "This router is an access point" | "Other access points" |
  |---|---|---|
  | Only this router | Tick it | Leave the list empty |
  | Only other devices | Leave it empty | Add each device |
  | This router and other devices | Tick it | Add each other device, but not this router |

  For another device, enter its address, which should be a fixed one, and a name such as "Office" if you like. Enter
  the access points themselves, not a controller that manages them.

The other settings can stay as they are. Tick "Switched on" and save. If something is missing or wrong, for
example a certificate that does not belong to the key, PEAPhole says so and keeps the settings that worked.

PEAPhole does not change the firewall. In OpenWrt's default settings, devices in the `lan` zone can reach the
router. For another zone, allow UDP ports 1822 and 1823 from the access points only.

### 3. Access points

Now create the Wi-Fi network that your guests will use. In a normal Wi-Fi network, everybody has the same
password. In this one, every guest has a user name and a password of their own. The access point cannot check
them itself, so it asks PEAPhole at every login. This kind of network is called WPA Enterprise.

For that, the access point needs these values. Except for the network name, you entered them in PEAPhole's
settings in step 2:

| The access point needs | Take it from PEAPhole's settings |
|---|---|
| Network name | Choose one now, for example "Example Guest" |
| Authentication server: address | Listen address |
| Authentication server: port | Listen port, normally 1822 |
| Accounting server: address | Listen address, the same as above |
| Accounting server: port | Accounting port, normally 1823 |
| Shared secret, for both servers | Shared secret. The button next to it shows it |

The authentication server checks the logins. The accounting server is told who is connected. Without it, guests
can log in, but PEAPhole knows only when a guest last did so.

What to do next depends on the device that sends out your Wi-Fi:

- **The OpenWrt router itself:** continue with [option A](#option-a-the-router-is-the-access-point).
- **Another device,** for example an access point on the ceiling: continue with
  [option B](#option-b-another-device-is-the-access-point).

#### Option A: The router is the access point

**First, replace the Wi-Fi package.** OpenWrt's standard one cannot do WPA Enterprise, and then LuCI does not
offer it either. All Wi-Fi networks of the router are off for some seconds, so connect your computer with a
cable. Log in with `ssh root@192.168.1.1` and run:

```sh
apk update
apk add --cache-packages --cache-predownload wpad-mbedtls '!wpad-basic-mbedtls'
/etc/init.d/wpad restart
wifi reload
hostapd -veap && echo "WPA Enterprise is available"
```

Continue only if the last line says "WPA Enterprise is available".

**Then log out of LuCI and log in again.** Reloading the page is not enough, as LuCI remembers what the router
could do before.

**Now create the network:**

1. Open **Network → Wireless** and choose "Add" next to a radio.
2. On the tab "General Setup", enter the network name as "ESSID". Under "Network", choose the network that your
   guests should be in.
3. On the tab "Wireless Security", choose **WPA2-EAP** as "Encryption". This is LuCI's name for WPA Enterprise.
4. Fill in "RADIUS Authentication Server", "Port" and "Secret", and the same three for "RADIUS Accounting", with
   the values from the table.
5. The secrets are shown as dots. Use the button next to them to check that they are right.
6. Choose "Save", and then "Save & Apply" on the page below.

**Finally,** open PEAPhole's settings again. If the secret, an address or a port does not match, a warning at
the top says so. "This router is an access point" must be ticked. That is all: you do not have to add the router
to the list "Other access points", which stays empty if no other device sends out the guest Wi-Fi. Under "Guest
card", "Automatic" now shows the name of your new network, which is then on the cards for your guests.

#### Option B: Another device is the access point

1. Open the settings of the access point and create a new Wi-Fi network.
2. As security, choose WPA Enterprise. It can also be called WPA2-Enterprise, WPA2-EAP or 802.1X.
3. Enter the values from the table. The servers are often called "RADIUS".
4. Open PEAPhole's settings again. Check that the list "Other access points" contains the address of this device,
   enter the name of the network under "Guest card", and save. The cards for your guests then show it.

To let PEAPhole disconnect a guest whom you remove, also allow it in the access point. This is called "CoA",
"DAE", "Dynamic Authorization" or "RFC 5176". The client is the listen address, the port is 3799, and the secret
is the shared secret. On another OpenWrt router, these are the fields "DAE-Client", "DAE-Port" and "DAE-Secret".
Without it, the guest cannot log in again, but may stay online until the session ends.

Several access points, for example four that are managed together, all get the same values. In PEAPhole, add
each of them to the list:

| Name | Address |
|---|---|
| Office | 192.0.2.11 |
| Bedroom | 192.0.2.12 |
| Kitchen | 192.0.2.13 |
| Garden | 192.0.2.14 |

#### Check that it works

Open **Services → PEAPhole → Guests**, add a guest and connect a phone with the user name and password on the
card. Within about ten seconds, the guest list shows the guest as "Online". The button "History" shows
administrators when the guest was there, and with which device:

![The history of a guest](docs/images/history.png)

This data is kept in memory, for 30 days at most, and is gone after a restart of the router.

#### If a phone cannot connect

Look at **Services → PEAPhole** first. Warnings at the top name the usual causes.

| What you see | Likely cause |
|---|---|
| The phone asks for the password and then fails at once, without showing a certificate | The access point and PEAPhole do not understand each other: a different shared secret, a wrong address or port, or the access point is not in the list |
| The phone fails after you accepted the certificate | A wrong user name or password, or the access has ended. "History" shows refused logins |
| The phone does not find the network | The Wi-Fi network is off. After a new Wi-Fi package, run `/etc/init.d/wpad restart` |
| LuCI does not offer WPA2-EAP | The Wi-Fi package is still the standard one, or you have not logged in to LuCI again |
| A phone that was connected before fails after a new certificate | Forget the network on the phone and connect again |

The details are in the system log: `logread | grep -E 'radiusd|hostapd|peaphole'`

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
- **Removing a guest disconnects their devices.** If this router is the access point, nothing has to be set up.
  Other access points must allow it, see option B. PEAPhole tells you if one did not confirm it. The device can
  then stay until its session ends, after 8 hours by default. The access point must support the RADIUS attribute
  `Session-Timeout`.
- **Some access points remember the keys of a device,** for fast roaming (802.11r, OKC or "PMK caching"). A removed
  guest could then come back without a login. PEAPhole deletes the keys on this router, and disconnects the device
  again within five minutes if another access point reports it. To be safe, switch these functions off for the guest
  network of other access points.
- **Backups contain passwords.** `/etc/config/peaphole_guests` has the passwords of the guests in clear
  text, and `/etc/config/peaphole` the shared secrets. Both are part of every backup of the router, and so is the
  private key in `/etc/peaphole/`. Somebody who has it can imitate your guest Wi-Fi. If a backup gets into the wrong
  hands, create a new CA and a new certificate, not only a new certificate of the same CA.
- **The clock matters.** End dates only work if the time of the router is right. The page shows whether
  it is synchronized. Most routers do not know the time after a power cut, until they reach a time server. In between,
  an expired guest could log in. PEAPhole disconnects them as soon as it has the right time and the access point
  reports them.
- **The history and the log contain personal data.** Administrators can see when guests were online, and
  with which device. Tell your guests, as the law may require it. Hosts see only whether a guest is online,
  and when they were last seen.
- **Uninstalling deletes the guests and settings,** as they contain passwords. To keep them, copy
  `/etc/config/peaphole` and `/etc/config/peaphole_guests` first. Your certificates in `/etc/peaphole/` stay.

## Changing the configuration by hand

Everything is stored in `/etc/config/peaphole` and `/etc/config/peaphole_guests`. After a change, run
`/etc/init.d/peaphole reload` or OpenWrt's `reload_config`. If the new configuration does not work, the server keeps running with the
previous one, and the system log and the settings page show the reason.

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

To publish a version, set `PKG_VERSION`, change the download link above, create the screenshots again
(`SCREENSHOTS=1`, see `tests/ui/screenshots.spec.ts`), describe the version in `CHANGELOG.md` and push a tag such as
`v0.3.0`. GitHub Actions then builds and tests the package, and creates the release if everything passes.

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
