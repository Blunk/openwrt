#
# SPDX-License-Identifier: GPL-2.0-only
#

include $(TOPDIR)/rules.mk

PKG_NAME:=fritz-plc
PKG_VERSION:=1
PKG_RELEASE:=1

PKG_MAINTAINER:=FleetWRT <noreply@makeclean.org>
PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

define Package/fritz-plc
  SECTION:=net
  CATEGORY:=Network
  TITLE:=AVM FRITZ!Powerline QCA7500 host-boot
  DEPENDS:=+open-plc-utils +open-plc-utils-plchost +open-plc-utils-modpib +open-plc-utils-plctool
  PKGARCH:=all
endef

define Package/fritz-plc/description
  Host-boots the flashless QCA7500 powerline chip on AVM FRITZ!Powerline
  devices (e.g. the FRITZ!Powerline 1240 AX): serves the firmware and PIB
  read from the device's own flash to the chip with plchost, drives the
  powerline LED, handles Connect-button HomePlug AV pairing and keeps the
  paired PIB across sysupgrades. No proprietary firmware is shipped.
endef

define Build/Prepare
endef

define Build/Compile
endef

define Package/fritz-plc/install
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/plc $(1)/etc/init.d/plc
	$(INSTALL_DIR) $(1)/etc/rc.wps
	$(INSTALL_BIN) ./files/etc/rc.wps/30-plc $(1)/etc/rc.wps/30-plc
	$(INSTALL_DIR) $(1)/usr/libexec
	$(INSTALL_BIN) ./files/usr/libexec/plc-host $(1)/usr/libexec/plc-host
	$(INSTALL_BIN) ./files/usr/libexec/plc-monitor $(1)/usr/libexec/plc-monitor
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) ./files/lib/upgrade/keep.d/plc $(1)/lib/upgrade/keep.d/plc
endef

$(eval $(call BuildPackage,fritz-plc))
