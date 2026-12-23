#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail

# ansible.cfg, the inventory and the roles are found relative to this directory.
cd "$(dirname "${BASH_SOURCE[0]}")"

ansible-playbook site.yml "$@"
