# Shared variables for the base VM scripts.


# Add iso to known kvm ISOs
# sudo cp ~/Downloads/Fedora-Server-dvd-x86_64-45-1.4.iso /var/lib/libvirt/images/
# sudo virsh pool-refresh default
# virsh -c qemu:///system vol-list default
ISO="/var/lib/libvirt/images/Fedora-Server-dvd-x86_64-45-1.4.iso"

# Resolve the correct --os-variant for CentOS Stream 10.
# Try the exact name first; fall back to centos-stream9 if osinfo-db is older.
# osinfo-query os | grep -i fedora
OS_VARIANT="fedora43"

# Set the OS to this, if the OS_VARIANT is not supports.
FALLBACK_OS_VARIANT="fedora-unknown"

VM_NAME="ks_fedora_minimal"
