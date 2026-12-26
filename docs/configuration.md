# Configuration reference

[Back to the README](../README.md) · [SSH guide](ssh.md)

This reference describes the baseline's configuration and operational
behavior. Start with the README's bootstrap warning and quick start before
applying it to a host.

## Overrides

Shared tunables are in [group_vars/all.yml](../group_vars/all.yml), with
additional defaults under each [role](../roles/). For a single host, put
changes in `inventory/host_vars/<inventory-hostname>.yml`, as shown in the
[quick start](../README.md#quick-start).

Other supported locations are:

- Variables directly on the host in the inventory.
- `inventory/group_vars/vps.yml` for the `vps` group.
- Command-line extra variables with `-e`.
- `group_vars/all.yml` itself for repository-wide changes.

For variables defined in the repository's `group_vars/all.yml`, values in
an inventory group's `vars:` or in `inventory/group_vars/all.yml` do not
win: Ansible ranks the playbook's group variables above them. Use one of
the locations above to override those defaults.

`inventory/hosts.local.yml`, `inventory/host_vars/` and
`inventory/group_vars/` are ignored by git. Host-variable filenames use the
inventory name, such as `my-vps.yml`, rather than the host's IP address.

## Packages, updates and reboots

### Package installation and upgrades

`base_upgrade_installed_packages: true` upgrades installed distro packages
on every run, after the initial firewall/SSH steps and time synchronization
checks. Set it to `false` if you manage upgrades separately.

On Rocky Linux and AlmaLinux:

- The baseline ensures NetworkManager is installed and enabled before the
  initial package sync. That sync may erase obsolete packages such as
  `network-scripts` on older images.
- Installing the baseline packages can replace minimal variants such as
  `curl-minimal` with their full versions.
- EPEL is enabled by default because fail2ban is commonly sourced from it.
  With `base_redhat_enable_epel: false`, the packages in
  `base_packages_from_epel` (`htop`, `ncdu`) are skipped, and you must provide
  a repository carrying fail2ban. Those two packages are still installed
  on Debian-family hosts.

On Debian 13 and newer, the baseline also installs `nftables`, which
fail2ban uses there to block addresses.

### Automatic security updates

`automatic_updates_enabled: true` enables `dnf-automatic` on Rocky/Alma
and `unattended-upgrades` on Debian/Ubuntu. This is separate from the
package upgrade performed during a playbook run.

Debian-family updates are restricted to security origins. Ubuntu also
allows its frozen release pocket, which can supply dependencies needed by
security updates; the `-updates` pocket remains excluded.

Setting `automatic_updates_enabled: false` disables the managed timers,
removes the managed configuration and uninstalls the backend package.

### Reboots

Two independent settings control rebooting; both default to `false`:

| Setting | When it applies |
| --- | --- |
| `baseline_reboot_when_required` | At the end of a playbook run, when the distro reports a pending reboot |
| `automatic_updates_reboot` | After automatic updates, when the platform reports a reboot is needed |

The playbook checks `/run/reboot-required` on Debian-family hosts and
`dnf needs-restarting` on Rocky/Alma. With rebooting disabled, it reports a
pending reboot for you to schedule.

After a playbook-managed reboot, it refreshes kernel facts and reapplies
the zram role when enabled. A new kernel without zram support causes a
failure with instructions; see [zram](#zram).

## Firewall

The backend is UFW on Debian/Ubuntu and firewalld on Rocky/Alma. The default
policy denies incoming connections and allows outgoing traffic, with the
configured SSH port in `firewall_allowed_tcp_ports`.

Declare application ports in `firewall_allowed_tcp_ports` and
`firewall_allowed_udp_ports`. Both backends currently require
`firewall_default_outgoing_policy: allow`; the baseline does not manage
explicit outbound allowances. SSH port transitions are described in the
[SSH guide](ssh.md#port-changes).

### UFW

UFW reconciles rules when the declared policies, allowed ports or managed
IPv6 setting change:

- If UFW is inactive, the role starts with `ufw reset`.
- If UFW is active, the role adds declared ports before removing stale,
  plain `allow`/`limit` port rules. It does not reset or disable UFW.
- Manually added source-restricted rules, application profiles and deny
  rules are left alone. Runs with unchanged declared state do not scrub
  manual UFW additions.

UFW itself reloads when a default policy or the IPv6 setting changes,
which can briefly open the firewall. The role only changes those settings
when they differ from the effective state.

`firewall_ufw_ipv6: true` sets `IPV6=yes`, applying the rules to IPv6 as
well. Setting it to `false` makes UFW drop all IPv6 traffic, including
outgoing traffic and IPv6 connectivity added later.

`firewall_allowed_services` is not supported by this backend.

### firewalld

`firewall_allowed_services` supports named services such as `https`.
The role binds interfaces to the selected zone, sets its target, and
removes ports/services not in the declared lists. It normally discovers
interfaces from the default IPv4/IPv6 routes; set
`firewall_firewalld_interfaces` explicitly if that does not fit the host.

Each firewall pass reloads firewalld to align runtime rules with permanent
configuration, so runtime-only additions are cleared. The playbook applies
the firewall twice, and these reloads report changes on reruns.

With the default incoming `deny` policy, Rocky/Alma hosts do not answer
ping; Debian-family hosts do because UFW's stock rules accept echo requests.

### Docker-published ports

Docker-published ports can bypass the UFW and firewalld rules this baseline
manages. A mapping such as `-p 8080:80` can be reachable externally even
when port 8080 is absent from `firewall_allowed_tcp_ports`.

Bind a published port to loopback (`-p 127.0.0.1:8080:80`) when it should
only be reached locally. Review Docker's firewall behavior separately when
exposing container services.

## Time synchronization

The host must report synchronized time before the play continues. The
baseline uses chrony on Rocky/Alma. On Debian-family hosts it keeps chrony
when already installed, as on Ubuntu 26.04 images, and otherwise installs
systemd-timesyncd. Set `time_sync_backend` to `chrony` or
`systemd_timesyncd` to select explicitly; installing one can remove the
other on Debian-family hosts.

If synchronization fails, check outbound NTP reachability and provider
restrictions. Increase `time_sync_wait_retries` or `time_sync_wait_delay`
when the time source needs longer to synchronize.

## zram

`zram_enabled: true` configures compressed swap through the distro's zram
generator. The default `zram_fraction: 0.5` sizes it at half RAM, with
`base_swappiness: 10`. Consider disabling it or lowering swappiness for
DB-heavy workloads.

The playbook checks the running kernel for zram support before applying
roles and stops with instructions if it is missing. Stock Ubuntu 22.04 and
24.04 cloud images can need `linux-modules-extra-$(uname -r)` on the host.
This supplies the module for the running kernel only: a later kernel may
need its matching package after reboot. For `-generic` kernels,
`linux-image-generic` also brings in modules for later kernels, but pulls
in the large `linux-firmware` package. Container-based hosts such as LXC
generally cannot load modules themselves; disable zram when unavailable.

Every run checks that swap on `/dev/zram0` is active. Changing
`zram_fraction` takes effect immediately, briefly disabling that swap and
moving its contents back into RAM. Setting `zram_enabled: false` stops the
managed swap, removes its configuration and uninstalls the generator.

## System settings

The baseline enables persistent journald storage and installs separate
sysctl tuning and security drop-ins. The security settings disable source
routing and ICMP redirects, enable IPv4 reverse-path filtering, restrict
unprivileged `dmesg`, and enable Yama restricted ptrace where supported.
Attaching `strace` or `gdb` to an unrelated same-UID process may then need
sudo.

The tuning file sets the ephemeral port range to `32768–65535` and leaves
`fs.file-max` and `fs.nr_open` to the distro defaults. See the
[tuning template](../roles/base/templates/tuning.conf.j2) and
[security settings](../roles/base/files/security.conf) for the complete
values.

`/etc/profile.d/history.sh` enables timestamps and larger history for
interactive bash login shells. On Debian/Ubuntu, stock `~/.bashrc` files
override `HISTSIZE`, `HISTFILESIZE` and `HISTCONTROL` afterwards, so only
the timestamps take effect for users with those files.
