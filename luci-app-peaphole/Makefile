# SPDX-License-Identifier: Apache-2.0

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-peaphole
PKG_VERSION:=0.3.0
PKG_RELEASE:=1
PKG_MAINTAINER:=tinkivity <https://github.com/tinkivity>
PKG_LICENSE:=Apache-2.0 CC-BY-4.0
PKG_LICENSE_FILES:=root/usr/share/peaphole/words.LICENSE

LUCI_TITLE:=Temporary guest accounts for Wi-Fi with 802.1X
LUCI_URL:=https://github.com/tinkivity/PEAPhole
LUCI_MAINTAINER:=$(PKG_MAINTAINER)
LUCI_PKGARCH:=all
LUCI_DEPENDS:= \
	+luci-base \
	+openssl-util \
	+freeradius3 \
	+freeradius3-mod-eap \
	+freeradius3-mod-eap-mschapv2 \
	+freeradius3-mod-eap-peap \
	+freeradius3-mod-expiration \
	+freeradius3-mod-files \
	+freeradius3-mod-linelog \
	+freeradius3-mod-mschap \
	+ucode-mod-digest \
	+ucode-mod-socket

define Package/luci-app-peaphole/conffiles
/etc/config/peaphole
/etc/config/peaphole_guests
endef

# Settings and guests contain passwords, so they do not stay behind. An upgrade keeps them
define Package/luci-app-peaphole/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || [ "$${PKG_UPGRADE}" = 1 ] || /usr/libexec/peaphole uninstall
exit 0
endef

define Package/luci-app-peaphole/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || /etc/init.d/rpcd reload
exit 0
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
