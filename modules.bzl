# SPDX-License-Identifier: GPL-2.0-or-later

"""File containing information about kernel modules for sw5100 based devices."""

SW5100_ADDITIONAL_IN_TREE_MODULES = [
    # keep sorted
    "drivers/i2c/i2c-dev.ko",
    "drivers/irqchip/msm_show_resume_irq.ko",
    "drivers/watchdog/softdog.ko",
]

# These modules are not required on sw5100 devices and
# are disabled by the arch/arm64/configs/sw5100.fragment.
SW5100_MODULES_EXCLUDE_LIST = [
    # keep sorted
    "drivers/power/supply/qcom/qpnp-smblite-main.ko",
    "drivers/power/supply/qcom/qti-qbg-main.ko",
    "drivers/remoteproc/qcom_rproc_slate.ko",
    "drivers/rpmsg/qcom_glink_slatecom.ko",
    "drivers/soc/qcom/slate_events_bridge.ko",
    "drivers/soc/qcom/slate_events_bridge_rpmsg.ko",
    "drivers/soc/qcom/slate_rsb.ko",
    "drivers/soc/qcom/slatecom_event.ko",
    "drivers/soc/qcom/slatecom_interface.ko",
    "drivers/soc/qcom/slatecom_rpmsg.ko",
    "drivers/soc/qcom/slatecom_spi.ko",
    "drivers/soc/qcom/slatersb_rpmsg.ko",
]

# This list contains modules that are required for first stage init on all
# sw5100 based platforms, in addition to the modules in
# vendor_kernel_boot_modules.monaco
SW5100_VENDOR_KERNEL_BOOT_MODULES = [
    # keep sorted
    "coresight.ko",
    "gpucc-monaco.ko",
    "mcu_display.ko",
    "msm_drm.ko",
    "msm_kgsl.ko",
    "msm_performance.ko",
    "msm_sysstats.ko",
    "nanohub.ko",
    "panel_event_notifier.ko",
    "qseecom_dlkm.ko",
    "qseecom_proxy.ko",
    "sched-walt.ko",
    "smcinvoke_dlkm.ko",
]

# sw5100 common modules loaded during first stage init when
# booting into recovery mode from vendor_kernel_boot.
SW5100_VENDOR_KERNEL_BOOT_RECOVERY_MODULES = [
    # keep sorted
    "dwc3-msm.ko",
    "eud.ko",
    "google-battery.ko",
    "google-bms.ko",
    "google-charger.ko",
    "google-extcon-shim.ko",
    "gvotable.ko",
    "i2c-msm-geni.ko",
    "logbuffer.ko",
    "msm_gpi.ko",
    "phy-generic.ko",
    "phy-msm-snps-hs.ko",
    "pinctrl-spmi-gpio.ko",
    "qcom-spmi-adc5-gen3.ko",
    "qcom-vadc-common.ko",
    "qcom_ipc_logging.ko",
    "qpnp-power-on.ko",
    "qpnp-smblite-main.ko",
    "qti-qbg-main.ko",
    "sw5100_bms.ko",
]

# sw5100 common modules loaded during first stage init when booting into
# charger mode from vendor_kernel_boot.
SW5100_VENDOR_KERNEL_BOOT_CHARGER_MODULES = [
    # keep sorted
    "google-battery.ko",
    "google-bms.ko",
    "google-charger.ko",
    "gvotable.ko",
    "logbuffer.ko",
    "pinctrl-spmi-gpio.ko",
    "qcom-spmi-adc5-gen3.ko",
    "qcom-vadc-common.ko",
    "qpnp-smblite-main.ko",
    "qti-qbg-main.ko",
    "sw5100_bms.ko",
]
