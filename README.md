<p align="center">
  <img src="docs/images/banner.svg" alt="k8s-provision: Ansible and kubeadm turn bare Ubuntu VMs into a highly available Kubernetes cluster" width="100%">
</p>

<p align="center">
  <a href="https://github.com/Serpe-nt/k8s-provision/actions/workflows/ci.yml"><img src="https://github.com/Serpe-nt/k8s-provision/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://github.com/Serpe-nt/k8s-provision/actions/workflows/e2e.yml"><img src="https://github.com/Serpe-nt/k8s-provision/actions/workflows/e2e.yml/badge.svg?branch=main" alt="E2E"></a>
  <a href="https://github.com/Serpe-nt/k8s-provision/actions/workflows/security.yml"><img src="https://github.com/Serpe-nt/k8s-provision/actions/workflows/security.yml/badge.svg?branch=main" alt="Security"></a>
  <img src="https://img.shields.io/badge/ansible--lint-production-brightgreen" alt="ansible-lint: production profile">
  <img src="https://img.shields.io/badge/Kubernetes-v1.35-326CE5?logo=kubernetes&logoColor=white" alt="Kubernetes v1.35">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT"></a>
</p>

# k8s-provision

Ansible playbooks that build a highly available Kubernetes cluster on bare Ubuntu VMs with kubeadm.
One run sets up three control plane nodes and four workers with containerd and Calico.
An HAProxy load balancer in front of the API uses the config in `haproxy.cfg`.
It runs on my libvirt/KVM homelab.

CI also builds a real cluster from the same `site.yml` on every code change and checks that it works.

## Architecture

<p align="center">
  <img src="docs/images/architecture.svg" alt="Clients reach HAProxy, which sends API traffic on 6443 to master1-3 and ingress traffic to NodePorts 30080/30443 on worker1-4, all on the k8s-net 10.10.0.0/24 network" width="100%">
</p>

- HAProxy serves the API at `cluster-endpoint.k8s.local:6443`. It health-checks each API server on `/healthz`.
- Each node has two networks. Ansible reaches it over the management network, `192.168.10.0/24`.
  Cluster traffic stays on `eth2`: kubelet, the API server and Calico all bind there.
- Calico runs through the Tigera operator with no encapsulation. Pods get addresses from `10.100.0.0/16`.
- etcd is stacked: each control plane node runs its own member.

## How `site.yml` runs

<p align="center">
  <img src="docs/images/playbook.svg" alt="Four plays: common setup on all hosts, kubeadm init on the first master, other masters join one at a time, then workers join" width="100%">
</p>

The four plays run in order. First, every host gets the same base setup.
Then the first master runs `kubeadm init` and installs Calico.
The other masters join one at a time. The workers join last.

| Role | What it does |
| --- | --- |
| `ssh_hardening` | Installs a drop-in `sshd` config: key-only login, `AllowUsers`, modern ciphers. `sshd -t` checks it before it goes live. |
| `swapoff` | Runs `swapoff -a` and removes the `/swapfile` mount. kubelet won't start with swap on. |
| `k8s_kernel_modules` | Loads `overlay` and `br_netfilter`. Sets IP forwarding and the bridge netfilter sysctls. |
| `containerd` | Installs containerd with the systemd cgroup driver and the CNI path at `/opt/cni/bin`. Restarts it only when the config changes. |
| `network` | Sets up the cluster NIC with netplan and split DNS with systemd-resolved. |
| `k8s_packages` | Adds the `pkgs.k8s.io` v1.35 repo and pins Kubernetes packages to it. Installs and holds kubelet, kubeadm and kubectl. Sets kubelet's `--node-ip`. |
| `master_init` | Runs `kubeadm init` from a template and sets up kubectl. Installs the Tigera operator and Calico, then waits until they are Ready. Applies them again only when `kubectl diff` finds a change. |
| `control_plane_join` | Uploads the control plane certs, then joins the node with a templated `JoinConfiguration`. |
| `worker_join` | Gets a fresh join token and joins the worker. |

Each role has a tag with the same name. To skip a step, pass it to `--skip-tags`, for example `--skip-tags ssh_hardening`.

## Usage

You need:

- ansible-core 2.14 or newer on your machine
- Ubuntu VMs you can reach over SSH with a key
- a load balancer running `haproxy.cfg` (the playbook doesn't install it)
- a DNS record for `cluster-endpoint.k8s.local` that points at the load balancer

Set your hosts in `inventory/hosts.yml`.
Set `remote_user` and `private_key_file` in `ansible.cfg`.
Then run:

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

Role variables have defaults in `roles/<role>/defaults/main.yml`.
Each name starts with its role, for example `master_init_pod_network_cidr` or `network_dns_server`.
The inventory sets the rest: `k8s_net_ip` and `k8s_interface` per host, `control_plane_endpoint` and `primary_master` for the cluster.

## Testing

<p align="center">
  <img src="docs/images/ci.svg" alt="Pushes and pull requests run three workflows: CI lint checks, a Gitleaks secret scan, and an end-to-end run that provisions and tests a real cluster" width="100%">
</p>

Three workflows run on GitHub Actions.

**CI** runs on pull requests and on pushes to `main`.
It runs yamllint in strict mode and ansible-lint on the `production` profile.
It syntax-checks every playbook and runs ShellCheck on every shell script.

**Security** runs Gitleaks over the full git history.
It runs on pull requests, on pushes to `main` and once a week.

**E2E** runs on every push that touches more than docs. It takes about 4 minutes.
It provisions a real cluster on the runner and tests it:

1. Remove the runner's preinstalled Docker, containerd and kubectl, so the playbook starts from a clean machine.
   The runner's Microsoft package repo stays. It ships newer kubeadm builds, so the run also tests the version pin.
2. Run `site.yml` against the runner as a one-node cluster.
3. Wait until the node and every pod in `kube-system` and `calico-system` are Ready.
   Check that kubelet runs the minor version the role pins.
4. Deploy nginx behind a Service. Fetch the page from another pod by its DNS name.
   This checks scheduling, Calico routing, Service routing and CoreDNS.
5. Run `site.yml` again. The run fails if any task reports a change.

The E2E run builds one node, so it doesn't test `control_plane_join`, `worker_join` or HAProxy.
It skips `ssh_hardening` and `network`.
On the runner they would lock SSH to a user that doesn't exist there and rewrite the only network interface.
The lint checks still cover those roles.

To run the lint checks before you commit:

```bash
pip install pre-commit && pre-commit install
pre-commit run --all-files
```

## Repository layout

```text
.
├── site.yml                    # main playbook
├── playbooks/nopass_sudo.yml   # one-off bootstrap: passwordless sudo for the Ansible user
├── inventory/
│   ├── hosts.yml               # control_plane + workers, per-host IPs and interface
│   └── group_vars/all.yml      # control plane endpoint, primary master
├── roles/                      # one role per step, see the table above
├── tests/e2e/                  # CI inventory and scripts for the end-to-end run
├── docs/images/                # diagrams used in this README
├── haproxy.cfg                 # load balancer config (API + ingress)
├── k8s-virt-net.xml            # libvirt network definition for the cluster network
├── manageClusterState.sh       # start/stop all VMs in order with virsh
└── postClone.sh                # reset hostname, machine-id and SSH host keys on a cloned VM
```

## License

[MIT](LICENSE)
