$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit_only.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/aosp_base.mk)

# Dynamic partitions (board super: 5 GiB, group db_dynamic_partitions)
PRODUCT_USE_DYNAMIC_PARTITIONS := true

# Shipping API level
PRODUCT_SHIPPING_API_LEVEL := 35

# ART heap sizes for a 2 GB board. Without these, ART falls back to a 16 MB heap and
# system_server dies with OutOfMemoryError as soon as the network is busy
# (seen 2026-11-10: NetworkWatchlistService OOM when Wi-Fi connected -> UI restart).
$(call inherit-product, frameworks/native/build/phone-xhdpi-2048-dalvik-heap.mk)

# Define Product
PRODUCT_NAME := aosp_unoq
PRODUCT_DEVICE := unoq
PRODUCT_BRAND := Arduino
PRODUCT_MODEL := UNO Q
PRODUCT_MANUFACTURER := Qualcomm

# Graphics HALs
PRODUCT_PACKAGES += \
    hwcomposer.drm \
    gralloc.minigbm

# Hardware GLES: Mesa freedreno for the Adreno 702 (cross-built with the NDK from
# external/mesa3d by build-mesa.sh, see mesa/Android.bp). Installed to /vendor/lib64/egl.
PRODUCT_PACKAGES += \
    libEGL_mesa \
    libGLESv1_CM_mesa \
    libGLESv2_mesa \
    libgallium_dri

# Copy Init and Fstab scripts to vendor partition
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/init.unoq.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/hw/init.unoq.rc \
    $(LOCAL_PATH)/fstab.unoq:$(TARGET_COPY_OUT_VENDOR)/etc/fstab.unoq

# Proprietary firmware: only what the QRB2210 (qcm2290 family) uses
# - qcom/qcm2290/: ADSP, modem and Adreno 702 zap shader
# - a702_sqe.fw: Adreno 702 GPU microcode
# - WCN3950 Wi-Fi/BT (from upstream linux-firmware, see proprietary/LICENSES/):
#   ath10k/WCN3990/hw1.0/: board-2.bin + qcm2290/{firmware-5.bin,wlanmdsp.mbn}
#   qcom/qcm2290/wlanmdsp.mbn: WLAN DSP image loaded via the modem (tqftpserv)
#   qca/apbtfw11.tlv + apnv11.bin: Bluetooth patch + NVM. Board DT says qcom,wcn3988-bt,
#   so btqca asks for apbtfw/apnv (seen 2026-11-10 boot). cmbtfw/cmnv (WCN3950 names) kept
#   in case a later DT uses qcom,wcn3950-bt.
PRODUCT_COPY_FILES += \
    $(call find-copy-subdir-files,*,$(LOCAL_PATH)/proprietary/firmware/qcm2290,$(TARGET_COPY_OUT_VENDOR)/firmware/qcom/qcm2290) \
    $(LOCAL_PATH)/proprietary/firmware/a702_sqe.fw:$(TARGET_COPY_OUT_VENDOR)/firmware/a702_sqe.fw \
    $(call find-copy-subdir-files,*,$(LOCAL_PATH)/proprietary/firmware/ath10k,$(TARGET_COPY_OUT_VENDOR)/firmware/ath10k) \
    $(call find-copy-subdir-files,*,$(LOCAL_PATH)/proprietary/firmware/qca,$(TARGET_COPY_OUT_VENDOR)/firmware/qca) \
    $(LOCAL_PATH)/proprietary/firmware/qcom/venus-6.0/venus.mbn:$(TARGET_COPY_OUT_VENDOR)/firmware/qcom/venus-6.0/venus.mbn
DEVICE_MANIFEST_FILE := device/qualcomm/unoq/manifest.xml

# Security HALs (software, bring-up only: no TEE protection)
# keystore2 aborts without a TEE-level KeyMint; vold needs Gatekeeper for /data.
# C++ KeyMint matches AOSP's hal_keymint_default_exec label; also serves
# ISharedSecret + ISecureClock. Gatekeeper ships as a vendor APEX.
PRODUCT_PACKAGES += \
    android.hardware.security.keymint-service \
    com.android.hardware.gatekeeper.nonsecure

# Health HAL: system_server's BatteryService aborts without IHealth/default.
# Board has no battery (/sys/class/power_supply empty); example HAL reports none.
PRODUCT_PACKAGES += \
    android.hardware.health-service.example

# Power HAL: HintManagerService NPEs on null SupportInfo without IPower/default.
PRODUCT_PACKAGES += \
    android.hardware.power-service.example

# Audio HAL (AOSP default AIDL core+effect, stub devices): audioserver
# null-derefs in AudioFlinger::onFirstRef without IModule/default.
PRODUCT_PACKAGES += \
    com.android.hardware.audio

# Audio configs. The APEX ships none of these:
# - effects config missing: effect HAL exits, its onrestart kills audioserver
# - policy config missing: HAL registers no IModule, audioserver waits forever
# - bluetooth module missing: the APEX VINTF declares it, audioserver waits on it
# Any of these blocks AudioService for 80 s and the watchdog kills system_server.
AUDIO_POLICY_DIR := frameworks/av/services/audiopolicy/config
PRODUCT_COPY_FILES += \
    hardware/interfaces/audio/aidl/default/audio_effects_config.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_effects_config.xml \
    $(LOCAL_PATH)/audio/audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_configuration.xml \
    $(LOCAL_PATH)/audio/primary_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/primary_audio_policy_configuration.xml \
    $(AUDIO_POLICY_DIR)/r_submix_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/r_submix_audio_policy_configuration.xml \
    $(AUDIO_POLICY_DIR)/bluetooth_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/bluetooth_audio_policy_configuration.xml \
    $(AUDIO_POLICY_DIR)/usb_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/usb_audio_policy_configuration.xml \
    $(AUDIO_POLICY_DIR)/audio_policy_volumes.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_volumes.xml \
    $(AUDIO_POLICY_DIR)/default_volume_tables.xml:$(TARGET_COPY_OUT_VENDOR)/etc/default_volume_tables.xml \
    $(AUDIO_POLICY_DIR)/surround_sound_configuration_5_0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/surround_sound_configuration_5_0.xml

# USB gadget (configfs, DWC3 4e00000.usb) so adbd comes up over USB
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/init.unoq.usb.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/hw/init.unoq.usb.rc

# adb over TCP on debug builds. The board's only USB-C port runs in host mode (no UDC), so
# USB adb is not available; adbd listens on 5555 once Wi-Fi has an IP. Not on user builds.
ifneq ($(TARGET_BUILD_VARIANT),user)
PRODUCT_PRODUCT_PROPERTIES += \
    persist.adb.tcp.port=5555
endif

# Graphics: GLES = Mesa freedreno on the Adreno 702 GPU (ro.hardware.egl=mesa);
# Vulkan = Turnip (freedreno), real hardware Vulkan on the same GPU; minigbm
# allocator, drm_hwcomposer (KMS). A702 has no geometry/tessellation shaders or
# multiview: GLES 3.1 without AEP, Vulkan 1.0 level 0.
PRODUCT_PACKAGES += \
    android.hardware.graphics.allocator-service.minigbm \
    mapper.minigbm \
    com.android.hardware.graphics.composer.drm_hwcomposer \
    vulkan.freedreno
PRODUCT_VENDOR_PROPERTIES += \
    ro.hardware.egl=mesa \
    ro.hardware.vulkan=freedreno \
    ro.hardware.gralloc=minigbm \
    debug.renderengine.backend=skiaglthreaded \
    debug.hwui.renderer=skiagl \
    ro.opengles.version=196609

TARGET_USES_VULKAN := false
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.vulkan.compute-0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.vulkan.compute.xml \
    frameworks/native/data/etc/android.hardware.vulkan.level-0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.vulkan.level.xml \
    frameworks/native/data/etc/android.hardware.vulkan.version-1_0_3.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.vulkan.version.xml

# minigbm needs its msm backend: the GPU/display DRM driver here is "msm"
$(call soong_config_set,minigbm,platform,msm)
# UBWC off: minigbm allocates linear buffers only (tested with Mesa and the camera HAL's
# CPU-written RGBA preview buffers; UBWC has not been re-validated on Mesa)
$(call soong_config_set,minigbm,msm_disable_ubwc,true)

PRODUCT_VENDOR_PROPERTIES += \
    ro.sf.lcd_density=160

# Launcher3 NPEs on a null AppWidgetManager without this feature (crash loop, blank home).
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.software.app_widgets.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.app_widgets.xml

# Framework overlay: enable the system navigation bar and keep it on the bottom edge.
PRODUCT_PACKAGES += \
    UnoqFrameworkOverlay

# UI density by resolution, see displayconfig/. ro.sf.lcd_density stays as the fallback.
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/displayconfig/display_port_0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/displayconfig/display_port_0.xml

# Runtime side of the same switch: keep minigbm from using UBWC compression.
PRODUCT_VENDOR_PROPERTIES += \
    vendor.minigbm.debug=nocompression

# ---- Kernel modules: built from source by //common:unoq_dist (unoq-kernel's
# unoq-qcm2290 branch + unoq_gki.fragment), copied into device/qualcomm/unoq/kernel/
# by the kernel-build CI stage alongside Image -- same reasoning as hci_uart.ko used
# to get on its own: a static checked-in .ko can silently drift out of vermagic sync
# with whatever kernel is actually flashed, and a hand-written PRODUCT_COPY_FILES
# line per module doesn't give modprobe/depmod a way to resolve load order across
# ~130 modules with real dependency chains (e.g. qcom_q6v5_pas -> qcom_q6v5_common ->
# qcom_mdt_loader/qcom_pil_info/qcom_scm). BOARD_VENDOR_KERNEL_MODULES hands the whole
# list to Soong's prebuilt_kernel_modules, which runs depmod itself and generates
# modules.dep/modules.load/modules.alias with the right ordering.
#
# All of it ships in vendor_dlkm (loaded after /vendor mounts) -- nothing here is in
# the boot chain needed to reach "super" (that's clk/pinctrl/mmc, kept out of this
# fragment's module set and left built into the kernel the normal GKI way).
UNOQ_KERNEL_DIR := $(LOCAL_PATH)/kernel
UNOQ_VENDOR_KERNEL_MODULES := \
    michael_mic.ko regmap-sdw.ko clk-qcom.ko clk-smd-rpm.ko dispcc-qcm2290.ko gcc-qcm2290.ko \
    gcc-sm6115.ko gpucc-qcm2290.ko lpasscc-sm6115.ko qcom-cpufreq-hw.ko qcom-rng.ko cma_heap.ko \
    system_heap.ko bam_dma.ko gpi.ko qcom-scm.ko qcom_tzmem.ko anx7625.ko aux-bridge.ko \
    aux-hpd-bridge.ko display-connector.ko drm_display_helper.ko drm_dp_aux_bus.ko drm_exec.ko \
    drm_gpuvm.ko msm.ko gpu-sched.ko qcom_hwspinlock.ko i2c-qcom-geni.ko pm8941-pwrkey.ko \
    icc-clk.ko icc-smd-rpm.ko qnoc-qcm2290.ko arm_smmu.ko irq-qcom-mpm.ko qcom-apcs-ipc-mailbox.ko \
    qcom-spmi-pmic.ko fastrpc.ko cqhci.ko sdhci-msm.ko ath.ko ath10k_core.ko ath10k_snoc.ko \
    nvmem_qfprom.ko phy-qcom-qmp-combo.ko phy-qcom-qmp-pcie-msm8996.ko phy-qcom-qmp-pcie.ko \
    phy-qcom-qmp-ufs.ko phy-qcom-qmp-usb.ko phy-qcom-qmp-usbc.ko phy-qcom-qusb2.ko \
    pinctrl-lpass-lpi.ko pinctrl-msm.ko pinctrl-qcm2290.ko pinctrl-sm6115-lpass-lpi.ko \
    pinctrl-spmi-gpio.ko pinctrl-spmi-mpp.ko rpmpd.ko qcom-pon.ko reboot-mode.ko \
    syscon-reboot-mode.ko pwrseq-qcom-wcn.ko gpio-regulator.ko qcom_smd-regulator.ko \
    qcom_spmi-regulator.ko qcom_usb_vbus-regulator.ko qcom_common.ko qcom_pil_info.ko \
    qcom_q6v5.ko qcom_q6v5_pas.ko qcom_sysmon.ko qcom_glink.ko qcom_glink_rpm.ko \
    qcom_glink_smem.ko qcom_smd.ko rpmsg_ns.ko rtc-pm8xxx.ko slimbus.ko apr.ko mdt_loader.ko \
    pdr_interface.ko qcom_ice.ko qcom_pd_mapper.ko qcom_pdr_msg.ko qcom_stats.ko qmi_helpers.ko \
    rmtfs_mem.ko rpm-proc.ko smd-rpm.ko smem.ko smp2p.ko smsm.ko socinfo.ko ubwc_config.ko \
    soundwire-bus.ko soundwire-qcom.ko spi-geni-qcom.ko spidev.ko spmi-pmic-arb.ko lmh.ko \
    qcom_tsens.ko qcom_pmic_tcpm.ko qcom-wdt.ko mac80211.ko qrtr-smd.ko qrtr-tun.ko qrtr.ko \
    cfg80211.ko snd-soc-hdmi-codec.ko snd-soc-lpass-macro-common.ko snd-soc-lpass-rx-macro.ko \
    snd-soc-lpass-tx-macro.ko snd-soc-lpass-va-macro.ko snd-soc-pm4125-sdw.ko snd-soc-pm4125.ko \
    snd-soc-wcd-mbhc.ko q6adm.ko q6afe-clocks.ko q6afe-dai.ko q6afe.ko q6apm-dai.ko \
    q6apm-lpass-dais.ko q6asm-dai.ko q6asm.ko q6core.ko q6prm-clocks.ko q6prm.ko q6routing.ko \
    snd-q6apm.ko snd-q6dsp-common.ko snd-soc-qcom-common.ko snd-soc-qcom-sdw.ko snd-soc-sm8250.ko \
    venus-core.ko venus-dec.ko venus-enc.ko \
    hci_uart.ko
BOARD_VENDOR_KERNEL_MODULES += $(addprefix $(UNOQ_KERNEL_DIR)/,$(UNOQ_VENDOR_KERNEL_MODULES))

# Qualcomm userspace for the modem (utils/, own Soong namespace)
PRODUCT_SOONG_NAMESPACES += \
    device/qualcomm/unoq/utils \
    hardware/qcom/wlan/legacy
PRODUCT_PACKAGES += \
    rmtfs \
    tqftpserv \
    qrtr-cfg

# Android Wi-Fi stack: vendor HAL (libwifi-hal-qcom legacy), supplicant, SoftAP.
# wpa_supplicant.conf is a module (hardware/qcom/wlan/legacy/qcwcn/config, AOSP template).
# This template still ships as an Android.mk, which newer platform versions forbid
# including unless this is set (see external/wpa_supplicant_8 wpa_supplicant_conf.mk).
FORCE_USE_ANDROIDMK_FOR_WPA_CONF := true
PRODUCT_PACKAGES += \
    android.hardware.wifi-service \
    wpa_supplicant \
    hostapd \
    libcld80211 \
    wpa_supplicant.conf
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.wifi.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.wifi.xml \
    $(LOCAL_PATH)/wifi/wpa_supplicant_overlay.conf:$(TARGET_COPY_OUT_VENDOR)/etc/wifi/wpa_supplicant_overlay.conf \
    $(LOCAL_PATH)/wifi/p2p_supplicant_overlay.conf:$(TARGET_COPY_OUT_VENDOR)/etc/wifi/p2p_supplicant_overlay.conf
PRODUCT_VENDOR_PROPERTIES += \
    wifi.interface=wlan0
# No MAC address in the board: ath10k picks a random one each boot. wifi_set_mac
# (utils/wifi_set_mac, init.unoq.rc) sets a fixed 02:xx.. made from ro.serialno.
PRODUCT_PACKAGES += \
    wifi_set_mac

# ---- Time ----
# Default timezone IST. The PMIC RTC is read-only to Linux (no allow-set-time in DT),
# so the clock is wrong after power-off until network time (auto_time, on by default)
# syncs over Wi-Fi.
PRODUCT_PRODUCT_PROPERTIES += \
    persist.sys.timezone=Asia/Kolkata

# Audio: media volume starts at maximum (15 of 15 steps). Only used when the volume
# settings are first created (fresh /data); an existing /data keeps its last volume.
PRODUCT_PRODUCT_PROPERTIES += \
    ro.config.media_vol_steps=15 \
    ro.config.media_vol_default=15

# ---- Bluetooth: WCN3988-class BT on UART (kernel hci_uart + btqca load apbtfw/apnv) ----
# AOSP default AIDL HCI HAL: opens hci0 via the HCI user channel (net_bluetooth_mgmt).
# The Bluetooth stack (com.android.bt APEX) comes from aosp_base. A2DP/HFP audio is the
# software path of IModule/bluetooth + IBluetoothAudioProviderFactory in the audio APEX.
PRODUCT_PACKAGES += \
    android.hardware.bluetooth-service.default
# WCN3988 has no unique BD address: btqca leaves hci0 "unconfigured" and the HAL waits
# forever. bt_set_bdaddr (utils/bt_set_bdaddr, init.unoq.rc) sets 02:xx.. from ro.serialno.
PRODUCT_PACKAGES += \
    bt_set_bdaddr
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.bluetooth.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.bluetooth.xml \
    frameworks/native/data/etc/android.hardware.bluetooth_le.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.bluetooth_le.xml
# Every Bluetooth profile defaults to OFF unless its bluetooth.profile.* prop is set
# (A2dpService/HeadsetService.isEnabled). Without these a headset bonds but never
# connects: "getA2dpService(): service is null", ACL drops right away.
PRODUCT_VENDOR_PROPERTIES += \
    bluetooth.profile.a2dp.source.enabled=true \
    bluetooth.profile.avrcp.target.enabled=true \
    bluetooth.profile.hfp.ag.enabled=true
# Phones only send audio, like the profiles above, so they found nothing to connect to and
# dropped the link after ~2 s. Sink + AVRCP controller let a phone play through this board.
# Source and sink together is a supported mode (AOSP car builds use it).
# class_of_device: audio/video, loudspeaker, so phones list the board as an audio device.
# Service bits 52 = 0x34: audio + rendering + object transfer (OPP file sharing).
PRODUCT_VENDOR_PROPERTIES += \
    bluetooth.profile.a2dp.sink.enabled=true \
    bluetooth.profile.avrcp.controller.enabled=true \
    bluetooth.device.class_of_device=52,4,20
# OPP: send and receive files over Bluetooth (Share > Bluetooth).
PRODUCT_VENDOR_PROPERTIES += \
    bluetooth.profile.opp.enabled=true

# ---- Audio features ----
# USB host: UsbService only starts UsbHostManager (USB audio device routing) with this feature.
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.usb.host.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.usb.host.xml \
    frameworks/native/data/etc/android.hardware.audio.output.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.audio.output.xml

# ---- Media codecs: select the AIDL Codec2 HAL (as cuttlefish/Pixel do). Default is "hidl", and
# with no hwservicemanager the HIDL store never registers while the AIDL "software" store is
# registered as an empty stub -> zero codecs (no video record/playback). Tested live 11-12.
PRODUCT_VENDOR_PROPERTIES += \
    media.c2.hal.selection=aidl

# ---- Venus hardware video codec: AIDL V4L2 Codec2 HAL (venus_c2/) + its codec list.
# Needs patches/external/v4l2_codec2 0001 (decoder) + 0002 (encoder): run patches/apply-patches.sh after repo sync.
# Venus modules: init.unoq.rc (insmod), DT child nodes: unoq.dtb video-decoder/encoder.
PRODUCT_SOONG_NAMESPACES += \
    external/v4l2_codec2
PRODUCT_PACKAGES += \
    android.hardware.media.c2-service-v4l2
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/venus_c2/media_codecs_c2.xml:$(TARGET_COPY_OUT_VENDOR)/etc/media_codecs_c2.xml \
    $(LOCAL_PATH)/venus_c2/android.hardware.media.c2-extended-seccomp_policy:$(TARGET_COPY_OUT_VENDOR)/etc/seccomp_policy/android.hardware.media.c2-extended-seccomp_policy
# Encoder (patch 0002): Venus (AR50_LITE) refuses STREAMON above its load limit, so cap the rate
# the HAL budgets for at 1080p30 (screenrecord asks for the 60 Hz display rate). Input surfaces:
# AIDL-only Codec2 needs one selected explicitly, else CCodec::createInputSurface crashes
# (-1 = framework AidlGraphicBufferSource; tested at 1080p with screenrecord, as is 1 = HAL side).
PRODUCT_VENDOR_PROPERTIES += \
    ro.vendor.v4l2_codec2.encoder.max_mbps=244800 \
    debug.stagefright.c2inputsurface=-1

# ---- Camera: USB (UVC) webcams only (kernel uvcvideo built in; MIPI CAMSS not enabled) ----
# AOSP external camera provider, ICameraProvider/external/0 in manifest.xml.
PRODUCT_PACKAGES += \
    android.hardware.camera.provider-V1-external-service
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/camera/external_camera_config.xml:$(TARGET_COPY_OUT_VENDOR)/etc/external_camera_config.xml \
    $(LOCAL_PATH)/camera/media_profiles_V1_0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/media_profiles_V1_0.xml \
    $(LOCAL_PATH)/ueventd.unoq.rc:$(TARGET_COPY_OUT_VENDOR)/etc/ueventd.rc \
    frameworks/native/data/etc/android.hardware.camera.external.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.camera.external.xml

# Bring-up diagnostics: framework crashes to the serial console (init.unoq.rc vendor.crash2kmsg)
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/crash2kmsg.sh:$(TARGET_COPY_OUT_VENDOR)/bin/crash2kmsg.sh

# UI keeper: per-display density + launcher restart (init.unoq.rc vendor.unoq_ui)
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/unoq_ui.sh:$(TARGET_COPY_OUT_VENDOR)/bin/unoq_ui.sh

# Prebuilt GKI kernel Image (built separately by the kernel-build pipeline,
# ramdisk-labs/unoq-kernel). Copies it to $(PRODUCT_OUT)/kernel so
# INSTALLED_KERNEL_TARGET (and the VINTF kernel-config check that depends on
# it) has something to find -- see build/make/core/Makefile.
PRODUCT_COPY_FILES += device/qualcomm/unoq/kernel/Image:kernel
