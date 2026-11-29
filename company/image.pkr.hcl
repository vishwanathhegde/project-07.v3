# SUASecLab G07 company image build (offline).
#
# Boots the already-installed, verified rag-base.qcow2 directly (disk_image
# mode: no Debian installer, no ISO) and provisions the company support stack
# on top of it entirely from the local offline bundle. Runs at the deployed
# VM's own budget (1 vCPU / 4 GiB) so "it builds and boots here" equals "it runs
# in the lab". The Packer QEMU plugin must already be installed locally
# (setup-build-host.sh does this once, with internet); the build itself is offline.

packer {
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = ">= 1.1.0, < 2.0.0"
    }
  }
}

variable "base_image"      { type = string }
variable "base_checksum"   { type = string }
variable "output_dir"      { type = string }
variable "ssh_private_key" { type = string }
variable "bundle_dir"      { type = string }

source "qemu" "company" {
  iso_url          = var.base_image
  iso_checksum     = var.base_checksum
  disk_image       = true
  use_backing_file = false
  output_directory = var.output_dir
  vm_name          = "rag-vm.qcow2"
  format           = "qcow2"
  disk_size        = "30G"
  disk_interface   = "virtio"
  disk_compression = true
  net_device       = "virtio-net"
  accelerator      = "kvm"
  headless         = true

  cpus   = 1
  memory = 4096

  boot_wait = "10s"

  communicator         = "ssh"
  ssh_username         = "labadmin"
  ssh_private_key_file = var.ssh_private_key
  ssh_timeout          = "45m"
  shutdown_command     = "sudo shutdown -P now"
}

build {
  sources = ["source.qemu.company"]

  # Stage the offline bundle on disk-backed /var/tmp (Debian 13 /tmp is tmpfs).
  provisioner "shell" {
    inline          = ["install -d -m 700 /var/tmp/g07-bundle", "chown labadmin:labadmin /var/tmp/g07-bundle"]
    execute_command = "sudo env {{ .Vars }} bash '{{ .Path }}'"
  }

  provisioner "file" {
    source      = "${var.bundle_dir}/docker-images.tar"
    destination = "/var/tmp/g07-bundle/docker-images.tar"
  }
  provisioner "file" {
    source      = "${var.bundle_dir}/ollama-model.tar.gz"
    destination = "/var/tmp/g07-bundle/ollama-model.tar.gz"
  }
  provisioner "file" {
    source      = "${var.bundle_dir}/debs.tar.gz"
    destination = "/var/tmp/g07-bundle/debs.tar.gz"
  }
  provisioner "file" {
    source      = "${path.root}/compose.yaml"
    destination = "/var/tmp/g07-bundle/compose.yaml"
  }
  provisioner "file" {
    source      = "${path.root}/rag.service"
    destination = "/var/tmp/g07-bundle/rag.service"
  }

  provisioner "shell" {
    script          = "${path.root}/provision.sh"
    execute_command = "sudo env {{ .Vars }} bash '{{ .Path }}'"
  }

  provisioner "file" {
    direction   = "download"
    source      = "/tmp/image-versions.txt"
    destination = "${var.output_dir}/image-versions.txt"
  }
  provisioner "file" {
    direction   = "download"
    source      = "/tmp/ollama-models.txt"
    destination = "${var.output_dir}/ollama-models.txt"
  }
  provisioner "shell" {
    inline          = ["rm -f /tmp/image-versions.txt /tmp/ollama-models.txt"]
    execute_command = "sudo env {{ .Vars }} bash '{{ .Path }}'"
  }
}
