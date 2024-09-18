# SPDX-License-Identifier: GPL-2.0-or-later

"""Utility file for devices that are based on the sw5100 SoC."""

load(
    "@bazel_skylib//lib:paths.bzl",
    "paths",
)
load(
    "@bazel_skylib//rules:write_file.bzl",
    "write_file",
)
load(
    "//build/bazel_common_rules/dist:dist.bzl",
    "copy_to_dist_dir",
)
load(
    "//build/kernel/kleaf:kernel.bzl",
    "kernel_abi",
    "kernel_build",
    "kernel_build_config",
    "kernel_images",
    "kernel_module_group",
    "kernel_modules_install",
    "kernel_unstripped_modules_archive",
    "merged_kernel_uapi_headers",
)
load(
    "//common:modules.bzl",
    "get_gki_modules_list",
)
load(
    "//private/msm-google:monaco.bzl",
    "monaco_in_tree_modules",
)
load(
    ":bazel/extracted_system_dlkm.bzl",
    "extracted_system_dlkm",
)
load(
    ":bazel/merged_external_kernel_modules_uapi_headers.bzl",
    "merged_external_kernel_modules_uapi_headers",
)
load(
    ":bazel/merged_files_and_string_list.bzl",
    "merged_files_and_string_list",
)
load(
    ":bazel/modules.bzl",
    "SW5100_ADDITIONAL_IN_TREE_MODULES",
    "SW5100_MODULES_EXCLUDE_LIST",
    "SW5100_VENDOR_DLKM_MODULES",
    "SW5100_VENDOR_KERNEL_BOOT_CHARGER_MODULES",
    "SW5100_VENDOR_KERNEL_BOOT_MODULES",
    "SW5100_VENDOR_KERNEL_BOOT_RECOVERY_MODULES",
)
load(
    ":bazel/nocheck_defconfig_fragment.bzl",
    "nocheck_defconfig_fragment",
)

KERNEL_DIR = "private/msm-google"

SW5100_COMMON_EXTERNAL_MODULES = [
    "//private/msm-google-modules/audio:monaco_gki_modules",
    "//private/msm-google-modules/dataipa:monaco_gki_modules",
    "//private/msm-google-modules/datarmnet:monaco_gki_modules",
    "//private/msm-google-modules/datarmnet-ext/wlan:monaco_gki_wlan",
    "//private/msm-google-modules/datarmnet-ext/mem:monaco_gki_rmnet_mem",
    "//private/msm-google-modules/display:monaco_gki_display_drivers",
    "//private/msm-google-modules/graphics:monaco_gki_msm_kgsl",
    "//private/msm-google-modules/mm/hw_fence:monaco_gki_msm_hw_fence",
    "//private/msm-google-modules/mm/msm_ext_display:monaco_gki_msm_ext_display",
    "//private/msm-google-modules/mm/sync_fence:monaco_gki_sync_fence",
    "//private/msm-google-modules/securemsm:monaco_gki_modules",
    "//private/msm-google-modules/video:monaco_gki_video_driver_modules",
    "//private/google-modules/soc/msm/drivers/power/supply/qcom:qcom_battery_modules",
    "//private/google-modules/bms",
    "//private/google-modules/bms/misc:bms-misc",
    "//private/google-modules/display/watch/mcu-offload/mcu_display",
    "//private/google-modules/soc/msm/drivers/soc/qcom/modemsmem",
    "//private/google-modules/nanohub",
    "//private/google-modules/nfc/nxp/snxxx:nfc_modules",
    "//private/google-modules/soc/msm/debug_kinfo",
    "//private/google-modules/soc/msm/drivers/extcon/google:extcon-shim",
    "//private/google-modules/soc/msm/drivers/power/supply/google:google-smblite-hvdcp",
    "//private/google-modules/soc/msm/restart_debug",
    "//private/google-modules/sound/mcu_mic_codec",
]

SW5100_COMMON_EXTERNAL_MODULES_DDK_UAPI_HEADERS = [
    "//private/msm-google-modules/audio:msm_audio_uapi_headers",
    "//private/msm-google-modules/dataipa:msm_dataipa_uapi_headers",
    "//private/msm-google-modules/display:msm_display_uapi_headers",
    "//private/msm-google-modules/securemsm:msm_securemsm_uapi_headers",
    "//private/msm-google-modules/video:msm_video_uapi_headers",
]

# TODO: b/332778427 - [GKI/Internal]: Prevent unnecessary GKI modules from being loaded
#
# Use all GKI modules for now. This needs to be trimmed down.
SW5100_COMMON_GKI_MODULES = get_gki_modules_list("arm64")

def _get_sw5100_in_tree_modules():
    sw5100_modules = []

    for mod in monaco_in_tree_modules:
        if mod not in SW5100_MODULES_EXCLUDE_LIST:
            sw5100_modules.append(mod)

    sw5100_modules.extend(SW5100_ADDITIONAL_IN_TREE_MODULES)

    return sw5100_modules

def _format_modules_blocklist_to_string_list(modules_blocklist):
    output_list = []

    for module in modules_blocklist:
        module_name = paths.basename(module.removesuffix(".ko"))
        output_list.append("blocklist {}".format(module_name))

    return output_list

def define_sw5100_pixel_watch(
        name,
        device_build_config,
        device_defconfig_fragment,
        device_external_modules,
        device_gki_modules,
        device_tree_sources,
        device_vendor_kernel_boot_modules,
        device_vendor_kernel_boot_recovery_modules,
        device_vendor_dlkm_blocklist,
        device_vendor_dlkm_modules,
        dtb_overlays,
        dtbs,
        dtstree_target):
    """Generates the rules to build kernel artifacts for sw5100 based devices.

    This macro generates the rules to compile the kernel, kernel modules,
    devicetree blob, devicetree overlays, and kernel images (e.g. boot.img,
    dtbo.img, vendor_kernel_boot.img, etc).

    The macro also generates the rules to merge the UAPI headers from the GKI
    kernel under common/, the private/msm-google tree and the kernel modules,
    and outputs them as a compressed tarball.

    Finally, the macro also generates the rules to collect all of the
    unstripped kernel modules for debugging purposes in a compressed
    tarball.

    Args:
        name: The name of the device.

        device_build_config: The device-specific build config file.

        device_defconfig_fragment: A device-specific GKI defconfig fragment file.

        device_external_modules: A list containing the device-specific external
            modules.

        device_gki_modules: A device-specific list of GKI modules that is needed
            for the device. This list is concatenated with the SW5100_COMMON_GKI_MODULES
            list.

        device_tree_sources: A label that refers to all of the sources needed
            to compile the devicetree blob and overlays.

        device_vendor_kernel_boot_modules: A list of device-specific kernel modules that
            should be loaded during first stage init. This list is concatenated with the
            following:

            `vendor_kernel_boot_modules.monaco` (file)
            `SW5100_VENDOR_KERNEL_BOOT_MODULES` (list)

        device_vendor_kernel_boot_recovery_modules: A list of device-specific kernel modules
            that should be loaded during first stage init when booting into recovery mode.
            This list is concatenated with the following:

            `vendor_kernel_boot_modules.monaco` (file)
            `SW5100_VENDOR_KERNEL_BOOT_MODULES` (list)
            `device_vendor_kernel_boot_modules` (list)
            `SW5100_VENDOR_KERNEL_BOOT_RECOVERY_MODULES` (list)

        device_vendor_dlkm_blocklist: A list containing the modules
            that should be blocked from being loaded automatically during second
            stage init.

        device_vendor_dlkm_modules: A list containing the device-specific modules
            that should be part of the vendor_dlkm.img. This list is joined with:

            All in-tree modules
            First stage init modules

            All modules not loaded in first stage init that need to be loaded
            after that should be part of this list.

        dtb_overlays: A list of the names of the overlays. The names should
            be relative to the base directory of the devicetree source for the
            device.

        dtbs: A list of the base dtbs for the device. The names should be
            relative to the base directory of the devicetree source for the device.

        dtstree_target: A label referring to the `kernel_dtstree()` target
            for the device-specific devicetree.
    """

    device_name = name
    ext_mods = SW5100_COMMON_EXTERNAL_MODULES + device_external_modules
    gki_mods = SW5100_COMMON_GKI_MODULES + device_gki_modules

    kernel_build_config(
        name = "build.config.sw5100_{}.generated".format(device_name),
        srcs = [
            # do not sort
            "//private/google-modules/soc/msm:build.config.sw5100",
            "//{}:build.config.common".format(KERNEL_DIR),
            "//{}:build.config.aarch64".format(KERNEL_DIR),
            device_build_config,
        ],
    )

    nocheck_defconfig_fragment(
        name = "monaco_gki_fragment_generated",
        base_defconfig_fragment_file = "//private/google-modules/soc/msm:monaco_gki_fragment",
        overlay_defconfig_fragment_files = [
            "//private/google-modules/soc/msm:sw5100_gki_fragment",
        ],
    )

    kernel_build(
        name = "sw5100_{}".format(device_name),
        base_kernel = "//common:kernel_aarch64_download_or_build",
        build_config = ":build.config.sw5100_{}.generated".format(device_name),
        collect_unstripped_modules = True,
        defconfig_fragments = [
            # do not sort
            ":monaco_gki_fragment_generated",
            "//private/google-modules/soc/msm:sw5100_gki_fragment",
            device_defconfig_fragment,
        ],
        dtstree = dtstree_target,
        kconfig_ext = "//private/google-modules/soc/msm:sw5100_kconfig_ext",
        kmi_symbol_list = "//common:android/abi_gki_aarch64_pixel_watch",
        make_goals = [
            "modules",
            "dtbs",
        ],
        module_outs = _get_sw5100_in_tree_modules(),
        outs = dtbs + dtb_overlays,
        srcs = [
            "//{}:kernel_aarch64_sources".format(KERNEL_DIR),
            "//private/google-modules/soc/msm/drivers/power/supply/qcom:qcom_battery_modules.kconfig",
            "//private/google-modules/soc/msm/drivers/power/supply/qcom:qcom_battery_modules.makefile",
            "//private/google-modules/soc/msm:sw5100_sources",
            device_defconfig_fragment,
            device_tree_sources,
        ],
        strip_modules = True,
    )

    kernel_module_group(
        name = "sw5100_{}_ext_modules".format(device_name),
        srcs = ext_mods,
    )

    kernel_modules_install(
        name = "sw5100_{}_modules_install".format(device_name),
        kernel_build = "//private/google-modules/soc/msm:msm_kernel_build",
        kernel_modules = [":sw5100_{}_ext_modules".format(device_name)],
    )

    kernel_unstripped_modules_archive(
        name = "sw5100_{}_unstripped_modules_archive".format(device_name),
        kernel_build = ":sw5100_{}".format(device_name),
        kernel_modules = [":sw5100_{}_ext_modules".format(device_name)],
    )

    merged_kernel_uapi_headers(
        name = "sw5100_{}_merged_kernel_and_in_tree_uapi_headers".format(device_name),
        kernel_build = ":sw5100_{}".format(device_name),
        kernel_modules = [":sw5100_{}_ext_modules".format(device_name)],
    )

    merged_external_kernel_modules_uapi_headers(
        name = "sw5100_{}_merged_kernel_uapi_headers".format(device_name),
        merged_kernel_uapi_headers = ":sw5100_{}_merged_kernel_and_in_tree_uapi_headers".format(device_name),
        external_modules_kernel_uapi_headers = SW5100_COMMON_EXTERNAL_MODULES_DDK_UAPI_HEADERS,
    )

    merged_files_and_string_list(
        name = "vendor_kernel_boot_modules.sw5100_{}-cat".format(device_name),
        merge_files = [
            "//private/google-modules/soc/msm:vendor_kernel_boot_modules.monaco",
        ],
        extra_lines = SW5100_VENDOR_KERNEL_BOOT_MODULES + device_vendor_kernel_boot_modules,
    )

    merged_files_and_string_list(
        name = "vendor_kernel_boot_charger_modules.sw5100_{}-cat".format(device_name),
        merge_files = [
            "//private/google-modules/soc/msm:vendor_kernel_boot_modules.monaco",
            ":vendor_kernel_boot_modules.sw5100_{}-cat".format(device_name),
        ],
        extra_lines = SW5100_VENDOR_KERNEL_BOOT_CHARGER_MODULES,
    )

    merged_files_and_string_list(
        name = "vendor_kernel_boot_recovery_modules.sw5100_{}-cat".format(device_name),
        merge_files = [
            "//private/google-modules/soc/msm:vendor_kernel_boot_modules.monaco",
            ":vendor_kernel_boot_modules.sw5100_{}-cat".format(device_name),
        ],
        extra_lines = SW5100_VENDOR_KERNEL_BOOT_RECOVERY_MODULES +
                      device_vendor_kernel_boot_recovery_modules,
    )

    write_file(
        name = "system_dlkm_modules_list.sw5100_{}-cat".format(device_name),
        out = "system_dlkm_modules_list.concat",
        content = gki_mods,
    )

    write_file(
        name = "sw5100_vendor_dlkm_modules_list",
        out = "vendor_dlkm_modules.sw5100",
        content = ["^kernel/{}".format(module) for module in _get_sw5100_in_tree_modules()] +
                  SW5100_VENDOR_KERNEL_BOOT_MODULES + device_vendor_kernel_boot_modules +
                  SW5100_VENDOR_DLKM_MODULES + device_vendor_dlkm_modules,
    )

    merged_files_and_string_list(
        name = "vendor_dlkm_blocklist.sw5100_{}-cat".format(device_name),
        merge_files = [
            "//private/google-modules/soc/msm:vendor_dlkm.blocklist.monaco",
        ],
        extra_lines = _format_modules_blocklist_to_string_list(device_vendor_dlkm_blocklist),
    )

    kernel_images(
        name = "sw5100_{}_images".format(device_name),
        base_kernel_images = "//common:kernel_aarch64_images_download_or_build",
        build_boot = False,
        build_dtbo = True,
        build_initramfs = True,
        build_system_dlkm = True,
        build_vendor_dlkm = True,
        build_vendor_kernel_boot = True,
        dedup_dlkm_modules = True,
        deps = [
            "//private/google-modules/soc/msm/selinux:file_contexts",
            "//private/google-modules/soc/msm/selinux:system_file_contexts",
        ],
        dtbo_srcs = [":sw5100_{}/".format(device_name) + file for file in dtb_overlays],
        kernel_build = ":sw5100_{}".format(device_name),
        kernel_modules_install = ":sw5100_{}_modules_install".format(device_name),
        modules_list = ":vendor_kernel_boot_modules.sw5100_{}-cat".format(device_name),
        modules_charger_list = ":vendor_kernel_boot_charger_modules.sw5100_{}-cat".format(device_name),
        modules_recovery_list = ":vendor_kernel_boot_recovery_modules.sw5100_{}-cat".format(device_name),
        system_dlkm_modules_list = ":system_dlkm_modules_list.sw5100_{}-cat".format(device_name),
        system_dlkm_props = "//private/google-modules/soc/msm:system_dlkm.props.sw5100",
        vendor_dlkm_modules_blocklist = ":vendor_dlkm_blocklist.sw5100_{}-cat".format(device_name),
        vendor_dlkm_modules_list = ":sw5100_vendor_dlkm_modules_list",
        vendor_dlkm_props = "//private/google-modules/soc/msm:vendor_dlkm.props.sw5100",
    )

    device_dist_targets = [
        ":sw5100_{}".format(device_name),
        ":sw5100_{}_unstripped_modules_archive".format(device_name),
        ":sw5100_{}_merged_kernel_uapi_headers".format(device_name),
        ":sw5100_{}_modules_install".format(device_name),
        ":sw5100_{}_images".format(device_name),
        "//common:kernel_aarch64_download_or_build",
        "//common:kernel_aarch64_headers_download_or_build",
        "//common:kernel_aarch64_gki_artifacts_download_or_build",
    ]

    if len(gki_mods) > 0:
        extracted_system_dlkm(
            name = "sw5100_{}_extracted_system_dlkm".format(device_name),
            gki_modules = [paths.basename(m) for m in gki_mods],
            images = "//common:kernel_aarch64_images_download_or_build",
        )

        device_dist_targets.append("sw5100_{}_extracted_system_dlkm".format(device_name))

    kernel_abi(
        name = "sw5100_{}_abi".format(device_name),
        kernel_build = ":sw5100_{}".format(device_name),
        kernel_modules = [":sw5100_{}_ext_modules".format(device_name)],
        kmi_symbol_list_add_only = True,
        module_grouping = False,
    )

    copy_to_dist_dir(
        name = "sw5100_{}_dist".format(device_name),
        data = device_dist_targets,
        dist_dir = "out/{}/dist".format(device_name),
        flat = True,
        log = "info",
    )
