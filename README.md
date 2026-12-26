# VPS secure baseline

A deliberately defensive Ansible playbook for bootstrapping new VPS hosts
with sane hardening defaults.

> [!WARNING]
> **For newly provisioned VPS hosts. Do not run this baseline unchanged on an
> existing production server.** It upgrades system packages and changes SSH
> and firewall settings, which can interrupt services or access. Its safety
> checks do not make it safe to apply indiscriminately to an existing machine.

By default, the playbook applies a small, distro-aware baseline:

- baseline admin packages
- system package upgrades after the initial firewall/SSH safety steps
- distro-native NTP/time synchronization with an explicit synchronization check
- persistent journald storage and split sysctl tuning/security drop-ins
- SSH hardening with a managed `sshd_config.d` drop-in
- `firewalld` on Rocky Linux / AlmaLinux hosts and `ufw` on Debian-family hosts
- `fail2ban` protection for SSH
- automatic security updates with `dnf-automatic` or `unattended-upgrades`
- zram via the distro-native generator package

Tested on **Rocky Linux 9, AlmaLinux 9, Debian 12 and 13, and Ubuntu 22.04,
24.04 and 26.04**.

## Prerequisites

- **Controller:** the tested toolchain uses Python 3.12 and
  `ansible-core 2.20.12`. Ansible 2.20 is the minimum supported version.
- **Host:** a systemd-based VPS, reachable over SSH as root or a user with
  sudo rights. Confirm key-based login works before running the playbook.
- **zram:** enabled by default and requires kernel support. Some Ubuntu
  22.04/24.04 cloud images need `linux-modules-extra-$(uname -r)` on the
  host, or `zram_enabled: false`. See [zram prerequisites](docs/configuration.md#zram).

Run the playbook over SSH. Local/console runs need an explicit override,
and VRF-dependent SSH paths are not supported. See the
[SSH guide](docs/ssh.md) for these limits, external authentication, or
custom SSH settings.

## Defaults to review

Review these defaults before deployment:

| Area | Default behavior | Main setting |
| --- | --- | --- |
| Packages | Upgrade installed distro packages on every run | `base_upgrade_installed_packages: true` |
| SSH | Port 22; password authentication off; root login allowed with keys | `sshd_port`, `sshd_password_authentication`, `sshd_permit_root_login` |
| Firewall | Allow the configured SSH TCP port; deny other incoming connections; allow outgoing traffic | `firewall_allowed_tcp_ports`, `firewall_allowed_udp_ports` |
| Security updates | Apply automatically using the distro backend | `automatic_updates_enabled: true` |
| Swap | zram sized at half RAM, with swappiness 10 | `zram_enabled`, `zram_fraction`, `base_swappiness` |
| Reboots | Report a pending reboot; automatic reboots off | `baseline_reboot_when_required: false`, `automatic_updates_reboot: false` |

**Add the application ports you need.** Docker-published ports can bypass
the firewall rules this baseline manages; the allow lists do not control
their exposure. See [firewall behavior](docs/configuration.md#firewall).

## Quick start

### 1. Install the tools

From the repository directory on your controller, create an environment and
install the pinned toolchain and collections:

```bash
python3.12 -m venv ~/.venvs/vps-secure-baseline
. ~/.venvs/vps-secure-baseline/bin/activate
python -m pip install -r requirements-dev.txt
ansible-galaxy collection install -r requirements.yml
```

The toolchain includes ansible-lint for the development checks below. The
playbook refuses to start if required collections are missing or older than
the versions in [requirements.yml](requirements.yml).

### 2. Add a host

Create `inventory/hosts.local.yml` with your host under the `vps` group.
This file is ignored by git. Replace the example address:

```yaml
all:
  children:
    vps:
      hosts:
        my-vps:
          ansible_host: 203.0.113.10
          ansible_user: root
          ansible_become: false
```

For a sudo-capable login, change `ansible_user` and remove
`ansible_become: false`; privilege escalation is enabled by default. If
sudo needs a password, add `--ask-become-pass` to the run commands. On
Ubuntu 26.04 that needs a recent `ansible-core`, such as the pinned one;
older versions time out waiting for the password prompt.

### 3. Set host-specific options

Review [group_vars/all.yml](group_vars/all.yml), then put overrides in
`inventory/host_vars/my-vps.yml` (create the directory if needed). For
example, a web server might allow HTTP and HTTPS as well as SSH:

```yaml
firewall_allowed_tcp_ports:
  - "{{ sshd_port }}"
  - "80"
  - "443"
```

Use this host file for other changes, such as `zram_enabled: false` when
the host lacks zram support. Do not put overrides for the baseline tunables
under a group's `vars:` in the inventory: the repository's
`group_vars/all.yml` takes precedence. See
[configuration overrides](docs/configuration.md#overrides) for alternatives.

If changing `sshd_port`, first read [SSH port changes](docs/ssh.md#port-changes).
The new port must also be allowed by any provider firewall or port forward.

### 4. Preview and run

Preview planned changes on your selected host:

```bash
./deploy.sh -l my-vps --check --diff
```

**Check mode is partial on a fresh host.** Roles can stop after reporting
that they would install a missing package, and SSH ports are not switched.
It still refreshes apt package lists and may install `python3-apt` if absent
on a Debian-family host; it is not a strictly read-only operation.

Apply the baseline after reviewing the settings and preview:

```bash
./deploy.sh -l my-vps
```

The helper runs `ansible-playbook site.yml` from the repository directory
and passes through your arguments. The play processes one host at a time
and stops on the first host error. Without `-l`, it targets every host in
the `vps` group.

Read the final output for a pending reboot. Reboot when convenient, or opt
in to a playbook-managed reboot with `baseline_reboot_when_required: true`.
After such a reboot the playbook checks zram again. A later kernel can need
a new module package even if the initial preflight passed.

After an SSH port change, update the host's `ansible_port` in inventory so
later runs connect to the new port.

## Reference

- [Configuration](docs/configuration.md): overrides, packages, updates,
  reboots, firewall behavior, time synchronization, zram and system settings.
- [SSH guide](docs/ssh.md): port changes, access checks, Ubuntu socket
  activation, authentication options and troubleshooting.

## Development and layout

With the toolchain above installed, run the same syntax and lint checks as CI:

```bash
ansible-playbook --syntax-check site.yml -i inventory/hosts.yml
ansible-lint site.yml playbook.yml roles/ tasks/ group_vars/ inventory/hosts.yml
```

The main playbook is [site.yml](site.yml); `playbook.yml` is a compatibility
wrapper. Distro-aware roles live in [roles/](roles/), with shared tunables
in [group_vars/all.yml](group_vars/all.yml). The tracked
[inventory/hosts.yml](inventory/hosts.yml) is an example; local inventory
and variable files under `inventory/` are ignored as described above.
