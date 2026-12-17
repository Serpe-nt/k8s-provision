#!/usr/bin/env bash
# Turn a GitHub-hosted Ubuntu runner into something close to a fresh VM:
# remove the preinstalled Docker/containerd stack and kubectl, and point the
# control plane endpoint at this machine.
set -euo pipefail

echo "::group::Preinstalled container packages"
dpkg -l | grep -Ei 'containerd|docker|moby|runc|kube' || true
echo "::endgroup::"

sudo systemctl stop docker.socket docker.service containerd.service 2>/dev/null || true
mapfile -t pkgs < <(dpkg-query -W -f='${Package}\n' | grep -E '^(docker|moby|containerd|runc|kube)' || true)
if ((${#pkgs[@]})); then
  sudo apt-get purge -y "${pkgs[@]}"
fi
sudo rm -rf /etc/containerd /var/lib/containerd /var/lib/docker
sudo ip link delete docker0 2>/dev/null || true
# Docker leaves FORWARD at DROP, which would hide CNI problems or cause fake ones
sudo iptables -P FORWARD ACCEPT
# Make sure the test uses the kubectl the playbook installs
sudo rm -f /usr/local/bin/kubectl
# The image ships its own pkgs.k8s.io repo; left in place, apt would install
# whatever Kubernetes version that repo has instead of the one the role pins
echo "::group::Preinstalled Kubernetes apt sources"
{ grep -rlE 'k8s\.io|kubernetes' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null || true; } | tee /dev/stderr | xargs -r sudo rm -f
sudo apt-get update -qq
apt-cache policy kubeadm
sudo rm -f /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "::endgroup::"

node_ip=$(ip -4 route get 1.1.1.1 | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}')
echo "${node_ip} cluster-endpoint.k8s.local" | sudo tee -a /etc/hosts
