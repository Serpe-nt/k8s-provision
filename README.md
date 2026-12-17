# k8s-provision

[![CI](https://github.com/Serpe-nt/k8s-provision/actions/workflows/ci.yml/badge.svg)](https://github.com/Serpe-nt/k8s-provision/actions/workflows/ci.yml)
[![Security](https://github.com/Serpe-nt/k8s-provision/actions/workflows/security.yml/badge.svg)](https://github.com/Serpe-nt/k8s-provision/actions/workflows/security.yml)
![ansible-lint](https://img.shields.io/badge/ansible--lint-production-brightgreen)
![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.35-326CE5?logo=kubernetes&logoColor=white)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Ansible playbooks that turn bare Ubuntu VMs into a highly available Kubernetes cluster with kubeadm:
three stacked control plane nodes behind an HAProxy load balancer, four workers, containerd and Calico.
Built and run on a libvirt/KVM homelab.

## Architecture

```mermaid
flowchart TB
    admin([Admin / kubectl]) --> lb

    subgraph net["k8s-net 10.10.0.0/24 (libvirt bridge)"]
        lb["HAProxy load balancer<br/>:6443 API · :80/:443 ingress"]

        subgraph cp["Control plane (stacked etcd)"]
            m1[master1<br/>10.10.0.11]
            m2[master2<br/>10.10.0.12]
            m3[master3<br/>10.10.0.13]
        end

        subgraph wk["Workers"]
            w1[worker1<br/>10.10.0.30]
            w2[worker2<br/>10.10.0.31]
            w3[worker3<br/>10.10.0.32]
            w4[worker4<br/>10.10.0.33]
        end
    end

    lb -- "API :6443" --> cp
    lb -- "ingress NodePort :30080/:30443" --> wk
```

- **API endpoint:** `cluster-endpoint.k8s.local:6443`, served by HAProxy with `/healthz` checks against every API server.
- **Two NICs per node:** a management network (`192.168.10.0/24`, used by Ansible over SSH) and a dedicated cluster network on `eth2`. kubelet, the API server and Calico are all pinned to the cluster network.
- **CNI:** Calico via the Tigera operator, no encapsulation, pod CIDR `10.100.0.0/16`.

## What the playbook does

`site.yml` runs in four plays:

| Play | Hosts | Roles |
| --- | --- | --- |
| Common setup | all | `ssh_hardening` → `swapoff` → `k8s_kernel_modules` → `containerd` → `network` → `k8s_packages` |
| Initialize first master | `control_plane[0]` | `master_init` |
| Join control plane | `control_plane[1:]` (one at a time) | `control_plane_join` |
| Join workers | `workers` | `worker_join` |

| Role | Purpose |
| --- | --- |
| `ssh_hardening` | Drop-in `sshd` config: key-only auth, `AllowUsers`, modern KEX/ciphers/MACs, validated with `sshd -t` before it's applied |
| `swapoff` | Disables swap now and on boot (kubelet requirement) |
| `k8s_kernel_modules` | Loads `overlay` and `br_netfilter`, sets IP forwarding and bridge netfilter sysctls |
| `containerd` | Installs containerd, enables the systemd cgroup driver, points CNI at `/opt/cni/bin` |
| `network` | Configures the cluster NIC via netplan and split DNS via systemd-resolved |
| `k8s_packages` | Adds the `pkgs.k8s.io` v1.35 repo, installs and holds kubelet/kubeadm/kubectl, sets `--node-ip` |
| `master_init` | `kubeadm init` from a templated config, sets up kubectl, installs the Tigera operator and Calico, waits for readiness |
| `control_plane_join` | Uploads certs on the first master, then joins extra control plane nodes with a templated `JoinConfiguration` |
| `worker_join` | Fetches a fresh join token and joins workers |

## Repository layout

```text
.
├── site.yml                    # main playbook
├── playbooks/nopass_sudo.yml   # one-off bootstrap: passwordless sudo for the Ansible user
├── inventory/
│   ├── hosts.yml               # control_plane + workers, per-host IPs and interface
│   └── group_vars/all.yml      # control plane endpoint, primary master
├── roles/                      # one role per step, see table above
├── haproxy.cfg                 # load balancer config (API + ingress)
├── k8s-virt-net.xml            # libvirt network definition for the cluster network
├── manageClusterState.sh       # start/stop all VMs in order with virsh
└── postClone.sh                # reset hostname, machine-id and SSH host keys on a cloned VM
```

## Usage

Requirements: Ansible 2.14+ (ansible-core) on the control machine, Ubuntu VMs reachable over SSH with key auth,
and a DNS record for `cluster-endpoint.k8s.local` pointing at the load balancer.

```bash
# 1. Install the collections the roles use
ansible-galaxy collection install -r collections/requirements.yml

# 2. (Once per fresh VM) allow passwordless sudo for the Ansible user
ansible-playbook playbooks/nopass_sudo.yml

# 3. Provision the cluster
ansible-playbook site.yml

# 4. Check it from the first master
ssh master1 kubectl get nodes -o wide
```

Edit `inventory/hosts.yml` and `ansible.cfg` (`remote_user`, `private_key_file`) for your own hosts.
Every role variable has a default in `roles/<role>/defaults/main.yml` and is prefixed with the role name,
for example `master_init_pod_network_cidr` or `network_dns_server`.

## CI

Every push and pull request runs:

- **yamllint** (strict) and **ansible-lint** on the `production` profile
- **`ansible-playbook --syntax-check`** for every playbook
- **ShellCheck** on the helper scripts
- **Gitleaks** secret scanning over the full git history (also weekly)

Dependabot keeps the GitHub Actions and Python lint tooling up to date.
To run the same checks before committing:

```bash
pip install pre-commit && pre-commit install
pre-commit run --all-files
```

## License

[MIT](LICENSE)
