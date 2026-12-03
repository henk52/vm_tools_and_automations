#!/usr/bin/env bash

# Create a headless VM for hosting GitLab runners.
# Installation and configuration run inside the guest via Ansible playbooks
# shipped through cloud-init:
#   - playbooks/gitlab-runner-install.yaml   (run during provisioning)
#   - playbooks/gitlab-runner-register.yaml  (copied into the guest; run per clone)
#
# The runner is not registered during provisioning, so the resulting VM holds
# no GitLab token and is safe to clone with clone_base_vm.sh.

# Example: ./create_gitlab_runner_vm.sh base_fedora_minimal.qcow2 base_gitlab_runner

set -euo pipefail

source "$(dirname "$0")/common_all.sh"
source "$(dirname "$0")/common_base_vm.sh"

SOURCE_QCOW_FILE="${1:-}"
NEW_VM_NAME="${2:-}"

if [[ -z "$NEW_VM_NAME" || -z "$SOURCE_QCOW_FILE" ]]; then
    echo "Usage: $0 <source-qcow-file> <new-vm-name>" >&2
    echo "  <source-qcow-file> may be a full path, or a base image name (as produced by virt_cloud_builder.sh)" >&2
    exit 1
fi

if [[ ! "$NEW_VM_NAME" =~ ^[A-Za-z0-9_-]+$ ]]; then
    echo "ERROR: VM name may only contain letters, digits, '_' and '-'." >&2
    exit 1
fi

if [[ "$SOURCE_QCOW_FILE" == *"/"* ]]; then
    BASE_IMAGE_PATH="${SOURCE_QCOW_FILE/#\~/$HOME}"
elif [[ "$SOURCE_QCOW_FILE" == *.qcow2 ]]; then
    BASE_IMAGE_PATH="${BASE_IMAGE_DIR:?}/${SOURCE_QCOW_FILE}"
else
    BASE_IMAGE_PATH="${BASE_IMAGE_DIR:?}/${SOURCE_QCOW_FILE}.qcow2"
fi

# ── Adjust these variables ──────────────────────────────────────
VCPUS="${VCPUS:-4}"
MEM_MB="${MEM_MB:-8192}"
DISK_PATH="/var/lib/libvirt/images/${NEW_VM_NAME}.qcow2"
CLOUDINIT_ISO="/var/lib/libvirt/images/${NEW_VM_NAME}-cloudinit.iso"
INSTALL_PLAYBOOK="$(dirname "$0")/playbooks/gitlab-runner-install.yaml"
REGISTER_PLAYBOOK="$(dirname "$0")/playbooks/gitlab-runner-register.yaml"

# Verify prerequisites
for cmd in virt-install virsh xorriso qemu-img virt-cat virt-sysprep; do
    command -v "$cmd" &>/dev/null || { echo "ERROR: $cmd not found."; exit 1; }
done
[[ -f "$BASE_IMAGE_PATH" ]] || { echo "ERROR: base image not found: $BASE_IMAGE_PATH (run create_base_vm.sh + virt_cloud_builder.sh first)"; exit 1; }
[[ -f "$INSTALL_PLAYBOOK" ]] || { echo "ERROR: playbook not found: $INSTALL_PLAYBOOK"; exit 1; }
[[ -f "$REGISTER_PLAYBOOK" ]] || { echo "ERROR: playbook not found: $REGISTER_PLAYBOOK"; exit 1; }
if virsh dominfo "$NEW_VM_NAME" &>/dev/null; then
    echo "ERROR: VM '$NEW_VM_NAME' already exists." >&2
    exit 1
fi
set_valid_os_variant

echo "==> Packaging Ansible playbook: $INSTALL_PLAYBOOK"
INSTALL_PLAYBOOK_B64="$(base64 -w0 < "$INSTALL_PLAYBOOK")"
echo "==> Packaging Ansible playbook: $REGISTER_PLAYBOOK"
REGISTER_PLAYBOOK_B64="$(base64 -w0 < "$REGISTER_PLAYBOOK")"

echo "==> Copying base image"
echo "    Source: $BASE_IMAGE_PATH"
echo "    Dest  : $DISK_PATH"
sudo qemu-img convert -p -O qcow2 "$BASE_IMAGE_PATH" "$DISK_PATH"

# ── Build the cloud-init NoCloud seed ISO ───────────────────────
CLOUD_INIT_DIR="$(mktemp -d)"
trap 'rm -rf "$CLOUD_INIT_DIR"' EXIT

cat > "$CLOUD_INIT_DIR/meta-data" <<EOF
instance-id: ${NEW_VM_NAME}
local-hostname: ${NEW_VM_NAME}
EOF

# No secrets in user-data: cloud-init keeps a copy inside the guest and the
# seed ISO stays on the host. Registration happens later, per clone.
cat > "$CLOUD_INIT_DIR/user-data" <<EOF
#cloud-config
write_files:
  - path: /root/gitlab-runner-install.yaml
    encoding: b64
    permissions: '0600'
    content: ${INSTALL_PLAYBOOK_B64}
  - path: /root/gitlab-runner-register.yaml
    encoding: b64
    permissions: '0600'
    content: ${REGISTER_PLAYBOOK_B64}

runcmd:
  - dnf install -y ansible-core python3-libdnf5
  # pipefail so a failed playbook marks cloud-init as failed.
  - bash -o pipefail -c 'ansible-playbook -i localhost, -c local /root/gitlab-runner-install.yaml 2>&1 | tee /var/log/ansible-gitlab-runner-install.log'
  - rm -f /root/gitlab-runner-install.yaml /root/gitlab-runner-register.yaml

power_state:
  mode: poweroff
  condition: true
EOF

mkdir -p "$HOME/tmp"
LOCAL_CLOUDINIT_ISO="$HOME/tmp/${NEW_VM_NAME}-cloudinit.iso"

echo "==> Building cloud-init ISO: $LOCAL_CLOUDINIT_ISO"
xorriso -as genisoimage \
    -output "$LOCAL_CLOUDINIT_ISO" \
    -volid cidata \
    -joliet -rock \
    "$CLOUD_INIT_DIR/user-data" "$CLOUD_INIT_DIR/meta-data"

echo "==> Installing cloud-init ISO into place: $CLOUDINIT_ISO"
sudo cp "$LOCAL_CLOUDINIT_ISO" "$CLOUDINIT_ISO"
rm -f "$LOCAL_CLOUDINIT_ISO"

echo "==> Creating VM: $NEW_VM_NAME"
echo "    Disk     : $DISK_PATH"
echo "    Cloudinit: $CLOUDINIT_ISO"
echo "    OS hint  : $OS_VARIANT"

virt-install \
    --connect      "${LIBVIRT_DEFAULT_URI}" \
    --name         "$NEW_VM_NAME" \
    --vcpus        "$VCPUS" \
    --memory       "$MEM_MB" \
    --os-variant   "$OS_VARIANT" \
    --import \
    --disk         "path=${DISK_PATH},format=qcow2,bus=virtio" \
    --disk         "path=${CLOUDINIT_ISO},device=cdrom" \
    --network      default \
    --graphics     none \
    --console      "pty,target_type=serial" \
    --noautoconsole

echo
echo "==> Waiting for cloud-init to finish provisioning and '$NEW_VM_NAME' to shut off..."
while true; do
    state=$(virsh domstate "$NEW_VM_NAME" 2>/dev/null || echo "unknown")
    [[ "$state" == "shut off" ]] && break
    echo "    VM state: $state, waiting 10s..."
    sleep 10
done

echo "==> Verifying cloud-init completed successfully..."
CLOUD_INIT_RESULT="$(sudo virt-cat -d "$NEW_VM_NAME" /var/lib/cloud/data/result.json 2>/dev/null || true)"
if [[ -z "$CLOUD_INIT_RESULT" ]]; then
    echo "WARNING: could not read cloud-init result.json; inspect with: sudo virt-cat -d $NEW_VM_NAME /var/log/cloud-init-output.log"
elif grep -qE '"errors":[[:space:]]*\[\]' <<< "$CLOUD_INIT_RESULT"; then
    echo "    cloud-init finished with no errors."
else
    echo "WARNING: cloud-init reported errors: $CLOUD_INIT_RESULT"
    echo "         Inspect with: sudo virt-cat -d $NEW_VM_NAME /var/log/ansible-gitlab-runner-install.log"
fi

echo "==> Ansible result (last lines):"
sudo virt-cat -d "$NEW_VM_NAME" /var/log/ansible-gitlab-runner-install.log 2>/dev/null | tail -n 5 || \
    echo "WARNING: could not read /var/log/ansible-gitlab-runner-install.log"

echo "==> Ejecting cloud-init ISO"
virsh change-media "$NEW_VM_NAME" sda --eject --config
sudo rm -f "$CLOUDINIT_ISO"

echo "==> Cleaning VM to be ready for cloning"
sudo virt-sysprep --domain "$NEW_VM_NAME" --operations defaults,-ssh-userdir

echo
echo "Done. Next steps:"
echo "  ./clone_base_vm.sh $NEW_VM_NAME <runner-vm-name> [disk-size-gb]"
echo "  ./run_vm.sh <runner-vm-name>"
echo "  In the clone:"
echo "    sudo ansible-playbook -i localhost, -c local \\"
echo "      /usr/local/share/gitlab-runner/gitlab-runner-register.yaml \\"
echo "      -e gitlab_url=https://gitlab.example.com"
