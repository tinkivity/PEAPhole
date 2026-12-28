# PEAPhole (luci-app-peaphole): specification

"See who's at the door before you let them in."

The name combines the peephole in a front door with PEAP, the login method the guests use.

Statements marked **(verified)** were checked on OpenWrt 25.12.7 with FreeRADIUS 3.2.10, or in the
source code of that version.

## 1. Purpose

A household or small office uses 802.1X for its guest Wi-Fi, so that every guest has a personal user
name and password. FreeRADIUS on the OpenWrt router checks the logins. Without PEAPhole, the
administrator edits FreeRADIUS files over SSH for every guest. PEAPhole replaces that with a page in
LuCI: add a guest, choose how long the access is valid, hand over a card.

## 2. Users

| Role | Needs |
|---|---|
| Administrator | One-time setup, all settings, all guests |
| Host | Add, extend and remove guests, show the card. No access to other router settings. Often uses a phone |
| Guest | Never sees PEAPhole. Receives a card, types a user name and password, accepts the certificate, is online. Installs nothing |

## 3. Scope

In scope:

- Guest accounts with a user name, a generated password and an end date
- A card for the guest, to show on screen or print
- A FreeRADIUS guest server that accepts only PEAP with MSCHAPv2
- A settings page and a status display
- Who is online, and a connection history for each guest, in memory only
- A restricted LuCI login for the Host role

Out of scope:

- Certificates for the owner's own devices (EAP-TLS), and any handling of a CA key
- Configuring access points, VLANs or firewall rules
- Vendor-specific features of any access point brand. PEAPhole works with every access point that
  supports standard WPA Enterprise with an external RADIUS server
- Captive portals, vouchers, payment, bandwidth limits
- Cloud services, telemetry or any outgoing connection

## 4. Platform

| Item | Value |
|---|---|
| OpenWrt | 25.12 (apk). 24.10: see decision 5 |
| FreeRADIUS | `freeradius3` 3.2.x from the OpenWrt package feed |
| FreeRADIUS modules | `freeradius3-mod-eap`, `-mod-eap-peap`, `-mod-eap-mschapv2`, `-mod-mschap`, `-mod-files`, `-mod-expiration`, `-mod-linelog` |
| Other packages | `openssl-util`, to read certificates and check them against the CA |
| Frontend | LuCI client-side JavaScript views. No framework, no build step, no external resources |
| Backend | ucode script for rpcd, called through ubus |
| Architecture | Independent (`all`) |
| License | Apache 2.0. The word list is CC BY 4.0, see decision 4 |

`freeradius3-mod-eap-tls` is not needed. EAP-PEAP takes its TLS settings from a `tls-config` section
that `libfreeradius-eap` reads itself **(verified: the server works with the module file removed)**.
Leaving it out also makes EAP-TLS logins impossible, unless another package installs the module, and
even then it is not configured.

Prior art was read, but no code was reused:

- `leatish/luci-app-freeradius3` (Apache 2.0) changes the main FreeRADIUS configuration and has no
  account end dates.
- `Lascaille/luci-app-radius4wifi` runs a separate instance, as PEAPhole does, for client
  certificates. It has no license file, so its code must not be copied.

## 5. Architecture

```
Guest device -> access point -> RADIUS -> guest server (own process and ports, PEAP only)
                                                 |
                                                 v lines about logins and connections, in memory
                                                 ^
                                                 | generated files in /var/run/peaphole
LuCI page -> rpcd/ubus -> peaphole backend (ucode) -> UCI configuration
```

The app is in the folder `luci-app-peaphole/`, as OpenWrt looks for the packages of a feed only in
subfolders **(verified)**. Tests, documentation and the workflow are outside of it. Paths in the app:

| Path | Purpose |
|---|---|
| `htdocs/luci-static/resources/view/peaphole/guests.js` | Guest list, add, extend, remove, card, status |
| `htdocs/luci-static/resources/view/peaphole/settings.js` | Settings |
| `htdocs/luci-static/resources/peaphole/common.js` | What both pages use: problems with access points, and errors |
| `root/etc/config/peaphole` | Settings, mode 0600 |
| `root/etc/init.d/peaphole` | Service. Only calls the command line |
| `root/etc/uci-defaults/80_peaphole` | Creates `/etc/config/peaphole_guests` (0600) and the daily cron line |
| `root/etc/hotplug.d/ntp/80-peaphole` | Notes when the clock is synchronized |
| `root/lib/upgrade/keep.d/luci-app-peaphole` | Keeps `/etc/peaphole/`, a place for the certificates, on a firmware upgrade |
| `root/usr/libexec/peaphole` | Command line: `apply`, `stop`, `maintain`, `collect`, `uninstall` |
| `root/usr/share/luci/menu.d/luci-app-peaphole.json` | Menu |
| `root/usr/share/peaphole/` | FreeRADIUS templates and word list |
| `root/usr/share/rpcd/acl.d/luci-app-peaphole.json` | Access rights |
| `root/usr/share/rpcd/ucode/peaphole.uc` | ubus object `luci.peaphole`, a thin layer |
| `root/usr/share/ucode/peaphole/*.uc` | The backend itself, shared by ubus and the command line |

Principles:

- **One source of truth.** Settings and guests are stored in UCI. The FreeRADIUS files are generated
  from it and never edited or parsed. An administrator can change the UCI files over SSH and run
  `/etc/init.d/peaphole reload`.
- **Do not touch foreign files.** PEAPhole never changes a FreeRADIUS configuration that it did not
  create.
- **Separate from other logins.** The guest server is its own process with its own port, `eap`
  instances and accounts file. A guest account is never valid on another RADIUS server on the router.
- **Off by default.** After installation nothing listens until the setup is complete and the server
  is switched on.

The generated files are in `/var/run/peaphole` (mode 0700), which is in memory. They are created
again at every start. So they cause no flash wear, are not part of a backup and cannot be out of date
after a reboot. They include copies of the certificate, its key and the CA certificate. So guests can be
changed while somebody replaces the original files, which are read again only when the settings change, by
`reload` and by the daily task.

## 6. Functions

### 6.1 Guest list

Columns: name, valid until, status (active, expires today, expired), connection (see section 6.7),
actions (history, card, extend, remove). The note is shown below the name. Usable on a phone screen.
Dates and "today" refer to the time zone of the device that shows the page. The router's own time zone
is often not set, and an absolute point in time is stored, so both always mean the same moment.

### 6.2 Add a guest

- Input: name, validity as 1 hour, 1 day, 1 week, 1 month, the configured default if it differs, or a chosen date, and
  an optional note of up to 200 characters.
- 1 day is 24 hours from now, and 1 month is 30 days. A chosen date is valid until the end of that day.
- Choices above the maximum validity are left out. A session never lasts longer than the access, so 1 hour
  works with every session length.
- User name: lowercase letters, digits, dot, hyphen and underscore, 1 to 32 characters, unique.
- Password: five random words, see decision 4. The user cannot choose their own.
- Not possible while the guest server is switched off, as the card would not work.
- After saving, the card appears.

### 6.3 Card

Content: network name, user name, password, valid until, name of the server certificate, SHA-256
fingerprint of the server certificate, and short instructions:

- An iPhone shows the certificate as "Not Trusted" on the first login. This is expected. The guest
  compares the certificate with the card before tapping "Trust".
- Android 13 or later asks whether to trust the network. Older versions may need the CA certificate
  installed first.

The card has a print layout. It is created in the browser and never stored as a file.

### 6.4 Extend and remove

- Extend: choose a new end date. The password stays the same. An earlier date is allowed, a date in
  the past is not. After an earlier date, devices are disconnected. They log in again by themselves and get
  the new end.
- Remove: asks for confirmation, and says if the guest is online at the moment. New logins fail immediately,
  and all devices are disconnected, see section 6.8.
- The dialog for the end date suggests the later one of the default validity and the current end, and says if the
  chosen date is earlier than the current end.
- Expired guests are deleted by a daily task after a configurable number of days.

### 6.5 Status

- Whether the guest server is running.
- Whether the last configuration check succeeded. This is about the saved configuration. A change
  that was refused is reported to the person who made it, and leaves the status as it was.
- Whether access points have reported connections since the router started.
- For administrators: problems with the configuration and access points, see section 6.9.
- When the server certificate expires, with a warning 60 days before.
- Whether the system clock is synchronized. OpenWrt's NTP client reports it through hotplug events
  about every 11 minutes. Without such a report, for example with another NTP client, the page says
  "not confirmed".

### 6.6 Settings (administrator only)

| Setting | UCI option | Default | Allowed |
|---|---|---|---|
| Guest server switched on | `enabled` | off | |
| Listen address | `listen_addr` | empty | IPv4 or IPv6 address |
| Listen port | `listen_port` | 1822 | 1 to 65535 |
| Accounting port, for the reports of access points | `acct_port` | 1823 | 1 to 65535, not the listen port |
| Disconnect port of other access points | `disconnect_port` | 3799 | 1 to 65535 |
| Shared secret, the same for all access points | `secret` | empty. The page suggests a random one | 16 to 64 characters, see section 7 |
| This router is an access point | `router_is_ap` | off | |
| Its name, optional | `router_name` | empty | Up to 64 bytes |
| Other access points: name (optional) and address | sections `ap` | none | Address or subnet |
| Network name (SSID), used only for the card | `ssid` | empty | Up to 32 bytes |
| Server certificate, key and CA certificate | `cert`, `key`, `ca` | empty | Absolute paths on the router |
| Default validity | `default_days` | 7 days | 1 to maximum validity |
| Maximum validity | `max_days` | 90 days | 1 to 365 |
| Session length | `session_hours` | 8 hours | 1 to 24 |
| Delete expired guests after | `retention_days` | 30 days | 0 to 365 |

Incomplete settings can be saved while the server is switched off. Switching it on needs all of them,
except names and the network name. The shared secret is hidden, and a button shows it.
On saving with the server switched on, PEAPhole checks that the certificate is valid now, belongs to
the key and was issued by the CA.

The router does not belong in the list of the other access points, so its listen address is refused there. The page
says that the list can stay empty if no other device sends out the guest Wi-Fi.

If this router is an access point, the listen address is allowed to ask, and the network name is chosen from
the router's own networks with WPA Enterprise. Otherwise it is typed. PEAPhole only reads the Wi-Fi settings.
If nothing is chosen, the cards show the router's only network that uses the guest server. So the settings can
be saved before the network exists, and a new name of the network appears by itself. If there is no such network
or there are several, the guest page shows a warning.

Up to version 0.2, every access point had a secret, and the router was one of them. Such settings are
converted when they are read, and stored in the new form with the next change. An access point whose secret
differs keeps it, until the administrator lets it use the shared one.

### 6.7 Connections

The access points report who is connected with RADIUS accounting (RFC 2866), a standard of all brands.
Without these reports, everything else works, and only the time of the last login is known.

- **Guest list:** "Online", with the number of devices if there are several, or when the guest was last
  seen. It refreshes every ten seconds, together with the status and guests that somebody else has changed. For all
  roles.
- **History of a guest,** the newest first: from, until, duration, device, access point (its name, if it has
  one) and network, data
  volume, and refused logins with the reason. Only for administrators, as it shows when guests come and
  go.
- **Device:** the name from the router's DHCP list if there is one, and the hardware address. Phones use
  a random address for each network.
- **Online** means: reported, not ended, and not silent for longer than three intervals of five minutes. An
  access point that has never sent an update is not expected to. Then a connection counts until the
  device would have to log in again.
- If an access point starts again, its connections have ended. A connection that is reported again after
  silence goes on.
- **In memory only.** A reboot deletes everything. Devices on other access points appear again with their
  next update. Removing a guest deletes the history.
- **Limits:** 30 days, 100 connections and 20 refused logins per guest, 1000 entries in total. Refused
  logins of one device within ten minutes are one entry. Unknown names are not stored. Connections that may still
  exist have their own limit of 200 per guest, so that nobody can hide a device behind many other logins. If there
  are more, a removal says that a device may still be online.
- **Amount:** at most 256 KB of new reports are read at once, the newest ones. A small process checks every five
  seconds if there is more than half of that, so this is reached only if somebody sends reports on purpose.
- **Clock:** when the router gets the right time after a start, the times from before are moved by the same amount.

### 6.8 Disconnecting

- **This router:** through the ubus objects `hostapd.*` of its own Wi-Fi service, only in the network of the
  connection. Nothing has to be set up. PEAPhole checks that the device is gone. Before, it makes the Wi-Fi service
  forget all keys (`PMKSA_FLUSH`), which it remembers with `rsn_preauth` or `auth_cache`. Otherwise the device could
  come back without a login **(verified)**. Other devices only have to log in completely once.
- **Other access points:** a Disconnect-Request (RFC 5176) with the address of the device, the ID of the session,
  the time and a `Message-Authenticator`, from the listen address and with the shared secret. All access points
  are asked at the same time, twice, for one second each. Only a genuine answer counts. "Session not found" means
  that the device is gone.
- Also devices without reports are asked for, if their last login is within the session length, and those that an
  access point does not report anymore.
- The connections are read after the change, as the old server may accept a login until it stops.
- **Connections that must not exist:** every five minutes, PEAPhole also disconnects devices of removed guests that an
  access point still reports, and devices of guests that are seen after their end date. The latter happens if the
  clock was wrong at the login, for example after a power cut.
- If a device may still be online, the page says so, and until when at most. The device and the access point are
  only in the system log, as hosts must not see them.

### 6.9 Problems

For administrators, on both pages:

- The saved configuration cannot be used, with the reason. Hosts only see that there is a problem.
- An access point uses a different shared secret, or is not in the list. FreeRADIUS writes this to the system
  log, which PEAPhole reads. Only messages of the last hour count that are newer than the last correct message of
  this access point. Only the beginning of a line is compared, as names of users can contain anything. At most
  five unknown addresses are shown.
- A Wi-Fi network of this router uses the guest server, but "This router is an access point" is not ticked. PEAPhole
  could not disconnect devices from it.
- The Wi-Fi settings of this router do not match: server, port or secret for logins or reports, or the network on
  the cards does not exist, or no network uses the guest server. This is noticed before a phone tries to log in.

## 7. FreeRADIUS details

- **Account.** User name, `Cleartext-Password`, `Expiration`, `Session-Timeout`. PEAP with MSCHAPv2
  needs the clear text password or its NT hash.
- **End date.** `Expiration` is written as a Unix timestamp. `fr_get_time()` accepts a plain number
  first and does no time zone conversion **(verified)**. The `expiration` module rejects an account
  from that second on, and shortens `Session-Timeout` to the remaining time.
- **Session-Timeout.** It is set inside the tunnel. The inner server copies it to
  `outer.session-state`, and the outer server from there into the Access-Accept **(verified)**.
- **Two `eap` instances.** The outer one offers only PEAP, the inner one only MSCHAPv2. With a single
  instance, a client could use MSCHAPv2 without the tunnel.
- **No TLS session cache.** A resumed session would skip the inner login, so a removed guest could
  still log in.
- **Reports.** The answer to a login contains the real name of the guest, as devices use "anonymous"
  outside the tunnel, a `Class` with the name and an ID, and `Acct-Interim-Interval`. The access point
  repeats name and class in its reports **(verified with hostapd)**. The ID keeps the history of a removed
  guest apart from a new guest with the same name.
- **File with the reports.** The module `linelog` adds a line for every login and report. It does not
  escape anything **(verified: a line break in a user name creates a new line)**, so all texts are written
  as hexadecimal numbers. The backend takes the file away before reading it, and FreeRADIUS then creates
  a new one **(verified under load)**. This happens when somebody opens the page, and at least every five
  minutes through a small second process.
- **Everything else is off.** No status server, proxying or control socket. Requests must
  carry a `Message-Authenticator`.
- **Restart, not HUP.** `radiusd` ignores a HUP within two seconds of the previous one
  (`main_config_hup()`), so a removed guest could stay valid. PEAPhole restarts its own server, which
  takes well under a second and affects no other login.
- **The check mode is not enough.** `radiusd -C` does not notice an address that the router does not
  have, or a port in use **(verified)**. After a restart, PEAPhole therefore waits until the new
  process has opened the port.
- **Respawn without a limit.** At boot, the listen address may appear after the guest server starts.
  procd's default is to give up after five attempts.
- **User.** The guest server runs as root, like OpenWrt's own `radiusd` service, because the private
  key is usually readable only by root.

Every change follows the same steps, under a lock:

1. Validate the input and apply it to a copy in memory.
2. Write the new files to a new directory and check them with `radiusd -C`.
3. Switch the `active` symbolic link to the new directory, which is a single rename, and restart.
   If nothing has changed, the server keeps running.
4. Wait until the new process listens. If it does not, switch back, restart and report an error.
5. Commit UCI. If that fails, switch back as well.

UCI is written last. So whenever something fails, UCI still describes the server that is running. If the storage
is full, `uci.commit()` reports success and leaves an empty file **(verified)**. So PEAPhole reads the file again, and
restores the old one if it differs.

A file with a syntax error is an error and not an empty list. The server goes on running as before.

A server that somebody has stopped stays stopped: neither a host nor the daily task starts it. A change in the
settings does.

The backend registers the server with procd itself, through ubus. If it called the init script
instead, the lock of the backend and the lock that procd's scripts use could wait for each other, and
`rpcd` would hang. It also registers a trigger, so that `reload_config` applies changes by hand.

Steps 2 to 4 run inside `rpcd`, which answers no other call during that time. This takes about one
second on an emulated router. Disconnecting takes up to two seconds more if an access point does not answer.

**Escaping.** Two layers protect the generated files. Every value must match a strict pattern, also
if it was written to UCI over SSH, and is then written in quotes with escaping. Paths of certificates must be
regular files of at most 256 KB, as reading a device such as `/dev/zero` would never end. Patterns must be
compared with the whole string: in ucode, `^` and `$` also match at line breaks, so
`/^[a-z]+$/` accepts `"abc\nDEFAULT"` **(verified)**. The secret of an access point may contain
printable ASCII except space, quotes, backslash, backtick and `$`, as `radiusd` expands `${...}` even
in quotes. Patterns have no counted repetitions such as `{1,200}`: musl expands them, which took 0.3
seconds for one path **(verified)**. The length is checked separately.

An invalid guest that was entered over SSH is left out and logged, so that one bad entry does not lock
out everybody. Invalid settings are an error.

## 8. Backend interface

ubus object `luci.peaphole`:

| Method | Role | Parameters | Result |
|---|---|---|---|
| `list_guests` | Host | | `guests`: `name`, `note`, `expires`, `online` (number of devices), `last_seen` (0 if unknown). No passwords. `reports`: whether access points send any |
| `get_connections` | Administrator | `name` | `connections`: `kind` (`session`, `login`, `refused`), `start`, `end` (0 while online), `device`, `device_name`, `ap`, `ap_name`, `router` (if it is this router), `network`, `downloaded`, `uploaded`, `reason`, `count` |
| `add_guest` | Host | `name`, `expires`, `note` | `card` |
| `extend_guest` | Host | `name`, `expires` | `ok`. After an earlier date also `still_online` (number of devices that may be) and `until` |
| `remove_guest` | Host | `name` | `ok`, `still_online`, `until` |
| `get_card` | Host | `name` | `card` |
| `get_status` | Host | | Status from section 6.5, the router's time, the network name, `router_is_ap`, default and maximum validity |
| `get_settings` | Administrator | | `settings` without the shared secret. `networks`: the router's networks with WPA Enterprise. `automatic`: the one that is used if none is chosen |
| `get_secret` | Administrator, write | | `secret` |
| `get_problems` | Administrator | | `problems`: `kind`, and depending on it `message`, `network` or `ap`, `ap_name`, `router`, `time` |
| `set_settings` | Administrator | `settings` | `ok` |

- `expires` is a Unix timestamp. The latest allowed value is the maximum validity plus one day, so
  that a chosen date can include its whole last day in every time zone.
- `card`: `ssid`, `name`, `password`, `expires`, `cert_name`, `cert_fingerprint`.
- Settings that are not given to `set_settings` stay as they are. An access point has `id`, `name`, `address` and
  `own_secret`, which keeps the different secret stored for that `id`.
- `expires` must fit into 32 bits, as ubus transports it that way. This is enough until 2038.
- An error is `{ "error": "<code>", "message": "<English text>" }`. The page shows its own translated
  text for each code. Errors in the settings also have `field`, and `reason` if the form cannot check it itself. The
  page has a translated text for each reason.
- Hosts get no addresses and paths. If the server refuses a change of a guest, the details are only in the system log.

| Code | Meaning |
|---|---|
| `invalid_name`, `invalid_note`, `invalid_expires`, `invalid_settings` | Input refused. `invalid_settings` also has `field` |
| `exists`, `not_found` | Guest exists already, or does not exist |
| `disabled` | The guest server is switched off |
| `stopped` | The guest server is switched on, but somebody has stopped it |
| `cert_invalid` | Has `field` and `reason`. Certificate missing, unreadable, not valid now, or not issued by the CA |
| `check_failed` | FreeRADIUS refused the configuration |
| `start_failed` | The server did not start. The previous configuration is active again |
| `save_failed` | UCI could not be written. The previous configuration is active again |
| `internal` | Unexpected error. Details are in the system log |

## 9. Security requirements

- Two ACL groups: `luci-app-peaphole` (administrator) and `luci-app-peaphole-guests` (host). An
  administrator who is not `root` needs both.
- The host group allows only the host methods, and what LuCI itself needs to show a page
  **(verified)**: `session.access`, `luci.getFeatures`, `uci.get`, `uci.changes`, and read access to
  the UCI file `luci`, which has only settings of the interface. Without the latter, LuCI reports an
  expired session. All other UCI files stay closed, also to `uci.get`.
- LuCI's own "Log out" needs the group `luci-base`, which can list all directories. PEAPhole has its own
  menu entry for it instead, which the guest page shows to those who lack the other one.
- `get_card` is in the write part of the host group, and `get_secret` in that of the administrators, so a
  read-only login sees no passwords and no secret.
- The README documents how to create a restricted LuCI login.
- Files with passwords or secrets have mode 0600.
- Passwords and shared secrets never appear in logs, process arguments, error messages or URLs.
- No shell command is ever built from user input. Programs are started with an argument list.
- All values are shown as text, never inserted as HTML. LuCI's `E()` inserts a plain string as HTML
  **(verified)**, and only the strings in a list as text. A linter rule enforces lists. Otherwise, a host
  could run a script in the browser of the administrator through the note of a guest.
- The password disappears from the page when the card is closed.
- Only PEAP with MSCHAPv2 is enabled on the guest server. TLS 1.2 is the only version: it is the
  required minimum, and FreeRADIUS advises against TLS 1.3 for EAP by default, as clients differ.
- PEAPhole does not open any firewall port.
- The README explains the known limits: MSCHAPv2 is weak without certificate checking on the device,
  router backups contain the guest passwords and the private key, and other access points must allow PEAPhole to disconnect devices.

## 10. Quality requirements

- American English in code, comments, documentation and user interface. All interface texts can be
  translated through LuCI's po system.
- Readable without color alone, usable with a keyboard and on a phone.
- Uninstalling removes all generated files, settings and guests, and leaves other FreeRADIUS
  configurations and the certificates in `/etc/peaphole/` unchanged. Guests and settings are kept on
  an upgrade.
- Conventional Commits. No direct work on the main branch.
- A submission to `openwrt/luci` follows the rules there, which differ: one commit such as `luci-app-peaphole: add new
  application` with a `Signed-off-by` and a reachable address, no line that names a tool, and a description that says
  what a language model was used for. A person who understands every line must submit it. In that copy, the Makefile
  includes `../../luci.mk`, and an untranslated `.po` file is added for Weblate.
- No real network names, addresses, passwords or personal data in the repository. Examples use
  `exampleguest`, 192.0.2.0/24 and radius.example.org.

## 11. Tests and acceptance

OpenWrt runs in QEMU. `eapol_test` acts as an access point and a client. No router hardware is needed.
The virtual machine matches the computer: x86-64 on GitHub Actions, armsr on an arm64 computer. The
package has no compiled code, so it is the same on both.

| # | Test | Expected |
|---|---|---|
| 1 | Install on a clean OpenWrt 25.12 | Page appears, nothing listens on the guest port |
| 2 | Add a guest, log in with the card data | Access-Accept with the correct Session-Timeout |
| 3 | Wrong password, unknown user | Access-Reject |
| 4 | Account past its end date | Access-Reject |
| 5 | Account that ends in one hour, session length 8 hours | Session-Timeout of about one hour |
| 6 | Remove a guest, log in again | Access-Reject |
| 7 | Guest account on a second RADIUS server on the same router | Access-Reject |
| 8 | EAP-TLS, EAP-TTLS or EAP-MD5 on the guest port, and MSCHAPv2 without PEAP | Access-Reject |
| 9 | Names such as `DEFAULT`, `$INCLUDE x`, quotes, line breaks, HTML | Refused, files unchanged |
| 10 | Host login calls administrator methods or reads UCI | Access denied |
| 11 | Broken certificate path, or a listen address the router does not have | Error shown, previous server still running |
| 12 | Two changes at the same time | Both are saved |
| 13 | Search all logs for a guest password | Not found |
| 14 | Upgrade, then uninstall | Data kept on upgrade, clean system after uninstall |
| 15 | A phone connects and leaves, with simulated radios | Online, then in the history |
| 16 | Reports with line breaks and other control characters, or a wrong shared secret | No false entry |
| 17 | Reports while guests are added | None is lost |
| 18 | A guest is removed and added again while the device is still connected | The new guest has no history |
| 19 | Remove a guest whose device is online, on this router and on another access point | Offline, and new logins are refused |
| 20 | An access point refuses, does not answer, or answers with a wrong secret | The page says that the guest may still be online |
| 21 | An access point with a wrong secret, or one that is not in the list | The page names it, until it is solved |
| 22 | Settings of version 0.2 | They go on working, and can be changed |
| 23 | A login during the removal, a login at a second access point, an access point that is silent, or a Wi-Fi service that remembers keys | The device is disconnected as well |
| 24 | The storage is full, or a file in UCI has a syntax error | Nothing is lost, the server goes on running, and the page names the problem |
| 25 | Thousands of forged reports | The page still answers after some seconds |

Tested on real hardware on 2026-12-27, with an OpenWrt One that was also the access point, and an iPhone:
login, comparing the certificate with the card, reconnecting, and going offline when the access ends.
Version 0.2.0 was tested on 2026-12-28 with the same devices: the online status, the history with the
device, the end and the data volume, and going offline when the access ends.
Version 0.3.0 was tested on the same router and iPhone, before the last change of texts and warnings on the settings
page: a removed guest goes offline and stays offline.
Still open: an Android phone, and an access point of another vendor.

Automated checks on every change: linting, unit tests for the backend, a package build with the
OpenWrt SDK, and the QEMU tests.

## 12. Milestones

1. Specification: this document, open questions settled.
2. Guest server: generated FreeRADIUS configuration, tests 2 to 8 pass with a hand-written UCI file.
3. Backend: ubus methods with validation, locking and rollback, tests 9, 11, 12 and 13 pass.
4. Interface: guest list, add, extend, remove, card, settings, status.
5. Roles: ACL groups and the restricted login, test 10 passes.
6. Package: build, installation, upgrade and uninstall, tests 1 and 14 pass. README with screenshots
   that show example data only.
7. Release 0.1.0.
8. 0.2.0: connections, tests 15 to 18 pass.
9. 0.3.0: setup, disconnecting and problems with access points, an audit of the whole code, tests 19 to 25 pass.

A version tag makes the workflow publish the tested package as a GitHub release.

Ideas for later: a card in several languages, a limit on devices per guest.

## 13. Decisions

1. **Separate FreeRADIUS process.** Foreign files stay untouched, and a restart does not affect other
   Wi-Fi logins. The additional memory is about 8 MB (resident size on a 64-bit system).
2. **Clear text password, mode 0600.** The card can be shown again. With only the NT hash it could be
   shown once. The hash would not protect much either: it is enough to log in with MSCHAPv2.
3. **Guests in a second UCI file,** `peaphole_guests`, so the settings can be shared without guest
   passwords. The settings still contain the shared secrets of the access points.
4. **Five words from the EFF short word list,** separated by hyphens. The list has 1296 words. "yo-yo"
   is left out because of its hyphen, so 1295 words give 51.7 bits. EFF publishes its material under
   CC BY 4.0, which allows this with attribution. The attribution is in the README and next to the
   list.
5. **OpenWrt 24.10 only if the same code works.** Tests run on 25.12.
6. **"Services" → "PEAPhole"** with the subpages "Guests" and "Settings".
7. **The repository is named PEAPhole,** as it existed already. The package is `luci-app-peaphole`,
   in the folder of the same name.
