#!/usr/bin/env bash
# Runs the playbook a second time and fails if any task reports a change.
set -euo pipefail

log=$(mktemp)
ansible-playbook "$@" | tee "$log"
if grep -E 'changed=[1-9]' "$log"; then
  echo "::error::Second run changed something; the playbook is not idempotent"
  exit 1
fi
echo "Second run reported no changes."
