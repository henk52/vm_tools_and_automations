# Common variables for all the vm scripts.

export LIBVIRT_DEFAULT_URI=qemu:///system


export DISK_BASE_PATH='/var/lib/libvirt/images'

# Directory for cleaned base images. Must be readable by the qemu user (uid 107)
# and carry the virt_image_t SELinux label, so $HOME is not an option.
export BASE_IMAGE_DIR="${DISK_BASE_PATH}/base"


# ---------------------------------------------------------------------------------------------------------------
#                     F U N C T I O N S
# ---------------------------------------------------------------------------------------------------------------


function set_valid_os_variant() {
    if ! osinfo-query os short-id="$OS_VARIANT" &>/dev/null 2>&1; then
        echo "WARNING: osinfo-db does not know '$OS_VARIANT'; falling back to ${FALLBACK_OS_VARIANT}"
        echo "         Run: sudo osinfo-db-import --local \$(osinfo-db-tools --version) to update."
        OS_VARIANT="${FALLBACK_OS_VARIANT}"
    fi
}


# Waits until a cloud-init provisioned VM powers itself off (cloud-init
# "power_state"). Returns 1 after timeout_s seconds (default 3600).
function wait_for_vm_shutoff() {
    local vm="$1" timeout_s="${2:-3600}" start=$SECONDS state
    echo "==> Waiting for '$vm' to finish provisioning and shut off (timeout ${timeout_s}s)..."
    echo "    Watch progress with: virsh console $vm"
    while true; do
        state="$(virsh domstate "$vm" 2>/dev/null || echo "unknown")"
        if [[ "$state" == "shut off" ]]; then
            echo "==> Installation complete."
            return 0
        fi
        if (( SECONDS - start >= timeout_s )); then
            echo "ERROR: '$vm' still '$state' after ${timeout_s}s." >&2
            echo "       Inspect with: virsh console $vm" >&2
            echo "       or: virsh destroy $vm && sudo virt-cat -d $vm /var/log/cloud-init-output.log" >&2
            return 1
        fi
        echo "    VM state: $state ($((SECONDS - start))s) - waiting 10s..."
        sleep 10
    done
}

# Verifies, from the disk of the shut-off VM, that cloud-init reported no
# errors and that every given marker file exists. Prints the tail of
# cloud-init-output.log and returns 1 on failure.
# Usage: verify_cloud_init <vm> [marker-file ...]
function verify_cloud_init() {
    local vm="$1" result marker failed=0
    shift
    echo "==> Verifying cloud-init result for '$vm'..."

    result="$(sudo virt-cat -d "$vm" /var/lib/cloud/data/result.json 2>/dev/null || true)"
    if [[ -z "$result" ]]; then
        echo "ERROR: /var/lib/cloud/data/result.json missing; cloud-init did not finish." >&2
        failed=1
    elif ! python3 -c '
import json, sys
errors = json.load(sys.stdin)["v1"]["errors"]
for error in errors:
    print("ERROR: cloud-init:", error, file=sys.stderr)
sys.exit(1 if errors else 0)' <<< "$result"; then
        failed=1
    fi

    for marker in "$@"; do
        if sudo virt-cat -d "$vm" "$marker" &>/dev/null; then
            echo "    found marker $marker"
        else
            echo "ERROR: marker $marker missing in '$vm'." >&2
            failed=1
        fi
    done

    if (( failed )); then
        echo "    Last lines of /var/log/cloud-init-output.log:" >&2
        sudo virt-cat -d "$vm" /var/log/cloud-init-output.log 2>/dev/null | tail -n 40 >&2 || true
        return 1
    fi
    echo "    cloud-init finished with no errors."
}
