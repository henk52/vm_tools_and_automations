# Fedora VM

#### Base image creation

- sudo ../common/create_base_vm.sh
  - ../common/destroy_base_vm.sh
- ../common/virt_cloud_builder.sh ks_fedora_minimal base_fedora_minimal
  - sudo rm /var/lib/libvirt/images/base/base_fedora_minimal.qcow2


#### GUI VM creation

- ./create_dev_gui_vm.sh base_fedora_minimal.qcow2 base_dev_gui
  - ~32 min
  - ./destroy_base_vm.sh base_dev_gui
- ./clone_base_vm.sh base_dev_gui gui_vm [disk-size-gb]
  - Disk size defaults to the base VM disk size; root LV is grown with virt-resize (needs guestfs-tools)
- ./run_vm.sh gui_vm
  - ./destroy_base_vm.sh gui_vm
  - ssh -i vm_devops -o IdentitiesOnly=yes devops@192.168.122.73
- ./sync_to_vm.sh extra_llm_files 192.168.122.73 test


#### LLM VM Creation

- ../common/create_llm_base_vm.sh base_fedora_minimal.qcow2 base_llm
  - Fails if cloud-init reports errors or the VM has no internet access.
  - Wait timeout: `WAIT_TIMEOUT_S` (default 3600).
  - Provisioning log in the VM: `sudo virt-cat -d base_llm /var/log/cloud-init-output.log`
- ../common/clone_base_vm.sh base_llm llm_vm
- ../common/run_vm.sh llm_vm
- virsh -c qemu:///system domifaddr llm_vm

sudo usermod -aG libvirt hck

Required on Fedora45 to allow the vm to ping 8.8.8.8
sudo iptables -I DOCKER-USER -i virbr0 -j ACCEPT
sudo iptables -I DOCKER-USER -o virbr0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT


### GitLab runner VM

- ./create_gitlab_runner_vm.sh base_fedora_minimal.qcow2 base_gitlab_runner
  - Headless. Installs GitLab Runner (docker executor on rootless Podman) via playbooks/gitlab-runner-install.yaml.
  - No runner token in the image. Safe to clone.
  - Override resources with `VCPUS=8 MEM_MB=16384 ./create_gitlab_runner_vm.sh ...`
- ./clone_base_vm.sh base_gitlab_runner runner_01 [disk-size-gb]
- ./run_vm.sh runner_01
- Register inside the clone. Token (glrt-...) from GitLab Settings > CI/CD > Runners > New runner. Prompted, or read from `GITLAB_RUNNER_TOKEN`.

```bash
sudo ansible-playbook -i localhost, -c local \
  /usr/local/share/gitlab-runner/gitlab-runner-register.yaml \
  -e gitlab_url=https://gitlab.example.com
```

- virsh -c qemu:///system domifaddr gui_vm

- virsh -c qemu:///system list --all
- virsh -c qemu:///system vol-list default

### Pre-req

- sudo dnf install virt-install virt-customize

```bash
sudo cp ~/Downloads/Fedora-Server-dvd-x86_64-45-1.4.iso /var/lib/libvirt/images/Fedora-Server-dvd-x86_64-45-1.4.iso
sudo chmod 0644 /var/lib/libvirt/images/Fedora-Server-dvd-x86_64-45-1.4.iso
```


## Temporary design

- Be able to run a Minimal gnome environment
- access via ssh -x
- access via Remmina

### Gnome VM
- Add graphics support to the VM
- How to autoinstall the playbook on a new vm, cloud-init?
- zsh

### Security

#### Remina security

Mitigations

- Disable clipboard, shared folders, printer, audio and USB redirection.
- Keep Remmina and FreeRDP updated.
- Run Remmina as a Flatpak or under a separate user to limit damage.


- ssh -i vm_devops -o IdentitiesOnly=yes devops@192.168.122.155

## Troubleshooting



This is the Live ISO problem I mentioned. --location needs an install tree with images/pxeboot/vmlinuz and initrd.img, and Live ISOs don’t have one, so virt-install can’t boot the installer or inject your kickstart.

```text
❯ sudo ./create_base_vm.sh
==> Creating VM: ks_fedora_minimal
    ISO      : /var/lib/libvirt/images/Fedora-KDE-Desktop-Live-43-1.6.x86_64.iso
    Kickstart: ./ks.cfg
    Disk     : /var/lib/libvirt/images/ks_fedora_minimal.qcow2 (20 GB)
    OS hint  : fedora41

    ETA 9-12 minutes for installation, then the VM will shut off automatically.

Starting install...
ERROR    Couldn't find kernel for install tree.
Domain installation does not appear to have been successful.
If it was, you can restart your domain by running:
  virsh --connect qemu:///system start ks_fedora_minimal
otherwise, please restart your installation.
```



