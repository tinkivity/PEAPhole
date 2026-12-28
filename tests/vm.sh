#!/bin/bash
# Disposable OpenWrt virtual machines for the tests.
#   tests/vm.sh start          boots a machine that has the dependencies of PEAPhole, but not PEAPhole
#   tests/vm.sh start-clean    boots a machine as downloaded
#   tests/vm.sh ssh [CMD]      a shell on it, or one command
#   tests/vm.sh wait           waits until it answers again, for example after a reboot
#   tests/vm.sh prepare        only downloads and prepares the disk images
#   tests/vm.sh stop           stops it and deletes its disk
# VM_NAME (default: test) and VM_PORT (default: 21000) tell machines apart that run at the same time.
# VM_PORT is the web server, +1 SSH, +2 the guest server (UDP 1822), +3 another RADIUS server (UDP 1812),
# +4 the reports of access points (UDP 1823).
# VM_ARCH is x86_64 or aarch64 (default: like this computer).
set -euo pipefail

VERSION=25.12.7
NAME=${VM_NAME:-test}
PORT=${VM_PORT:-21000}
ARCH=${VM_ARCH:-$(uname -m)}
CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/peaphole-tests
DIR=$(cd "$(dirname "$0")/.." && pwd)/build/vm/$NAME
PACKAGES="openssl-util freeradius3-default freeradius3-mod-eap freeradius3-mod-eap-peap
	freeradius3-mod-eap-mschapv2 freeradius3-mod-mschap freeradius3-mod-files freeradius3-mod-expiration
	freeradius3-mod-linelog ucode-mod-digest ucode-mod-socket"

case $ARCH in
	x86_64)
		TARGET=x86/64
		IMAGE=openwrt-$VERSION-x86-64-generic-ext4-combined.img.gz
		IMAGE_SHA=968ef1e1c9aaa312048a13f175c9fe98de758b304fffa08cb9e61e182fca4821
		;;
	aarch64|arm64)
		ARCH=aarch64
		TARGET=armsr/armv8
		IMAGE=openwrt-$VERSION-armsr-armv8-generic-ext4-rootfs.img.gz
		IMAGE_SHA=fcdb805b1679f9cfaa7924e81ddb50a20d534da76ca8723e26bd670e09ee7277
		KERNEL=openwrt-$VERSION-armsr-armv8-generic-kernel.bin
		KERNEL_SHA=10380bc7e628ab16c5a946894b42739d8ed00eebdb41b963776e14e689ece711
		;;
	*) echo "Unknown architecture $ARCH" >&2; exit 1 ;;
esac

die() { echo "$*" >&2; exit 1; }

router() {
	ssh -p $((PORT + 1)) -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
		-o ConnectTimeout=5 -o ControlMaster=auto -o ControlPath="/tmp/peaphole-vm-$PORT" \
		-o ControlPersist=300 root@127.0.0.1 "$@"
}

fetch() { # FILE SHA256
	[ -f "$CACHE/$1" ] && return
	mkdir -p "$CACHE"
	local part
	part=$(mktemp "$CACHE/$1.XXXXXX")
	curl -fsSL --retry 3 -o "$part" "https://downloads.openwrt.org/releases/$VERSION/targets/$TARGET/$1"
	echo "$2  $part" | sha256sum -c --quiet - || die "$1: wrong checksum"
	mv "$part" "$CACHE/$1"
}

running() { [ -s "$DIR/pid" ] && kill -0 "$(cat "$DIR/pid")" 2>/dev/null; }

boot() { # DISK
	local machine
	if [ "$ARCH" = x86_64 ]; then
		machine=(qemu-system-x86_64 -M q35)
	else
		machine=(qemu-system-aarch64 -M virt -kernel "$CACHE/$KERNEL"
			-append "root=/dev/vda rootwait console=ttyAMA0")
	fi
	if [ -w /dev/kvm ] && [ "$ARCH" = "$(uname -m)" ]; then
		machine+=(-accel kvm -cpu host)
	elif [ "$ARCH" = x86_64 ]; then
		machine+=(-accel "tcg,thread=multi" -cpu max)
	else
		machine+=(-accel "tcg,thread=multi" -cpu cortex-a57)
	fi

	mkdir -p "$DIR"
	"${machine[@]}" -smp 2 -m 256 -display none -monitor none -serial "file:$DIR/console.log" \
		-daemonize -pidfile "$DIR/pid" \
		-drive "file=$1,if=none,id=disk" -device virtio-blk-pci,drive=disk \
		-netdev "user,id=lan,net=192.168.1.0/24,hostfwd=tcp:127.0.0.1:$PORT-192.168.1.1:80,hostfwd=tcp:127.0.0.1:$((PORT + 1))-192.168.1.1:22,hostfwd=udp:127.0.0.1:$((PORT + 2))-192.168.1.1:1822,hostfwd=udp:127.0.0.1:$((PORT + 3))-192.168.1.1:1812,hostfwd=udp:127.0.0.1:$((PORT + 4))-192.168.1.1:1823" \
		-device virtio-net-pci,netdev=lan,romfile= \
		-netdev user,id=wan -device virtio-net-pci,netdev=wan,romfile=

	await
}

# Waits until the web server and SSH answer
await() {
	local end=$((SECONDS + 150))
	until curl -s -m 3 --noproxy '*' -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/cgi-bin/luci/" | grep -q 403 &&
		router true 2>/dev/null; do
		running || die "The machine stopped. See $DIR/console.log"
		[ "$SECONDS" -lt "$end" ] || die "The machine does not answer. See $DIR/console.log"
		sleep 0.5
	done
}

halt() {
	rm -f "/tmp/peaphole-vm-$PORT"
	running || return 0
	kill "$(cat "$DIR/pid")"
	while running; do sleep 0.1; done
	rm -f "$DIR/pid"
}

# The disk as downloaded, and the same with the dependencies installed. Both are only read
prepare_images() {
	fetch "$IMAGE" "$IMAGE_SHA"
	[ -z "${KERNEL:-}" ] || fetch "$KERNEL" "$KERNEL_SHA"
	CLEAN=$CACHE/$VERSION-$ARCH-clean.img
	READY=$CACHE/$VERSION-$ARCH-$(echo "$PACKAGES" | sha256sum | cut -c1-12).qcow2

	if [ ! -f "$CLEAN" ]; then
		# Status 2 is a warning: OpenWrt appends its own data to the compressed image
		gunzip -c "$CACHE/$IMAGE" > "$CLEAN.part" 2>/dev/null || [ $? = 2 ]
		mv "$CLEAN.part" "$CLEAN"
	fi

	if [ "$1" = ready ] && [ ! -f "$READY" ]; then
		mkdir -p "$DIR"
		qemu-img create -q -f qcow2 -b "$CLEAN" -F raw "$DIR/ready.qcow2"
		boot "$DIR/ready.qcow2"
		# The network comes up after the web server, and downloads can fail
		router "n=0
			until apk update >/dev/null && apk add ${PACKAGES//$'\n'/ } >/dev/null; do
				n=\$((n + 1)); [ \$n -lt 10 ] || exit 1; sleep 2
			done
			sync" || die "Cannot install the dependencies"
		router poweroff || true
		for _ in $(seq 100); do running || break; sleep 0.1; done
		halt
		mv "$DIR/ready.qcow2" "$READY"
	fi
}

start() { # clean|ready
	! running || die "Already running"
	prepare_images "$1"
	rm -rf "$DIR"
	mkdir -p "$DIR"
	if [ "$1" = clean ]; then
		qemu-img create -q -f qcow2 -b "$CLEAN" -F raw "$DIR/disk.qcow2"
	else
		qemu-img create -q -f qcow2 -b "$READY" -F qcow2 "$DIR/disk.qcow2"
	fi
	boot "$DIR/disk.qcow2"
	echo "OpenWrt $VERSION ($ARCH) is running: http://127.0.0.1:$PORT"
}

case ${1:-} in
	start) start ready ;;
	start-clean) start clean ;;
	prepare) prepare_images ready ;;
	wait) rm -f "/tmp/peaphole-vm-$PORT"; await ;;
	stop) halt; rm -rf "$DIR" ;;
	ssh) shift; router "$@" ;;
	*) die "usage: tests/vm.sh start | start-clean | ssh [CMD] | wait | prepare | stop" ;;
esac
