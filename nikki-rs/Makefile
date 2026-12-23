include $(TOPDIR)/rules.mk

PKG_NAME:=nikki-rs

PKG_VERSION:=1.0.8
PKG_RELEASE:=3


PKG_LICENSE:=GPL3.0+
PKG_MAINTAINER:=Joseph Mory <morytyann@gmail.com>

include $(INCLUDE_DIR)/package.mk

define Package/nikki-rs
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Transparent Proxy with clash-rs on OpenWrt.
  URL:=https://github.com/nikkinikki-org
  DEPENDS:=+ca-bundle curl +yq +ucode +ucode-mod-fs firewall4 +ip-full +kmod-inet-diag +kmod-nft-socket +kmod-nft-tproxy +kmod-tun +kmod-dummy +clash-rs
endef

define Package/nikki-rs/conffiles
/etc/config/nikki-rs
/etc/nikki-rs/mixin.yaml
/etc/nikki-rs/profiles/default.yaml
/etc/nikki-rs/overrides/general.yaml
/etc/nikki-rs/overrides/dns.yaml
/etc/nikki-rs/overrides/dns2.yaml
/etc/nikki-rs/overrides/proxy-providers.yaml
/etc/nikki-rs/overrides/rule-providers.yaml
/etc/nikki-rs/overrides/listeners.yaml
/etc/nikki-rs/overrides/inbound-providers.yaml
/etc/nikki-rs/overrides/hosts.yaml
/etc/nikki-rs/overrides/geodata.yaml
/etc/nikki-rs/overrides/proxy-groups.yaml
/etc/nikki-rs/overrides/rules.yaml
/etc/nikki-rs/overrides/tun.yaml
/etc/nikki-rs/overrides/sniffer.yaml
/etc/nikki-rs/overrides/custom.yaml
/etc/nikki-rs/nftables/proxy_whitelist.txt
/etc/nikki-rs/nftables/proxy_whitelist6.txt
/etc/nikki-rs/dns/black_filter
/etc/nikki-rs/dns/fake_ip_filter
/etc/nikki-rs/dns/fallback_filter
endef

define Package/nikki-rs/install
	$(INSTALL_DIR) $(1)/etc/nikki-rs
	$(INSTALL_DIR) $(1)/etc/nikki-rs/ucode
	$(INSTALL_DIR) $(1)/etc/nikki-rs/scripts
	$(INSTALL_DIR) $(1)/etc/nikki-rs/schema
	$(INSTALL_DIR) $(1)/etc/nikki-rs/core
	$(INSTALL_DIR) $(1)/etc/nikki-rs/overrides
	$(INSTALL_DIR) $(1)/etc/nikki-rs/backups
	$(INSTALL_DIR) $(1)/etc/nikki-rs/dns
	$(INSTALL_DIR) $(1)/etc/nikki-rs/nftables
	$(INSTALL_DIR) $(1)/etc/nikki-rs/profiles
	$(INSTALL_DIR) $(1)/etc/nikki-rs/subscriptions
	$(INSTALL_DIR) $(1)/etc/nikki-rs/providers
	$(INSTALL_DIR) $(1)/etc/nikki-rs/providers/rule
	$(INSTALL_DIR) $(1)/etc/nikki-rs/providers/proxy
	$(INSTALL_DIR) $(1)/etc/nikki-rs/run
	$(INSTALL_DIR) $(1)/etc/nikki-rs/geodata
	$(INSTALL_DIR) $(1)/etc/nikki-rs/run/providers
	$(INSTALL_DIR) $(1)/etc/nikki-rs/run/providers/rule
	$(INSTALL_DIR) $(1)/etc/nikki-rs/run/providers/proxy

	$(INSTALL_DATA) $(CURDIR)/files/mixin.yaml $(1)/etc/nikki-rs/mixin.yaml
	$(INSTALL_DATA) $(CURDIR)/files/default.yaml $(1)/etc/nikki-rs/profiles/default.yaml

	$(INSTALL_BIN) $(CURDIR)/files/ucode/include.uc $(1)/etc/nikki-rs/ucode/include.uc
	$(INSTALL_BIN) $(CURDIR)/files/ucode/mixin.uc $(1)/etc/nikki-rs/ucode/mixin.uc
	$(INSTALL_BIN) $(CURDIR)/files/ucode/proxy-direct.uc $(1)/etc/nikki-rs/ucode/proxy-direct.uc
	$(INSTALL_BIN) $(CURDIR)/files/ucode/geodata-plan.uc $(1)/etc/nikki-rs/ucode/geodata-plan.uc
	$(INSTALL_BIN) $(CURDIR)/files/ucode/geodata-validate.uc $(1)/etc/nikki-rs/ucode/geodata-validate.uc
	$(INSTALL_BIN) $(CURDIR)/files/ucode/hijack.ut $(1)/etc/nikki-rs/ucode/hijack.ut

	$(INSTALL_BIN) $(CURDIR)/files/scripts/include.sh $(1)/etc/nikki-rs/scripts/include.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/firewall_include.sh $(1)/etc/nikki-rs/scripts/firewall_include.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/watchdog.sh $(1)/etc/nikki-rs/scripts/watchdog.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/debug.sh $(1)/etc/nikki-rs/scripts/debug.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/core-manager.sh $(1)/etc/nikki-rs/scripts/core-manager.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/config-manager.sh $(1)/etc/nikki-rs/scripts/config-manager.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/override-manager.sh $(1)/etc/nikki-rs/scripts/override-manager.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/config-analyzer.sh $(1)/etc/nikki-rs/scripts/config-analyzer.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/config-apply.sh $(1)/etc/nikki-rs/scripts/config-apply.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/settings-manager.sh $(1)/etc/nikki-rs/scripts/settings-manager.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/collections-manager.sh $(1)/etc/nikki-rs/scripts/collections-manager.sh
	$(INSTALL_DATA) $(CURDIR)/files/schema/settings.json $(1)/etc/nikki-rs/schema/settings.json
	$(INSTALL_BIN) $(CURDIR)/files/scripts/rules-manager.sh $(1)/etc/nikki-rs/scripts/rules-manager.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/geodata-manager.sh $(1)/etc/nikki-rs/scripts/geodata-manager.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/subscription-job.sh $(1)/etc/nikki-rs/scripts/subscription-job.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/nikki-rule-targets.sh $(1)/etc/nikki-rs/scripts/nikki-rule-targets.sh
	$(INSTALL_DATA) $(CURDIR)/files/overrides/*.yaml $(1)/etc/nikki-rs/overrides/

	$(INSTALL_DATA) $(CURDIR)/files/dns/black_filter $(1)/etc/nikki-rs/dns/black_filter
	$(INSTALL_DATA) $(CURDIR)/files/dns/fake_ip_filter $(1)/etc/nikki-rs/dns/fake_ip_filter
	$(INSTALL_DATA) $(CURDIR)/files/dns/fallback_filter $(1)/etc/nikki-rs/dns/fallback_filter

	$(INSTALL_DATA) $(CURDIR)/files/nftables/geoip_cn.txt $(1)/etc/nikki-rs/nftables/geoip_cn.txt
	$(INSTALL_DATA) $(CURDIR)/files/nftables/geoip6_cn.txt $(1)/etc/nikki-rs/nftables/geoip6_cn.txt
	$(INSTALL_DATA) $(CURDIR)/files/nftables/proxy_whitelist.txt $(1)/etc/nikki-rs/nftables/proxy_whitelist.txt
	$(INSTALL_DATA) $(CURDIR)/files/nftables/proxy_whitelist6.txt $(1)/etc/nikki-rs/nftables/proxy_whitelist6.txt

	$(INSTALL_DATA) $(CURDIR)/files/rule/* $(1)/etc/nikki-rs/providers/rule/

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) $(CURDIR)/files/nikki-rs.conf $(1)/etc/config/nikki-rs

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) $(CURDIR)/files/nikki-rs.init $(1)/etc/init.d/nikki-rs

	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) $(CURDIR)/files/uci-defaults/firewall.sh $(1)/etc/uci-defaults/99_firewall_nikki-rs
	$(INSTALL_BIN) $(CURDIR)/files/uci-defaults/init.sh $(1)/etc/uci-defaults/99_init_nikki-rs
	$(INSTALL_BIN) $(CURDIR)/files/uci-defaults/migrate.sh $(1)/etc/uci-defaults/99_migrate_nikki-rs

	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) $(CURDIR)/files/nikki-rs.upgrade $(1)/lib/upgrade/keep.d/nikki-rs
endef

define Package/nikki-rs/postrm
#!/bin/sh
if [ -z $${IPKG_INSTROOT} ]; then
	uci -q batch <<-EOF > /dev/null
		del firewall.nikki_rs
		commit firewall
	EOF
fi
endef

define Build/Compile

endef

$(eval $(call BuildPackage,nikki-rs))
