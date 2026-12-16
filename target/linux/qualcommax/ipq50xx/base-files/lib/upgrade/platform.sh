. /lib/functions/bootconfig.sh

PART_NAME=firmware
REQUIRE_IMAGE_METADATA=1

RAMFS_COPY_BIN='dumpimage fw_printenv fw_setenv head seq'
RAMFS_COPY_DATA='/etc/fw_env.config /var/lock/fw_printenv.lock'

fritzbox_remove_oem_ubi_volumes() {
	remove_oem_ubi_volume avm_filesys_0
	remove_oem_ubi_volume avm_filesys_1
	remove_oem_ubi_volume avm_config
	remove_oem_ubi_volume avm_userdata
}

xiaomi_initramfs_prepare() {
	# Wipe UBI if running initramfs
	[ "$(rootfs_type)" = "tmpfs" ] || return 0

	local rootfs_mtdnum="$( find_mtd_index rootfs )"
	if [ ! "$rootfs_mtdnum" ]; then
		echo "unable to find mtd partition rootfs"
		return 1
	fi

	local kern_mtdnum="$( find_mtd_index ubi_kernel )"
	if [ ! "$kern_mtdnum" ]; then
		echo "unable to find mtd partition ubi_kernel"
		return 1
	fi

	ubidetach -m "$rootfs_mtdnum"
	ubiformat /dev/mtd$rootfs_mtdnum -y

	ubidetach -m "$kern_mtdnum"
	ubiformat /dev/mtd$kern_mtdnum -y
}

remove_oem_ubi_volume() {
	local oem_volume_name="$1"
	local oem_ubivol
	local mtdnum
	local ubidev

	mtdnum=$(find_mtd_index "$CI_UBIPART")
	if [ ! "$mtdnum" ]; then
		return
	fi

	ubidev=$(nand_find_ubi "$CI_UBIPART")
	if [ ! "$ubidev" ]; then
		ubiattach --mtdn="$mtdnum"
		ubidev=$(nand_find_ubi "$CI_UBIPART")
	fi

	if [ "$ubidev" ]; then
		oem_ubivol=$(nand_find_volume "$ubidev" "$oem_volume_name")
		[ "$oem_ubivol" ] && ubirmvol "/dev/$ubidev" --name="$oem_volume_name"
	fi
}

linksys_bootconfig_set_primaryboot() {
	local partname=$1
	local tempfile
	local mtdidx

	mtdidx=$(find_mtd_index "$partname")
	[ ! "$mtdidx" ] && {
		echo "cannot find mtd index for $partname"
		return 1
	}

	# No need to cleanup as files in /tmp will be removed upon reboot
	tempfile=/tmp/mtd"$mtdidx".bin
	dd if=/dev/mtd"$mtdidx" of="$tempfile" bs=1 count=336 2>/dev/null
	[ $? -ne 0 ] || [ ! -f "$tempfile" ]&& {
		echo "failed to create a temp copy of /dev/mtd$mtdidx"
		return 1
	}

	set_bootconfig_primaryboot "$tempfile" "0:HLOS" $2
	[ $? -ne 0 ] && {
		echo "failed to toggle primaryboot on 0:HLOS part"
		return 1
	}
	
	set_bootconfig_primaryboot "$tempfile" "rootfs" $2
	[ $? -ne 0 ] && {
		echo "failed to toggle primaryboot for rootfs part"
		return 1
	}

	mtd write "$tempfile" /dev/mtd"$mtdidx" 2>/dev/null
	[ $? -ne 0 ] && {
		echo "failed to write temp copy back to /dev/mtd$mtdidx"
		return 1
	}
}

linksys_bootconfig_pre_upgrade() {
	local setenv_script="/tmp/fw_env_upgrade"

	CI_UBIPART="rootfs_1"
	boot_part="$(fw_printenv -n boot_part)"
	if [ -n "$UPGRADE_OPT_USE_CURR_PART" ]; then
		CI_UBIPART="rootfs"
	else
		if [ "$boot_part" -eq "1" ]; then
			echo "boot_part 2" >> $setenv_script
			linksys_bootconfig_set_primaryboot "0:bootconfig" 1
			linksys_bootconfig_set_primaryboot "0:bootconfig1" 1
		else
			echo "boot_part 1" >> $setenv_script
			linksys_bootconfig_set_primaryboot "0:bootconfig" 0
			linksys_bootconfig_set_primaryboot "0:bootconfig1" 0
		fi
	fi

	boot_part_ready="$(fw_printenv -n boot_part_ready)"
	if [ "$boot_part_ready" -ne "3" ]; then
		echo "boot_part_ready 3" >> $setenv_script
	fi

	auto_recovery="$(fw_printenv -n auto_recovery)"
	if [ "$auto_recovery" != "yes" ]; then
		echo "auto_recovery yes" >> $setenv_script
	fi

	if [ -f "$setenv_script" ]; then
		fw_setenv -s $setenv_script || {
			echo "failed to update U-Boot environment"
			return 1
		}
	fi
}

linksys_mx_pre_upgrade() {
	local setenv_script="/tmp/fw_env_upgrade"

	CI_UBIPART="rootfs"
	boot_part="$(fw_printenv -n boot_part)"
	if [ -n "$UPGRADE_OPT_USE_CURR_PART" ]; then
		if [ "$boot_part" -eq "2" ]; then
			CI_KERNPART="alt_kernel"
			CI_UBIPART="alt_rootfs"
		fi
	else
		if [ "$boot_part" -eq "1" ]; then
			echo "boot_part 2" >> $setenv_script
			CI_KERNPART="alt_kernel"
			CI_UBIPART="alt_rootfs"
		else
			echo "boot_part 1" >> $setenv_script
		fi
	fi

	boot_part_ready="$(fw_printenv -n boot_part_ready)"
	if [ "$boot_part_ready" -ne "3" ]; then
		echo "boot_part_ready 3" >> $setenv_script
	fi

	auto_recovery="$(fw_printenv -n auto_recovery)"
	if [ "$auto_recovery" != "yes" ]; then
		echo "auto_recovery yes" >> $setenv_script
	fi

	if [ -f "$setenv_script" ]; then
		fw_setenv -s $setenv_script || {
			echo "failed to update U-Boot environment"
			return 1
		}
	fi
}

# AVM FRITZ!Powerline 1240 AX: the kernel goes to fit0, where the boot loader
# loads slot 0 from; the boot loader cannot read UBI, so the root file system
# is the usual UBI volume "rootfs" the kernel finds itself. FRITZ!OS's volumes
# go away; the Powerline chip's firmware and factory PIB, taken from its file
# system, move to UBI volume "plc" first (see /etc/init.d/plc).
avm_fritzpowerline_check_image() {
	local ubidev

	if [ "$(tr -d '\0' < /proc/device-tree/chosen/linux_fs_start)" != 0 ]; then
		echo "The boot loader boots slot 1: set linux_fs_start to 0 in EVA first."
		return 1
	fi
	ubidev=$(nand_find_ubi avm-ubi)
	[ -n "$ubidev" ] && [ -n "$(nand_find_volume $ubidev plc)" ] && return 0
	[ -s /tmp/plc/fw.nvm ] && [ -s /tmp/plc/factory.pib ] && return 0
	echo "The Powerline firmware is not saved yet and FRITZ!OS would be erased:"
	echo "start the plc service (it extracts the firmware) and try again."
	return 1
}

avm_fritzpowerline_pre_upgrade() {
	local ubidev vol

	CI_UBIPART="avm-ubi"
	remove_oem_ubi_volume avm_filesys_0
	remove_oem_ubi_volume avm_filesys_1
	remove_oem_ubi_volume avm_update
	ubidev=$(nand_find_ubi "$CI_UBIPART")
	[ -n "$ubidev" ] || return 1
	[ -n "$(nand_find_volume $ubidev plc)" ] && return 0

	tar -C /tmp/plc -cf /tmp/plc.tar fw.nvm factory.pib || return 1
	ubimkvol /dev/$ubidev -N plc -s 1MiB || return 1
	vol=$(nand_find_volume $ubidev plc)
	ubiupdatevol /dev/$vol /tmp/plc.tar
}

platform_check_image() {
	case "$(board_name)" in
	avm,fritzpowerline-1240ax)
		avm_fritzpowerline_check_image
		;;
	esac
}

platform_pre_upgrade() {
	case "$(board_name)" in
	avm,fritzbox-4050)
		fritzbox_remove_oem_ubi_volumes
		;;
	avm,fritzpowerline-1240ax)
		avm_fritzpowerline_pre_upgrade
		;;
	xiaomi,ax6000)
		xiaomi_initramfs_prepare
		;;
	esac
}

platform_do_upgrade() {
	case "$(board_name)" in
	avm,fritzbox-4050)
		sync
		CI_KERNPART="fit0"
		nand_do_flash_file "$1" || nand_do_upgrade_failed
		CI_KERNPART="fit1"
		nand_do_flash_file "$1" || nand_do_upgrade_failed
		nand_do_upgrade_success
		;;
	avm,fritzpowerline-1240ax)
		CI_UBIPART="avm-ubi"
		CI_KERNPART="fit0"
		nand_do_upgrade "$1"
		;;
	cmcc,mr3000d-ci|\
	cmcc,pz-l8|\
	cmcc,rax3000q|\
	elecom,wrc-x3000gs2|\
	elecom,wrc-x3000gst2|\
	iodata,wn-dax3000gr)
		local delay

		delay=$(fw_printenv bootdelay)
		[ -z "$delay" ] || [ "$delay" -eq "0" ] && \
			fw_setenv bootdelay 3

		elecom_upgrade_prepare

		remove_oem_ubi_volume bt_fw
		remove_oem_ubi_volume ubi_rootfs
		remove_oem_ubi_volume wifi_fw
		nand_do_upgrade "$1"
		;;
	glinet,gl-b3000)
		glinet_do_upgrade "$1"
		;;
	glinet,gl-x2000)
		# The stock UBI fills the whole partition (0 free LEBs) with its
		# own wifi_fw and ubi_rootfs volumes, leaving no room for the
		# OpenWrt rootfs. Drop them before upgrading.
		CI_UBIPART="rootfs"
		remove_oem_ubi_volume ubi_rootfs
		remove_oem_ubi_volume wifi_fw
		glinet_do_upgrade "$1"
		;;
	linksys,mr2000|\
	linksys,mr5500|\
	linksys,mx2000|\
	linksys,mx5500|\
	linksys,spnmx56)
		linksys_mx_pre_upgrade "$1"
		remove_oem_ubi_volume squashfs
		nand_do_upgrade "$1"
		;;
	linksys,mx6200)
		linksys_bootconfig_pre_upgrade "$1"
		remove_oem_ubi_volume ubi_rootfs
		nand_do_upgrade "$1"
		;;
	liteon,wpx8324)
		CI_UBIPART="rootfs"
		remove_oem_ubi_volume ubi_rootfs
		remove_oem_ubi_volume bt_fw
		remove_oem_ubi_volume wifi_fw
		nand_do_upgrade "$1"
		;;
	mercusys,mr80x-v2)
		# A/B: write the inactive slot, then point tp_boot_idx at it.
		# tp_boot_idx=0 boots "rootfs", 1 boots "rootfs_1". primaryboot
		# must stay 0, the stock loader and the button recovery pick the
		# slot by name from tp_boot_idx alone. tp_boot_idx only changes
		# once the new slot is fully written.
		local tp active target newtp primaryboot bcidx bcfile

		# Warn only, flipping primaryboot here would desync the running
		# and the next-boot slot names.
		bcidx=$(find_mtd_index "0:bootconfig")
		if [ -n "$bcidx" ]; then
			bcfile=/tmp/mtd"$bcidx".bin
			dd if=/dev/mtd"$bcidx" of="$bcfile" bs=1 count=336 2>/dev/null
			primaryboot=$(get_bootconfig_primaryboot "$bcfile" "rootfs")
			[ "$primaryboot" = "0" ] || \
				echo "WARNING: primaryboot=$primaryboot (expected 0); slot selection may be inverted"
		fi

		tp=$(fw_printenv -n tp_boot_idx 2>/dev/null)
		case "$tp" in
			1) active="rootfs_1"; target="rootfs";   newtp=0 ;;
			*) active="rootfs";   target="rootfs_1"; newtp=1 ;;
		esac

		if [ -n "$UPGRADE_OPT_USE_CURR_PART" ]; then
			CI_UBIPART="$active"
		else
			CI_UBIPART="$target"
		fi

		remove_oem_ubi_volume ubi_rootfs
		remove_oem_ubi_volume wifi_fw
		remove_oem_ubi_volume bt_fw
		sync
		nand_do_flash_file "$1" || nand_do_upgrade_failed
		if [ -z "$UPGRADE_OPT_USE_CURR_PART" ]; then
			fw_setenv tp_boot_idx "$newtp" || {
				echo "failed to set tp_boot_idx"
				nand_do_upgrade_failed
			}
		fi
		nand_do_upgrade_success
		;;
	tplink,archer-ax55-v1|\
	tplink,eap650-outdoor-v1|\
	tplink,re700x)
		# Dual boot: install into the inactive rootfs/rootfs_1 slot,
		# then point tp_boot_idx at it. The running slot is left
		# untouched as a fallback - if the new image fails to load,
		# TP-Link's U-Boot boots the other slot on its own (only on
		# load failure though: there is no boot counter, a kernel
		# that boots and then crashes is not detected).
		local idx=1
		CI_UBIPART="rootfs_1"
		if grep -q 'ubi.mtd=rootfs_1' /proc/cmdline; then
			idx=0
			CI_UBIPART="rootfs"
		fi
		fw_setenv tp_boot_idx $idx || {
			echo "failed to set tp_boot_idx $idx"
			return 1
		}
		# a slot last written by TP-Link firmware carries extra
		# volumes that would leave no room for ours
		remove_oem_ubi_volume ubi_rootfs
		remove_oem_ubi_volume tp_data
		nand_do_upgrade "$1"
		;;
	ubnt,unifi-6-pro)
		# OpenWrt boots from slot 1, slot 0 (0:HLOS) keeps the
		# signed stock image
		CI_KERNPART="0:HLOS_1"
		CI_ROOTPART="log"
		emmc_do_upgrade "$1"
		;;
	wallys,dr5018s)
		CI_UBIPART="rootfs"
		remove_oem_ubi_volume debug
		remove_oem_ubi_volume ubi_rootfs
		remove_oem_ubi_volume bt_fw
		remove_oem_ubi_volume wifi_fw
		nand_do_upgrade "$1"
		;;
	xiaomi,ax6000|\
	xiaomi,redmi-ax5400)
		# Make sure that UART is enabled
		fw_setenv boot_wait on
		fw_setenv uart_en 1

		# Enforce single partition.
		fw_setenv flag_boot_rootfs 0
		fw_setenv flag_last_success 0
		fw_setenv flag_boot_success 1
		fw_setenv flag_try_sys1_failed 8
		fw_setenv flag_try_sys2_failed 8

		# Kernel and rootfs are placed in 2 different UBI
		CI_KERN_UBIPART="ubi_kernel"
		CI_ROOT_UBIPART="rootfs"
		CI_DATA_UBIPART="rootfs"
		nand_do_upgrade "$1"
		;;
	xunison,exigo-hub-d50-5g|\
	yuncore,ax830|\
	yuncore,ax850|\
	zyxel,scr50axe)
		CI_UBIPART="rootfs"
		remove_oem_ubi_volume ubi_rootfs
		remove_oem_ubi_volume bt_fw
		remove_oem_ubi_volume wifi_fw
		nand_do_upgrade "$1"
		;;
	zte,t5400)
		CI_UBIPART="rootfs"
		nand_do_upgrade "$1"
		;;
	*)
		default_do_upgrade "$1"
		;;
	esac
}

platform_copy_config() {
	case "$(board_name)" in
	ubnt,unifi-6-pro)
		emmc_copy_config
		;;
	esac
}
