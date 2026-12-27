# Plan for 0.2.0: who is connected

A proposal. After approval, it becomes part of [SPEC.md](SPEC.md) and this file is deleted.

Statements marked **(verified)** were tried on OpenWrt 25.12.7 with a simulated radio and phone, with the
router itself as the access point.

## Goal

- The guest list shows who is online now, and when the others were last online.
- Every guest has a connection history: when, how long, with which device, through which access point.
- The data is kept in memory only. A reboot of the router deletes it.

## Source of the data

The access point reports sessions to the guest server with RADIUS accounting, a standard that access
points of all brands use. The alternative, asking OpenWrt's own Wi-Fi program, would work only if the
router is the access point.

| Message | When | Tells |
|---|---|---|
| Login accepted or refused | From the guest server itself, without accounting | Guest, device, time, reason |
| Start | The device is connected | Guest, device, access point, network |
| Interim update | Every few minutes | Still connected, duration, data volume |
| Stop | The device has left | Duration, data volume |
| Accounting on, off | The access point starts or stops | All its sessions have ended |

All of them arrive **(verified)**. Findings that shape the design:

- Phones use "anonymous" as their outer name. The guest server must return the real name in its answer.
  The access point then uses it in its reports **(verified)**. It also returns the attribute `Class`
  unchanged **(verified)**, which can carry an ID of the guest. So a new guest with an old name does not
  inherit a history.
- The guest server asks for updates with `Acct-Interim-Interval` **(verified)**. Proposed: 5 minutes.
- The reason for the end is often missing, so it is not shown.
- FreeRADIUS writes the messages with the module `linelog`, a new dependency of about 12 KB.

## What changes for the administrator

- The access point needs a second entry: accounting server, same address and shared secret, port 1823.
- Without it, everything works as before. The page then shows the last login instead of the online status,
  and says why.
- For access points outside of the `lan` zone, the firewall must also allow UDP port 1823.

## User interface

- **Guest list:** a new column with "Online" and the number of devices, "Last online ...", or "Never". It
  refreshes by itself.
- **Connections** (new button for each guest): from, until, duration, device, access point and network, data
  volume, and refused logins, newest first.
- **Device:** the name from the router's DHCP list if there is one, otherwise the hardware address. iPhones
  and Android phones use a random address for each network, so it does not identify a device elsewhere.
- **Remove:** says if the guest is online at the moment.

## Rules

- **Online** means: started or updated, not stopped, and the last report is not older than three intervals
  (15 minutes). So an access point that loses power does not leave guests online forever.
- After a reboot of the router, a device on another access point appears again with its next update.
- The history ends with the guest: removing a guest deletes it.
- Limits: 30 days, 100 connections per guest and 2000 in total, which needs less than 1 MB.
- Names and device addresses come from outside, before anybody has logged in. They are checked and escaped,
  and attempts with unknown names are not stored.

## Backend

- `radiusd.conf.ut`: a listener for accounting, the `linelog` module, `User-Name`, `Class` and
  `Acct-Interim-Interval` in the answer.
- New setting `acct_port`, default 1823.
- New file `sessions.uc`: turns the messages into sessions, and applies the limits.
- `list_guests` gets `online` and `last_online`. New method `get_connections` with the parameter `name`.
- The guest server restarts when guests change. Access points repeat a report that got no answer, so none
  should be lost. A test must confirm this.

## Steps

1. Guest server: accounting, real name and ID in the answer. Tests with simulated reports, including
   line breaks and quotes in names, a wrong shared secret, and a restart in the middle.
2. Backend: sessions, limits, online rule, removal. Unit tests, among them a lost Stop, an access point that
   restarts, and two devices of one guest.
3. Interface: column, connections, texts. Browser tests on a computer and phone size.
4. Roles: access rights, tests for both.
5. Automatic test with a simulated radio and phone, as in the trial, and the test on the OpenWrt One.
6. README, changelog, release 0.2.0.

## Decisions for the owner

1. **What may hosts see?** Proposed: online status and "last online". Only administrators see the history
   with devices, as it shows when guests come and go.
2. **Show refused logins?** Proposed: yes, for existing guests. It answers "my password does not work".
3. **"Disconnect now" and disconnecting on removal?** The standard for it (RFC 5176) works with OpenWrt
   **(verified)**. It needs one more setting on the access point, and brands differ. Proposed: 0.3.0.
