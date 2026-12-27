#!/bin/bash
# Builds a package for tests on a computer that cannot run the OpenWrt SDK, which is x86-64 only.
#   tests/build-package.sh VERSION OUTPUT.apk
# It follows include/package-pack.mk of OpenWrt 25.12. Releases are built with the SDK, see
# .github/workflows/ci.yml. Needs Docker, for the apk tool of Alpine Linux.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=luci-app-peaphole
VERSION=$1
OUTPUT=$2
WORK=$(mktemp -d)
FILES=$WORK/files
LISTS=$FILES/lib/apk/packages

# section NAME: the text of "define Package/luci-app-peaphole/NAME" in the Makefile
section() { sed -n "/^define Package\/$NAME\/$1\$/,/^endef/p" "$NAME/Makefile" | sed '1d;$d;/^#!/d;s/\$\$/$/g'; }

mkdir -p "$FILES/www" "$LISTS"
cp -R "$NAME/root/." "$FILES"
cp -R "$NAME/htdocs/." "$FILES/www"
section conffiles > "$LISTS/$NAME.conffiles"
while read -r file; do
	[ ! -f "$FILES$file" ] || echo "$file $(sha256sum "$FILES$file" | cut -d' ' -f1)"
done < "$LISTS/$NAME.conffiles" > "$LISTS/$NAME.conffiles_static"
(cd "$FILES" && find . -type f,l -printf '/%P\n' | sort) > "$WORK/list"
mv "$WORK/list" "$LISTS/$NAME.list"

common='[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-app-peaphole"'
postinst="$common
add_group_and_user
default_postinst
[ -n \"\${IPKG_INSTROOT}\" ] || {
	rm -f /tmp/luci-indexcache.*
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/rpcd reload 2>/dev/null
	exit 0
}"
printf '#!/bin/sh\n%s\n' "$postinst" > "$WORK/post-install"
printf '#!/bin/sh\nexport PKG_UPGRADE=1\n%s\n' "$postinst" > "$WORK/post-upgrade"
printf '#!/bin/sh\n%s\ndefault_prerm\n%s\n' "$common" "$(section prerm)" > "$WORK/pre-deinstall"
printf '#!/bin/sh\n%s\n' "$(section postrm)" > "$WORK/post-deinstall"

depends=$(sed -n '/^LUCI_DEPENDS/,/[^\\]$/p' "$NAME/Makefile" | grep -o '+[a-z0-9-]*' | tr -d + | tr '\n' ' ')
tar -C "$WORK" -cf - . | docker run --rm -i alpine:3.23 sh -c "
	mkdir /work && cd /work && tar -xf - && chown -R root:root . && chmod -R u=rwX,go=rX files &&
	apk mkpkg --info 'name:$NAME' --info 'version:$VERSION' --info 'arch:noarch' --info 'license:Apache-2.0' \
		--info 'description:Test build' --info 'depends:libc $depends' \
		--script post-install:post-install --script post-upgrade:post-upgrade \
		--script pre-deinstall:pre-deinstall --script post-deinstall:post-deinstall \
		--files files --output /package.apk >&2 && cat /package.apk" > "$OUTPUT.part"
mv "$OUTPUT.part" "$OUTPUT"
