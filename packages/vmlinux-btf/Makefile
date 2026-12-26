# SPDX-License-Identifier: GPL-2.0-only
#
# Detached kernel BTF (vmlinux) for CO-RE eBPF programs (dae, honk) on
# platforms whose bootloader caps uncompressed kernel Image size (e.g.
# Realtek RTL9617C 16 MiB window) so CONFIG_DEBUG_INFO_BTF cannot be built
# into the kernel image itself.

include $(TOPDIR)/rules.mk

PKG_NAME:=vmlinux-btf
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/kernel.mk

PKG_VERSION:=$(if $(LINUX_VERSION),$(LINUX_VERSION),0)
PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)

include $(INCLUDE_DIR)/package.mk

define Package/vmlinux-btf
  SECTION:=kernel
  CATEGORY:=Kernel
  TITLE:=Detached kernel BTF (vmlinux) for CO-RE eBPF programs
  URL:=https://github.com/daeuniverse/openwrt-packages
  DEPENDS:=@aarch64 +kmod-sched-bpf
endef

define Package/vmlinux-btf/description
  Detached BTF blob built from the target kernel headers and .config via
  pahole, installed at /usr/lib/debug/boot/vmlinux and
  /usr/lib/debug/boot/vmlinux-<release> so CO-RE eBPF programs (dae, honk)
  work without inflating the uncompressed kernel Image with .BTF.
endef

define Build/Prepare
	rm -rf $(PKG_BUILD_DIR)
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) $(CURDIR)/src/Kbuild $(CURDIR)/src/shadow_btf_*.c $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(KERNEL_MAKE) M="$(PKG_BUILD_DIR)" shadow_btf_core.o
	$(KERNEL_MAKE) M="$(PKG_BUILD_DIR)" shadow_btf_modules.o || \
		{ echo "vmlinux-btf: optional shadow_btf_modules.o skipped (non-fatal)"; rm -f "$(PKG_BUILD_DIR)/shadow_btf_modules.o"; }
	$(KERNEL_MAKE) M="$(PKG_BUILD_DIR)" shadow_btf_private.o || \
		{ echo "vmlinux-btf: optional shadow_btf_private.o skipped (non-fatal)"; rm -f "$(PKG_BUILD_DIR)/shadow_btf_private.o"; }
	$(SHELL) $(CURDIR)/files/build-btf.sh \
		"$(KERNEL_CROSS)" "$(PKG_BUILD_DIR)"
endef

define Package/vmlinux-btf/install
	$(SHELL) $(CURDIR)/files/install-btf.sh \
		"$(LINUX_DIR)" "$(PKG_BUILD_DIR)" "$(1)" "$(PKG_VERSION)"
endef

$(eval $(call BuildPackage,vmlinux-btf))
