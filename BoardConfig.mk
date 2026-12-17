# Hardware Architecture for Qualcomm QRB2210
TARGET_ARCH := arm64
TARGET_ARCH_VARIANT := armv8-a
TARGET_CPU_ABI := arm64-v8a
TARGET_CPU_VARIANT := generic

TARGET_2ND_ARCH := arm
TARGET_2ND_ARCH_VARIANT := armv7-a-neon
TARGET_2ND_CPU_ABI := armeabi-v7a
TARGET_2ND_CPU_VARIANT := generic

# Graphics / GPU: Mesa freedreno ships as prebuilts (mesa/Android.bp), drm_hwcomposer and
# minigbm are selected in device.mk. No BoardConfig variables are needed.

# Partitions: match the board's super (mmcblk0p68), per lpdump 2026-11-03
BOARD_FLASH_BLOCK_SIZE := 4096

# Boot image. The actual kernel wiring is device.mk's PRODUCT_COPY_FILES entry for
# kernel/Image -- TARGET_PREBUILT_KERNEL is not a real AOSP build variable (no
# references anywhere in build/make/core). Partition size covers the ~42 MB GKI
# Image with headroom; header v2 keeps a plain monolithic boot.img (no vendor_boot).
BOARD_BOOTIMAGE_PARTITION_SIZE := 67108864
BOARD_BOOT_HEADER_VERSION := 2

# Board is non-A/B: plain partition names, 2 metadata slots, no _a/_b groups
AB_OTA_UPDATER := false

# /metadata partition (fstab first_stage_mount) needs the /metadata mountpoint in system root
BOARD_USES_METADATA_PARTITION := true

BOARD_SUPER_PARTITION_SIZE := 5368709120
BOARD_SUPER_PARTITION_GROUPS := db_dynamic_partitions
BOARD_DB_DYNAMIC_PARTITIONS_SIZE := 5364514816
BOARD_DB_DYNAMIC_PARTITIONS_PARTITION_LIST := system vendor system_ext product system_dlkm vendor_dlkm
BOARD_BUILD_SUPER_IMAGE_BY_DEFAULT := true

BOARD_SYSTEMIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_VENDORIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_SYSTEM_EXTIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_PRODUCTIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_SYSTEM_DLKMIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_VENDOR_DLKMIMAGE_FILE_SYSTEM_TYPE := erofs

BOARD_USERDATAIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_USERDATAIMAGE_PARTITION_SIZE := 8589934592

TARGET_COPY_OUT_VENDOR := vendor
TARGET_COPY_OUT_SYSTEM_EXT := system_ext
TARGET_COPY_OUT_PRODUCT := product
TARGET_COPY_OUT_SYSTEM_DLKM := system_dlkm
TARGET_COPY_OUT_VENDOR_DLKM := vendor_dlkm

# Device SELinux policy (bring-up)
BOARD_VENDOR_SEPOLICY_DIRS += device/qualcomm/unoq/sepolicy

# msm.ko is copied to vendor via PRODUCT_COPY_FILES (bring-up)
BUILD_BROKEN_ELF_PREBUILT_PRODUCT_COPY_FILES := true

# Wi-Fi (WCN3950, upstream ath10k over nl80211), same as Arduino's imola tree
WPA_SUPPLICANT_VERSION := VER_0_8_X
BOARD_WPA_SUPPLICANT_DRIVER := NL80211
BOARD_HOSTAPD_DRIVER := NL80211
BOARD_WLAN_DEVICE := qcwcn
