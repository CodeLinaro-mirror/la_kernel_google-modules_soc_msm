#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Update the general symbol list and prepare a suitable commit
# message for AOSP submission.

GKI_KERNEL_DIR="common"
GKI_KERNEL_REMOTE="aosp"
GKI_KERNEL_BRANCH=$(. ${GKI_KERNEL_DIR}/build.config.constants && echo ${BRANCH})
DEVICE_KERNEL_DIR="private/msm-google"
SYMBOL_LIST="android/abi_gki_aarch64_general"
OUT_DIR="out/${GKI_KERNEL_BRANCH}"
DIST_DIR=${OUT_DIR}/dist
VMLINUX_TMP=${OUT_DIR}/private/vmlinux
FOR_AOSP_PUSH_BRANCH="update_symbol_list-delete-after-push"
GKI_MODULES_LIST="android/gki_aarch64_modules"
PREPARE_AOSP_SYMLIST="0"
CONTINUE_AFTER_REBASE="0"
BUG=""
CHANGE_ID=""
AOSP_CUR_BRANCH_OR_SHA1=""
COMMIT_TEXT=""
ARGS=()

function usage() {
  cat <<- EOF
    USAGE: $0 [-p|--prepare-aosp-symlist BUG_NUMBER] [-c|--continue] [--change-id CHANGE_ID]
    -p | --prepare-aosp-symlist BUG_NUMBER   Update the AOSP symbol list in ${GKI_KERNEL_DIR}/
                                             and create a commit with the provided BUG_NUMBER.
    -d | --device DEVICE_NAME                Device to build kernel modules for (e.g. eos, p11).
    -c | --continue                          Continue after a rebase failure
    --change-id CHANGE_ID                    Use this Change-Id when creating the AOSP commit.
EOF
}

# Add a trap to remove the temporary vmlinux in case of an error occurs before
# we finish.
function cleanup_trap() {
  rm -f ${VMLINUX_TMP} ${TMP_LIST} ${COMMIT_TEXT}
  exit $1
}
trap 'cleanup_trap' EXIT

function exit_if_error() {
  if [[ $1 -ne 0 ]]; then
    echo "ERROR: $2: retval=$1" >&2
    exit $1
  fi
}

# Cat the symbol lists together, and sort them.
#
# $1 The final symbol list (included in the list to sort)
# $@ The symbol lists to sort and merge together
function merge_and_sort_symbol_lists {
  # Remove blank lines and comments. Then sort
  TMP_LIST=$(mktemp -t symbol_list.XXXX)
  cat "$@" > ${TMP_LIST}
  sed -i '/^$/d' ${TMP_LIST}
  sed -i '/^#/d' ${TMP_LIST}
  # ensure that `sort` is consistent across different environments and behaves
  # like the sort in the extract_symbols script in the AOSP kernel/build
  # project.
  LC_ALL=en_US.utf8 sort -ubfi ${TMP_LIST} > $1
  rm -f ${TMP_LIST}
}

function verify_aosp_tree {
  if [[ "${PREPARE_AOSP_SYMLIST}" = "0" ]]; then
    return
  fi

  pushd ${GKI_KERNEL_DIR} > /dev/null

  if ! git diff --quiet HEAD; then
    exit_if_error 1 \
    "Found uncommitted changes in ${GKI_KERNEL_DIR}/. Commit your changes before updating the symbol list"
  fi

  if [[ "${CONTINUE_AFTER_REBASE}" = "0" ]]; then
    if git branch | grep "\<${FOR_AOSP_PUSH_BRANCH}\>" > /dev/null 2>&1; then
      echo "The branch '${FOR_AOSP_PUSH_BRANCH}' already exists in ${GKI_KERNEL_DIR}/. Please delete" >&2
      echo "this branch (git branch -D ${FOR_AOSP_PUSH_BRANCH}) before continuing." >&2
      exit 1
    fi

    AOSP_CUR_BRANCH_OR_SHA1=$(git branch --show-current)
    if [[ -z "${AOSP_CUR_BRANCH_OR_SHA1}" ]]; then
      AOSP_CUR_BRANCH_OR_SHA1=$(git log -1 --pretty="format:%H")
    fi
  else
    # Make sure they didn't switch branches when addressing the rebase conflict
    if [[ "${FOR_AOSP_PUSH_BRANCH}" != "$(git branch --show-current)" ]]; then
      exit_if_error 1 \
              "For --continue, you need to be on the branch ${FOR_AOSP_PUSH_BRANCH}"
    fi
  fi

  popd > /dev/null
}

function rebase_to_aosp_tot() {
  local err

  pushd ${GKI_KERNEL_DIR} > /dev/null

  if [[ "${CONTINUE_AFTER_REBASE}" = "0" ]]; then
    git checkout --quiet -b ${FOR_AOSP_PUSH_BRANCH}
  fi

  git fetch --quiet ${GKI_KERNEL_REMOTE} ${GKI_KERNEL_BRANCH} && git rebase FETCH_HEAD
  err=$?
  if [[ "${err}" != "0" ]]; then
    cat <<- EOF >&2
    ERROR: Failed to rebase your ${GKI_KERNEL_DIR}/ change(s) to the ${GKI_KERNEL_REMOTE} ToT.
    To resolve this, please manually resolve the rebase conflicts
    and run: git rebase --continue. Then resume this script
    using the command:

    $0 --prepare-aosp-symlist ${BUG} --continue

    To return to your original tree in ${GKI_KERNEL_DIR}/ after finishing the
    symbol list update, run this git command:

    git checkout ${AOSP_CUR_BRANCH_OR_SHA1}
EOF
    exit 1
  fi

  popd > /dev/null
}

function make_symbol_list_commit_text() {
  COMMIT_TEXT=$(mktemp -t symlist_commit_text.XXXXX)
  echo "ANDROID: GKI: Update the ABI symbol list" > ${COMMIT_TEXT}
  echo >> ${COMMIT_TEXT}
  echo "Update the general symbol list." >> ${COMMIT_TEXT}
  echo >> ${COMMIT_TEXT}
  echo "Bug: ${BUG}" >> ${COMMIT_TEXT}
  if [[ -n "${CHANGE_ID}" ]]; then
    echo "Change-Id: ${CHANGE_ID}" >> ${COMMIT_TEXT}
  fi
}

function commit_symbol_list_update() {
  local commit_ret

  pushd ${GKI_KERNEL_DIR} > /dev/null

  if ! git cat-file -e \
          ${GKI_KERNEL_REMOTE}/${GKI_KERNEL_BRANCH}:${SYMBOL_LIST} \
          > /dev/null 2>&1; then
    git add ${SYMBOL_LIST}
  fi

  git commit --quiet -s -F ${COMMIT_TEXT} -- android/
  commit_ret=$?
  rm -f ${COMMIT_TEXT}

  if ! git diff --quiet ${GKI_KERNEL_REMOTE}/${GKI_KERNEL_BRANCH}..HEAD; then
    if [[ "${commit_ret}" = "0" ]]; then
      echo " An ABI commit in ${GKI_KERNEL_DIR}/ was created for you on the branch ${FOR_AOSP_PUSH_BRANCH}."
    else
      echo " The symbol list is up-to-date."
    fi

    cat <<- EOF
    Please verify your commit(s) before pushing. Here are the steps to perform:

    cd ${GKI_KERNEL_DIR}
    git log --oneline ${FOR_AOSP_PUSH_BRANCH}
    git push ${GKI_KERNEL_REMOTE} ${FOR_AOSP_PUSH_BRANCH:-HEAD}:refs/for/${GKI_KERNEL_BRANCH}

    After pushing your changes to ${GKI_KERNEL_DIR}/, you can delete the temporary
    branch: ${FOR_AOSP_PUSH_BRANCH} using the following commands:

    cd ${GKI_KERNEL_DIR}
    git branch -D ${FOR_AOSP_PUSH_BRANCH}
EOF
  else
    echo " No changes were detected after rebasing to the tip of tree."
  fi

  popd > /dev/null
}

function update_aosp_symlist() {
  local gki_kernel_symlist="${GKI_KERNEL_DIR}/${SYMBOL_LIST}"
  local device_kernel_symlist="${DEVICE_KERNEL_DIR}/${SYMBOL_LIST}"

  rebase_to_aosp_tot

  echo "========================================================"
  echo " Extracting symbols and updating the AOSP Symbol List"

  # First, rollback any symbol list changes in ${GKI_KERNEL_DIR}/ and then
  # regenerate the list based on AOSP ToT and the updated device kernel symbol
  # list. This ensures that we only add symbols needed based on the current
  # changes.
  #
  # Note: we are purposefully not using `--additions-only` in order to avoid
  # adding symbols in the device kernel tree during development that later get
  # removed. To retain symbols in the same way as `--additions-only` does, we
  # are cat'ing the device kernel and ToT ${GKI_KERNEL_DIR}/ symbol lists
  # together when preparing for the AOSP ABI update. This retains all symbols
  # in the aosp version of the device kernel symbol list.
  git -C ${GKI_KERNEL_DIR} show ${GKI_KERNEL_REMOTE}/${GKI_KERNEL_BRANCH}:"${SYMBOL_LIST}" \
    > ${gki_kernel_symlist} 2>/dev/null
  extract_device_symbols 0 "${device_kernel_symlist}"
  merge_and_sort_symbol_lists "${gki_kernel_symlist}" "${device_kernel_symlist}"

  # Create the symbol list commit
  echo "========================================================"
  make_symbol_list_commit_text
  commit_symbol_list_update

  # Rollback to the original branch/commit
  if [[ -n "${AOSP_CUR_BRANCH_OR_SHA1}" ]]; then
    git -C ${GKI_KERNEL_DIR} checkout --quiet ${AOSP_CUR_BRANCH_OR_SHA1}
  fi
}

# Extract and sort the kernel module symbols. We do our own sort in order to
# retain a predictable order when cat'ing the symbol lists in the device kernel
# tree and the ${GKI_KERNEL_DIR}/ tree.
#
# $1 Specifies if --additions-only should be used
# $2 The symbol list to update/create
function extract_device_symbols {
  local clang_version=$(. ${DEVICE_KERNEL_DIR}/build.config.constants && \
    echo $CLANG_VERSION)
  local clang_prebuilt_bin=prebuilts/clang/host/linux-x86/clang-${clang_version}/bin
  local device_kernel_out_dir=${OUT_DIR}/private/
  local additions_only=$1
  local symbol_list=$2

  if [[ "${additions_only}" != "0" ]]; then
    ADD_ONLY_FLAG="--additions-only"
  fi

  echo "========================================================"
  echo " Extracting symbols and updating the symbol list"

  # Need to copy over the vmlinux to be under the same directory as we point
  # extract_symbols to.
  cp ${DIST_DIR}/vmlinux ${VMLINUX_TMP}

  if ! [[ -f "${symbol_list}" ]]; then
    touch ${symbol_list}
  fi

  PATH=${PATH}:${clang_prebuilt_bin}
  build/abi/extract_symbols              \
      --symbol-list ${symbol_list} \
      --skip-module-grouping             \
      ${ADD_ONLY_FLAG}                   \
      --gki-modules ${DIST_DIR}/$(basename ${GKI_MODULES_LIST}) \
      ${device_kernel_out_dir}
  exit_if_error $? "Failed to extract symbols!"

  merge_and_sort_symbol_lists ${symbol_list}

  rm -f ${VMLINUX_TMP}
}

# Build the GKI kernel and device kernel modules with symbol trimming and KMI
# enforcement disabled. This ensures that the binaries can be built without
# newly exported symbols being present in a symbol list.
function build_kernel_binaries() {
  SKIP_MRPROPER=1 \
  BUILD_KERNEL=1 \
  TRIM_NONLISTED_KMI=0 \
  KMI_SYMBOL_LIST_STRICT_MODE=0 \
  DEVICE_KERNEL_BUILD_CONFIG="${DEVICE_KERNEL_BUILD_CONFIG}" \
  private/google-modules/soc/msm/scripts/build_mixed.sh "$@"
  exit_if_error $? "Failed to create mixed build"
}

function read_args() {
  local next
  local device_name

  while [[ $# -gt 0 ]]; do
    next="$1"

    case ${next} in
      -p|--prepare-aosp-symlist)
        PREPARE_AOSP_SYMLIST="1"
        BUG="$2"
        if ! [[ "${BUG}" =~ ^[0-9]+$ ]]; then
          exit_if_error 1 "Bug numbers should be digits."
        fi
        shift
        ;;
      -c|--continue)
        CONTINUE_AFTER_REBASE="1"
        ;;
      --change-id)
        CHANGE_ID="$2"
        if ! [[ "${CHANGE_ID}" =~ ^I[0-9a-f]{40}$ ]]; then
          exit_if_error 1 \
            "Invalid Change-Id. Make sure it starts with 'I' followed by 40 hex characters"
        fi
        shift
        ;;
      -d|--device)
        device_name="$2"
        DEVICE_KERNEL_BUILD_CONFIG="private/devices/google/${device_name}/build.config.${device_name}"
        if ! [[ -f "${DEVICE_KERNEL_BUILD_CONFIG}" ]]; then
          exit_if_error 1 "${device_name} not supported; ${DEVICE_KERNEL_BUILD_CONFIG} not found"
        fi
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        ARGS+=("$1")
        ;;
    esac
    shift
  done

  if [[ "${CONTINUE_AFTER_REBASE}" = "1" && \
          "${PREPARE_AOSP_SYMLIST}" = "0" ]]; then
    echo "ERROR: --prepare-aosp-symlist is required if --continue is set" >&2
    usage
    exit 1
  elif [[ -z "${DEVICE_KERNEL_BUILD_CONFIG}" ]]; then
    echo "ERROR: --device is a required argument" >&2
    usage
    exit 1
  fi
}

read_args "$@"

# read_args() will ensure to store any arguments that should be passed on
# to the build scripts into the $ARGS array. However, this must be done
# outside of read_args() to affect the positional arguments for the invocation
# of this script, and not just the invocation of read_args().
set -- "${ARGS[@]}"

# Verify the aosp tree is in a good state before compiling anything
verify_aosp_tree

if [[ "${CONTINUE_AFTER_REBASE}" = "0" ]]; then
  build_kernel_binaries "$@"
fi

if [[ "${PREPARE_AOSP_SYMLIST}" != "0" ]]; then
  update_aosp_symlist "$@"
else
  extract_device_symbols 1 "${DEVICE_KERNEL_DIR}/${SYMBOL_LIST}"
  merge_and_sort_symbol_lists "${GKI_KERNEL_DIR}/${SYMBOL_LIST}" \
    "${DEVICE_KERNEL_DIR}/${SYMBOL_LIST}"

  echo "========================================================"
  echo " The symbol list has been updated locally in ${GKI_KERNEL_DIR}/ and ${DEVICE_KERNEL_DIR}/."
  echo " Compiling with BUILD_KERNEL=1 is now required until"
  echo " the new symbol(s) are merged."
fi
