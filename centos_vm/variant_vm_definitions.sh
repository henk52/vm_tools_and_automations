# Shared variables for the base VM scripts.

# Download from: https://www.centos.org/download/

# Add iso to known kvm ISOs
# sudo cp ~/Downloads/CentOS-Stream-10-latest-x86_64-dvd1.iso /var/lib/libvirt/images/
# sudo virsh pool-refresh default
# virsh -c qemu:///system vol-list default
ISO="/var/lib/libvirt/images/CentOS-Stream-10-latest-x86_64-dvd1.iso"

# Resolve the correct --os-variant for CentOS Stream 10.
# Try the exact name first; fall back to centos-stream9 if osinfo-db is older.
# osinfo-query os | grep -i fedora
OS_VARIANT="centos-stream10"

# Set the OS to this, if the OS_VARIANT is not supports.
FALLBACK_OS_VARIANT="centos-stream10"

VM_NAME="ks_centos_minimal"
