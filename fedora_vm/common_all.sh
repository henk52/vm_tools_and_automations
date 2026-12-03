# Common variables for all the vm scripts.

export LIBVIRT_DEFAULT_URI=qemu:///system

# Directory for cleaned base images. Must be readable by the qemu user (uid 107)
# and carry the virt_image_t SELinux label, so $HOME is not an option.
export BASE_IMAGE_DIR=/var/lib/libvirt/images/base
