# VPS secure baseline

A deliberately defensive Ansible baseline for new VPS hosts with sane hardening defaults for:

- Rocky Linux 9+
- AlmaLinux 9+
- Debian 12+
- Ubuntu 22.04+

It has been tested on Rocky Linux 9, AlmaLinux 9, Debian 12 and 13, and
Ubuntu 22.04, 24.04 and 26.04. Newer releases pass the version check but
have not been tested.

The playbook applies a small, distro-aware baseline:

- baseline admin packages
- upgrade installed distro packages after the initial firewall/SSH safety steps
- distro-native NTP/time synchronization with an explicit synchronization check
- persistent journald storage and split sysctl tuning/security drop-ins
- SSH hardening with a managed `sshd_config.d` drop-in
- `firewalld` on Rocky Linux / AlmaLinux hosts and `ufw` on Debian-family hosts
- `fail2ban`
- automatic security updates with `dnf-automatic` or `unattended-upgrades`
- zram via the distro-native generator package

## Scope

> [!WARNING]
> This repo is intended as a secure bootstrap baseline for **new VPS servers**.

It is not designed to be applied blindly to already-running or long-lived
servers. By default it can perform a full package upgrade, enforce SSH policy,
enable automatic security updates, and activate host firewall management. Those
are reasonable first-run bootstrap defaults, but they can be disruptive on an
established host if you have not reviewed and adapted the variables first.

## Layout

- `site.yml`: main playbook
- `inventory/hosts.yml`: tracked example inventory
- `inventory/hosts.local.yml`: optional local inventory override, ignored by git
- `inventory/group_vars/`, `inventory/host_vars/`: optional local variable
  overrides, ignored by git
- `group_vars/all.yml`: baseline tunables
- `roles/`: distro-aware roles

`playbook.yml` is kept as a compatibility wrapper that imports `site.yml`.

## Usage

This repo is tested with `ansible-core 2.20.3`. Treat `ansible-core 2.20`
as the minimum supported version unless and until the repo documents
something newer.

1. Install the required collections:

   ```bash
   ansible-galaxy collection install -r requirements.yml
   ```

   The playbook refuses to start when the controller only has older
   versions of them than `requirements.yml` lists.

   For local lint/CI parity, install the pinned development toolchain too:

   ```bash
   pip install -r requirements-dev.txt
   ```

2. Add your servers to `inventory/hosts.local.yml` or edit `inventory/hosts.yml`.

   `site.yml` targets the `vps` group, so put baseline-managed hosts there.

   For a fresh VPS where you are connecting as `root`:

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

   For a host where you connect with a sudo-capable user:

   ```yaml
   all:
     children:
       vps:
         hosts:
           my-vps:
             ansible_host: 203.0.113.10
             ansible_user: deploy
   ```

3. Adjust any defaults in `group_vars/all.yml`.

   To give some hosts a different value, set the variable on the host in the
   inventory, in `inventory/host_vars/<host>.yml`, in
   `inventory/group_vars/vps.yml`, or with `-e` on the command line.
   Variables under a group's `vars:` inside the inventory file, and in
   `inventory/group_vars/all.yml`, have no effect: Ansible ranks this
   repository's `group_vars/all.yml` above them.

   By default the firewall only opens the configured SSH port. Add any
   application ports you need to `firewall_allowed_tcp_ports` or
   `firewall_allowed_udp_ports`.

   On Rocky Linux / AlmaLinux hosts, the `firewalld` backend also supports
   `firewall_allowed_services` for named firewalld services (e.g. HTTPS).
   On Debian-family hosts, `firewall_allowed_services` is not supported.

   On Debian-family hosts, the UFW backend converges the ruleset when the
   declared policies, allowed port lists, or managed IPv6 setting change, so
   removed declared ports are closed again. On a host where UFW is not active
   yet, it starts from `ufw reset`. Once UFW is active it is never reset or
   switched off: the declared ports are added, and plain `allow` / `limit`
   port rules for ports that are no longer declared are removed, while the
   firewall stays up. Other rules you added by hand (source-restricted rules,
   application profiles, deny rules) are left alone. This is intentionally
   bootstrap-oriented: runs where the declared state is unchanged do not
   scrub manual UFW additions at all. It also sets `IPV6=yes` in
   `/etc/default/ufw`, so the same rules apply to IPv6. With
   `firewall_ufw_ipv6: false` UFW drops all IPv6 traffic, outgoing included,
   which also breaks IPv6 that is added to the host later. It currently
   requires `firewall_default_outgoing_policy: allow`, because the baseline
   does not manage explicit outbound allow rules. UFW itself reloads when a
   default policy or the IPv6 setting changes, which opens the firewall for
   about a second; the baseline only touches those two settings when they
   differ from what is in effect.

   The baseline keeps `zram` enabled with a moderate `base_swappiness`
   for small web/app VPS instances. For DB-heavy hosts, consider
   disabling `zram` or lowering `base_swappiness`. Before it changes
   anything, the playbook checks that the running kernel has the zram
   module and stops with instructions if it does not. Stock Ubuntu 22.04
   and 24.04 cloud images, for example, ship the module in a separate
   package, and container-based hosts such as LXC cannot load kernel
   modules. On those Ubuntu images, `linux-modules-extra-$(uname -r)`
   covers the running kernel only: after a kernel update the host boots
   without zram swap until the package for the new kernel is installed.
   Every run makes sure that swap on `/dev/zram0` is active.
   A changed `zram_fraction` is applied at once, which switches the zram
   swap off briefly and moves its contents back into RAM. Setting
   `zram_enabled: false` switches the zram swap off, removes the managed
   generator config, and uninstalls the generator package.

   Setting `automatic_updates_enabled: false` disables the managed
   automatic-update timers, removes the managed config, and uninstalls the
   backend package.

   Time synchronization is enforced as part of the baseline. Increase
   `time_sync_wait_retries` or `time_sync_wait_delay` if your provider's
   NTP service typically takes longer to report synchronized.

4. Run the baseline:

   ```bash
   ansible-playbook site.yml
   ```

   Or use the helper script:

   ```bash
   ./deploy.sh
   ```

   The play already runs one host at a time (`serial: 1`) and stops on the
   first host error (`any_errors_fatal: true`). Use `-l` if you want to start
   with a single named host anyway:

   ```bash
   ansible-playbook site.yml -l my-vps
   ```

   To preview a run without changing the host, add `--check --diff`. The
   only thing a preview still does is refresh the apt package lists; on a
   Debian-family host without `python3-apt`, Ansible installs that package
   first, because the refresh needs it. On a host that has not been
   baselined yet the preview is partial: a role whose package is not
   installed yet stops after reporting that it would install it, and the
   SSH port is not switched.

   At the end of a run the playbook reports when the distro flags that the
   host needs a reboot to finish the applied updates, for example for a new
   kernel (`/run/reboot-required` on Debian-family hosts,
   `dnf needs-restarting` on Rocky Linux / AlmaLinux). Set
   `baseline_reboot_when_required: true` to have it reboot the host then.
   After such a reboot it checks the zram swap again, because a new kernel
   can come without the zram module (see step 3), and stops with
   instructions if the swap cannot be started.

## Development

To run the same checks locally that GitHub Actions runs:

```bash
ansible-galaxy collection install -r requirements.yml
ansible-playbook --syntax-check site.yml -i inventory/hosts.yml
ansible-lint site.yml playbook.yml roles/ tasks/ group_vars/ inventory/hosts.yml
```

## Notes

- The playbook runs with `become: true` by default, but it can also be used during bootstrap as `root` with `ansible_become: false`.
- Installed distro packages are upgraded on every playbook run while `base_upgrade_installed_packages: true`, after the initial firewall/SSH safety steps and time synchronization checks but before the remaining baseline config is applied. Disable it if you need to manage package upgrades separately.
- Debian-family automatic updates are explicitly limited to security origins. On Ubuntu the release pocket is allowed as well, as in Ubuntu's own default: it does not change after the release, and security updates can need new dependencies from it. The `-updates` pocket stays excluded.
- On both distro families, `automatic_updates_reboot: true` means automatic reboots only when the platform reports one is needed to complete applied updates. The default `false` means never reboot automatically.
- On older Rocky Linux / AlmaLinux images, the initial package sync may erase obsolete legacy packages such as `network-scripts` so the host can move to the current package set cleanly.
- On Rocky Linux / AlmaLinux hosts, the baseline ensures `NetworkManager` is installed and enabled before that initial package sync.
- On Rocky Linux / AlmaLinux hosts, the firewall role reconciles the selected firewalld zone more explicitly: it requires an explicit interface binding target, manages the zone target, removes stale ports/services from that zone, reloads firewalld to collapse runtime-only drift, and currently requires `firewall_default_outgoing_policy: allow`.
- Time synchronization is managed explicitly and must report synchronized before the play continues. The baseline uses `chrony` on Rocky Linux / AlmaLinux hosts. On Debian-family hosts it keeps `chrony` when the image already ships it (Ubuntu 26.04 does) and uses `systemd-timesyncd` otherwise; the two cannot be installed side by side, so installing one removes the other. Set `time_sync_backend` to `chrony` or `systemd_timesyncd` to choose explicitly.
- The security sysctl drop-in disables source routing and ICMP redirects, enables IPv4 reverse-path filtering, restricts unprivileged `dmesg`, and enables Yama restricted ptrace where supported. On hosts with Yama enabled, attaching `strace` or `gdb` to an unrelated same-UID process may require `sudo`.
- The tuning sysctl drop-in does not set file-descriptor limits (`fs.file-max`, `fs.nr_open`): the supported distros already ship them at least as high as the value this baseline used to set. It widens the ephemeral port range to 32768-65535, which stays clear of the ports services commonly listen on.
- When changing `sshd_port`, the play asserts the final firewall policy permits that port, then keeps the current Ansible SSH port open in both the firewall and sshd until Ansible has logged in again on the new port. Only then does it remove the old sshd listener, the transitional firewall allowance, and any SELinux label it manages for the old port. See [SSH Port Changes](#ssh-port-changes).
- The SSH role explicitly enables and starts the SSH service on supported distros. On Debian-family systemd hosts where sshd is started through `ssh.socket` (the Ubuntu default since 22.10), it switches to `ssh.service` so `sshd_port` changes are authoritative. The switch happens after the new sshd configuration has been written and checked. It is a single step on the host that stops sshd and starts it again: for a moment nothing accepts new SSH connections, while established sessions are not interrupted. If the service does not start, or does not listen on the address and port the playbook's own SSH session arrived on, socket activation is put back and the play stops.
- On SELinux-enabled Rocky Linux / AlmaLinux hosts, non-default SSH ports are added to the SELinux `ssh_port_t` policy, and only the last custom SSH SELinux port previously managed by this repo is removed again when `sshd_port` changes, after sshd has stopped listening on it.
- SSH password auth is disabled by default, so ensure key-based access is working before applying it.
- Before the playbook changes anything, the SSH role checks that the login it uses will still work afterwards. It refuses to disable password auth unless one of the checked users has a non-empty `authorized_keys` file. By default it checks `ansible_user` and the user the playbook is logged in as; override `sshd_authorized_keys_check_users` or set `sshd_skip_authorized_keys_check: true` if you rely on external SSH auth such as `AuthorizedKeysCommand` or SSH certificates.
- When the playbook is logged in as `root`, the SSH role also refuses settings that would end that login: `sshd_permit_root_login: no` or `forced-commands-only`, and `prohibit-password` while root has no non-empty `authorized_keys` file. Log in as a sudo-capable user instead, or set `sshd_skip_root_login_check: true` if another user can log in and shutting root out is intended.
- After writing the drop-in, and before sshd is reloaded, the SSH role compares the output of `sshd -T` with the baseline settings. If they would not be in effect, it puts the previous drop-in back and stops, and the running sshd is left as it was. sshd keeps the first value it reads for an option, so a file that is read before `00-baseline.conf`, or an `sshd_config` that does not include the drop-in directory, would otherwise override the baseline unnoticed. The ports are compared exactly: `Port` lines add up, and a `ListenAddress` line can name a port of its own, so the role also stops when sshd would listen on a port the baseline does not configure, or would not listen on `sshd_port`. The comparison covers the global settings in the configuration files: a `Match` block or an option on sshd's command line can still change them. Set `sshd_verify_effective_settings: false` if such a difference is intended.
- The SSH role does not apply a configuration with which sshd would stop listening where the playbook's own SSH session arrived. It compares the address and port of that session with the addresses and ports sshd would listen on, before sshd is reloaded or switched over from `ssh.socket`. An IPv6 link-local address is compared together with its interface, and a listener that is tied to a routing domain (`rdomain`) is not counted, because the role cannot tell whether the session came in through it. A `ListenAddress` or `AddressFamily` line in another configuration file has no effect while sshd is started through `ssh.socket`, or until a running sshd is reloaded or restarted, so the role's own reload would otherwise be the moment the host stops answering. The role then puts the previous drop-in back and stops. This check also runs with `sshd_verify_effective_settings: false`. For the same reason the role, used by itself, refuses an `sshd_port` other than the port its session uses: change the port with the playbook, or pass the port in use in `sshd_transition_ports`.
- `sshd_permit_root_login` accepts `yes`, `no`, `prohibit-password` and `forced-commands-only`. An unquoted `yes` or `no`, which YAML reads as a boolean, is accepted too.
- On Rocky Linux / AlmaLinux hosts, EPEL is enabled by default because `fail2ban` is commonly sourced from it. With `base_redhat_enable_epel: false` the packages in `base_packages_from_epel` (`htop`, `ncdu`) are skipped on those hosts, and `fail2ban` has to come from a repository you provide.
- On Rocky Linux / AlmaLinux images that ship cut-down package variants such as `curl-minimal`, installing the baseline packages replaces them with the full package.
- The host firewall does not limit ports that Docker publishes. Docker routes traffic for published container ports around the UFW and firewalld rules this baseline manages, so a port published with `-p 8080:80` is reachable from outside although it is not in `firewall_allowed_tcp_ports`. Publish such a port on `127.0.0.1` only (`-p 127.0.0.1:8080:80`) when it should not be reachable from outside, or see Docker's documentation on packet filtering and firewalls.
- With the default `deny` policy, Rocky Linux / AlmaLinux hosts do not answer ping, while Debian-family hosts do, because UFW's stock rules accept ICMP echo requests.
- `/etc/profile.d/history.sh` enables history timestamps and a larger history for interactive bash login shells. On Debian and Ubuntu the stock `~/.bashrc` sets `HISTSIZE`, `HISTFILESIZE` and `HISTCONTROL` again afterwards, so for users with that file only the timestamps take effect.

## SSH Port Changes

A change of `sshd_port` is applied in two steps so that a mistake cannot lock
you out:

1. The firewall and sshd are opened on the new port while the port Ansible is
   connected on stays open as well.
2. Ansible logs in again on the new port and reads from the new session
   which port of the host the login arrived on. Only when that is the new
   port are the old sshd listener and the old firewall allowance removed.

If the new port cannot be reached, for example because a provider firewall or
security group does not allow it yet, the play stops at step 2. The same
happens when the login works but reaches the host on another port, for
example through a forwarded port that still leads to the old one. Nothing has
been removed at that point: the old port keeps working, and you can run the
playbook again once the new port is reachable.

After a successful change, set `ansible_port` for the host in your inventory
to the new port. Later runs connect there directly.

The port to keep open during the change is read from the running SSH session
on the host, so it is right even when `ansible_port` is not set or the
controller reaches the host through a forwarded port. Running with become,
set in the inventory or forced with `-e ansible_become=true`, does not get in
the way of that. The playbook then logs in on `sshd_port` at the same address:
if the host is only reachable through port forwarding, forward the new port
under the same number before the run.

When the play does not run in an SSH session, for example when it is started
on the host itself from the console or by a scheduled job, the playbook cannot
tell which port is in use and stops before it changes anything. For such a
run, set `sshd_current_connection_port_override` to the port sshd is reached
on. It has to be the same as `sshd_port`: without an SSH session a port change
cannot be confirmed. The variable has no effect when the session can be read.

When host key verification is enabled, expect the first connection to the new
port to be treated as a separate `known_hosts` entry. Review the new-port host
key rather than blindly trusting it:

```bash
ssh-keygen -F "[203.0.113.10]:2222"
ssh-keygen -R "[203.0.113.10]:2222"
ssh-keyscan -p 2222 203.0.113.10
```
