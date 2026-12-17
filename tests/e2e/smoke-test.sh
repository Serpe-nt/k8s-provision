#!/usr/bin/env bash
# Checks a freshly provisioned single-node cluster end to end:
# node and system pods Ready, then pod networking, Service routing and CoreDNS.
set -euo pipefail

echo "::group::Node and system pods"
kubectl wait --for=condition=Ready node --all --timeout=300s
kubectl -n kube-system wait --for=condition=Ready pod --all --timeout=300s
kubectl -n calico-system wait --for=condition=Ready pod --all --timeout=300s
kubectl get nodes -o wide
kubectl get pods -A -o wide
echo "::endgroup::"

# The node must run the minor version the k8s_packages role pins (e.g. v1.35)
want=$(grep -oE 'stable:/v1\.[0-9]+' roles/k8s_packages/defaults/main.yml | head -1 | cut -d/ -f2)
got=$(kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.kubeletVersion}')
echo "kubelet ${got}, pinned ${want}"
[[ "$got" == "$want".* ]]

# Single node: let ordinary workloads schedule on the control plane
kubectl taint nodes --all node-role.kubernetes.io/control-plane- || true

echo "::group::Deploy test app"
kubectl create deployment web --image=nginx:1.27-alpine --replicas=2
kubectl expose deployment web --port=80
kubectl rollout status deployment/web --timeout=180s
kubectl get pods -l app=web -o wide
echo "::endgroup::"

echo "::group::Reach the app through its Service name"
# A plain pod plus `kubectl logs` instead of `kubectl run -i`: attaching races
# with short-lived containers and can lose their output.
kubectl run probe --image=busybox:1.36 --restart=Never --command -- \
  sh -c 'for i in 1 2 3 4 5 6; do wget -q -O- -T 5 http://web.default.svc.cluster.local && exit 0; sleep 5; done; exit 1'
phase=Pending
for _ in $(seq 90); do
  phase=$(kubectl get pod probe -o jsonpath='{.status.phase}')
  [[ $phase == Succeeded || $phase == Failed ]] && break
  sleep 2
done
echo "probe pod: ${phase}"
page=$(kubectl logs probe)
printf "%s\n" "$page" | grep -i "<title>" || printf "%s\n" "$page" | tail -5
[[ $phase == Succeeded ]]
grep -q "Welcome to nginx" <<<"$page"
echo "::endgroup::"

echo "Smoke test passed: pods are scheduled, Calico routes traffic, the Service resolves and answers."
