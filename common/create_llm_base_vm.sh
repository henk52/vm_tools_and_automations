#!/usr/bin/env bash

# Create a base VM for LLM development.

# Example: ../common/create_llm_base_vm.sh ks_fedora_minimal.qcow2 llm_fedora

# Uses the VM defined in common_base_vm.sh
#  generates an .iso file with the instructions to install the required tools.
#  Then starts the VM and runs the installation via the cloud-init.

set -euo pipefail

source "$(dirname "$0")/common_all.sh"
source "./variant_vm_definitions.sh"

SOURCE_QCOW_FILE="${1:-}"
NEW_VM_NAME="${2:-}"

# Created by the cloud-init "users" block below.
DEV_USER_NAME="llm"

if [[ -z "$NEW_VM_NAME" || -z "$SOURCE_QCOW_FILE" ]]; then
    echo "Usage: $0 <new-vm-name> <source-qcow-file>" >&2
    echo "  <source-qcow-file> may be a full path, or a base image name (as produced by virt-cloud-builder.sh)" >&2
    exit 1
fi

if [[ "$SOURCE_QCOW_FILE" == *"/"* ]]; then
    # Looks like a path (absolute, "~/...", or relative) rather than a bare image name.
    BASE_IMAGE_PATH="${SOURCE_QCOW_FILE/#\~/$HOME}"
elif [[ "$SOURCE_QCOW_FILE" == *.qcow2 ]]; then
    BASE_IMAGE_PATH="${BASE_IMAGE_DIR:?}/${SOURCE_QCOW_FILE}"   # produced by virt-cloud-builder.sh
else
    BASE_IMAGE_PATH="${BASE_IMAGE_DIR:?}/${SOURCE_QCOW_FILE}.qcow2"   # produced by virt-cloud-builder.sh
fi

# ── Adjust these variables ──────────────────────────────────────
LLM_VM_NAME="${NEW_VM_NAME}"
VCPUS=2
MEM_MB=8192
DISK_PATH="/var/lib/libvirt/images/${LLM_VM_NAME}.qcow2"
CLOUDINIT_ISO="/var/lib/libvirt/images/${LLM_VM_NAME}-cloudinit.iso"
LLM_SSH_KEY="$(dirname "$0")/vm_llm"
LLM_SSH_PUB="${LLM_SSH_KEY}.pub"



# Verify prerequisites
for cmd in python3 qemu-img virsh virt-cat virt-install xorriso zip; do
    command -v "$cmd" &>/dev/null || { echo "ERROR: $cmd not found."; exit 1; }
done
[[ -f "$BASE_IMAGE_PATH" ]] || { echo "ERROR: base image not found: $BASE_IMAGE_PATH (run create_base_vm.sh + virt-cloud-builder.sh first)"; exit 1; }

set_valid_os_variant

# Generate a dedicated keypair for the unprivileged "llm" user, if missing.
if [[ ! -f "$LLM_SSH_KEY" ]]; then
    echo "==> Generating SSH keypair for the llm user: $LLM_SSH_KEY"
    ssh-keygen -q -N "" -t ed25519 -f "$LLM_SSH_KEY" -C "llm account for $LLM_VM_NAME"
fi

echo "==> Packaging extra_llm_files for the llm user"
EXTRA_LLM_FILES_DIR="$(dirname "$0")/extra_llm_files"
EXTRA_LLM_FILES_B64="$(cd "$EXTRA_LLM_FILES_DIR" && zip -qr - . | base64 -w0)"

echo "==> Copying base image"
echo "    Source: $BASE_IMAGE_PATH"
echo "    Dest  : $DISK_PATH"
sudo qemu-img convert -p -O qcow2 "$BASE_IMAGE_PATH" "$DISK_PATH"

# ── Build the cloud-init NoCloud seed ISO ───────────────────────
CLOUD_INIT_DIR="$(mktemp -d)"
trap 'rm -rf "$CLOUD_INIT_DIR"' EXIT

cat > "$CLOUD_INIT_DIR/meta-data" <<EOF
instance-id: ${LLM_VM_NAME}
local-hostname: ${LLM_VM_NAME}
EOF

# In-VM provisioning script, run as root by cloud-init runcmd.
# "set -e" stops at the first failed step. cloud-init then records the failure
# in result.json, and the marker files show how far the script got.
PROVISION_MARKER_DIR="/var/lib/vm-provision"
cat > "$CLOUD_INIT_DIR/provision.sh" <<'PROVISION'
#!/usr/bin/env bash
set -euo pipefail

DEV_USER="$1"
MARKER_DIR="$2"
mkdir -p "$MARKER_DIR"
rm -f "$MARKER_DIR"/*

step() { echo "==> [provision] $*"; }

step "Checking internet access (DNS, routing, TLS)"
# Any HTTP response counts as success. Retries cover a slow network start.
for url in https://awscli.amazonaws.com https://dl.k8s.io https://claude.ai https://antigravity.google; do
    curl -sS -o /dev/null --max-time 20 --retry 10 --retry-delay 5 --retry-all-errors \
         --write-out "    HTTP %{http_code} from $url\n" "$url"
done
touch "$MARKER_DIR/network-ok"

WORK_DIR="$(mktemp -d)"
cd "$WORK_DIR"

step "Installing AWS CLI"
curl -fsSL -o awscliv2.zip https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip
unzip -q awscliv2.zip
./aws/install --update
/usr/local/bin/aws --version

step "Installing kubectl"
KUBECTL_VERSION="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
curl -fsSLO "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
curl -fsSLO "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl.sha256"
echo "$(cat kubectl.sha256)  kubectl" | sha256sum --check
install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
/usr/local/bin/kubectl version --client

step "Unpacking extra_llm_files for $DEV_USER"
install -o "$DEV_USER" -g "$DEV_USER" -m 0600 /root/extra_llm_files.zip "/home/$DEV_USER/extra_llm_files.zip"
rm -f /root/extra_llm_files.zip
sudo -u "$DEV_USER" -i bash -c 'unzip -o -q ~/extra_llm_files.zip -d ~ && rm -f ~/extra_llm_files.zip'

step "Installing Claude Code"
sudo -u "$DEV_USER" -i bash -c 'set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash'
sudo -u "$DEV_USER" -i bash -c '~/.local/bin/claude --version'

step "Installing Antigravity CLI"
sudo -u "$DEV_USER" -i bash -c 'set -o pipefail; curl -fsSL https://antigravity.google/cli/install.sh | bash'
sudo -u "$DEV_USER" -i bash -c 'cp ~/.claude/CLAUDE.md ~/.gemini/GEMINI.md'

cd /
rm -rf "$WORK_DIR"
date -Is > "$MARKER_DIR/done"
step "Provisioning finished"
PROVISION
PROVISION_B64="$(base64 -w0 "$CLOUD_INIT_DIR/provision.sh")"

cat > "$CLOUD_INIT_DIR/user-data" <<EOF
#cloud-config

users:
  - name: ${DEV_USER_NAME}
    lock_passwd: true
    shell: /bin/bash
    ssh_authorized_keys:
      - $(cat "$LLM_SSH_PUB")

write_files:
  # Written to /root, not /home/llm: the write-files module runs before the
  # users-groups module creates the "llm" user, so /home/llm doesn't exist
  # yet and "owner: llm:llm" here would fail with "Unknown user or group".
  - path: /root/extra_llm_files.zip
    encoding: b64
    permissions: '0600'
    content: ${EXTRA_LLM_FILES_B64}
  - path: /root/provision.sh
    encoding: b64
    permissions: '0700'
    content: ${PROVISION_B64}

# Install AWS CLI, kubectl, Claude Code and the Antigravity CLI.
# A failure makes cloud-init report an error; power_state still runs.
runcmd:
  - [bash, /root/provision.sh, ${DEV_USER_NAME}, ${PROVISION_MARKER_DIR}]

# Shut down once provisioning is done. The VM gets transferred to another
# system after this, and this lets the build script detect completion the
# same way create_base_vm.sh does for the kickstart install: by polling for
# "shut off" instead of racing to SSH in before cloud-init has finished.
power_state:
  mode: poweroff
  condition: true
EOF

mkdir -p "$HOME/tmp"
LOCAL_CLOUDINIT_ISO="$HOME/tmp/${LLM_VM_NAME}-cloudinit.iso"

echo "==> Building cloud-init ISO: $LOCAL_CLOUDINIT_ISO"
xorriso -as genisoimage \
    -output "$LOCAL_CLOUDINIT_ISO" \
    -volid cidata \
    -joliet -rock \
    "$CLOUD_INIT_DIR/user-data" "$CLOUD_INIT_DIR/meta-data"

echo "==> Installing cloud-init ISO into place: $CLOUDINIT_ISO"
sudo cp "$LOCAL_CLOUDINIT_ISO" "$CLOUDINIT_ISO"
rm -f "$LOCAL_CLOUDINIT_ISO"

echo "==> Creating VM: $LLM_VM_NAME"
echo "    Disk     : $DISK_PATH"
echo "    Cloudinit: $CLOUDINIT_ISO"
echo "    OS hint  : $OS_VARIANT"

virt-install \
    --connect      "${LIBVIRT_DEFAULT_URI}" \
    --name         "$LLM_VM_NAME" \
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
wait_for_vm_shutoff "$LLM_VM_NAME" "${WAIT_TIMEOUT_S:-3600}"

# Read the result straight off the disk (no boot needed). Stops the script
# before sysprep if cloud-init failed or the VM had no internet access.
verify_cloud_init "$LLM_VM_NAME" \
    "${PROVISION_MARKER_DIR}/network-ok" \
    "${PROVISION_MARKER_DIR}/done"

echo "==> eject iso"
virsh change-media $LLM_VM_NAME sda --eject --config

echo "==> clean vm to be ready for cloning"
sudo virt-sysprep --domain "$LLM_VM_NAME" --operations defaults,-ssh-userdir

