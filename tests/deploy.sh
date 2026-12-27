#!/bin/sh
# Copies the app to a router without building a package. For development only. Keeps its settings.
#   tests/deploy.sh SSH_COMMAND...    for example: tests/deploy.sh tests/vm.sh ssh
set -eu
cd "$(dirname "$0")/.."
tar --owner=0 --group=0 --mode=u=rwX,go=rX -C luci-app-peaphole -cf - root htdocs | "$@" '
	set -e
	rm -rf /tmp/deploy
	mkdir /tmp/deploy
	tar -C /tmp/deploy -xf -
	[ ! -e /etc/config/peaphole ] || rm /tmp/deploy/root/etc/config/peaphole
	tar -C /tmp/deploy/root -cf - . | tar -C / -xf -
	tar -C /tmp/deploy/htdocs -cf - . | tar -C /www -xf -
	rm -rf /tmp/deploy
	sh /etc/uci-defaults/80_peaphole
	rm -f /etc/uci-defaults/80_peaphole
	/etc/init.d/peaphole enable
	rm -rf /tmp/luci-indexcache.* /tmp/luci-modulecache
	/etc/init.d/rpcd reload
	sleep 1
	ubus -t 30 wait_for luci.peaphole'
