#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Utilities for Pixel Watch kernel scripts

readonly BAZEL_BUILD=$(! [[ -f build/build.sh  ]] && echo true || echo false)
readonly SCRIPTS_DIR="private/google-modules/soc/msm/scripts"
