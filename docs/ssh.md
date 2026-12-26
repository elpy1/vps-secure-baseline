# SSH configuration and troubleshooting

[Back to the README](../README.md) · [Configuration reference](configuration.md)

The SSH role checks for common access failures before applying changes.
These checks reduce risk; they do not guarantee access under every
configuration. The baseline is intended for new VPS hosts. Read
[known limits](#known-limits) before using custom authentication or networking.

## Port changes

When changing `sshd_port`, the playbook retains the old SSH port until it
confirms a connection on the new server-side port:

1. It checks that the final firewall policy permits `sshd_port`, then opens
   both the current and new port in the firewall and sshd.
2. It reconnects and reads which port the new session reached on the host.
   Only after confirming the new port does it remove the old sshd listener,
   transitional firewall allowance and any old SELinux label it manages.

Before running, allow the new port in provider firewalls/security groups.
After a successful change, update the host's `ansible_port` in inventory
so later runs connect there directly.

### If the new connection fails

If the new port is blocked, or a connection succeeds but still reaches the
old server-side port, the play stops before removing the old listener and
firewall allowance. Fix the routing, firewall or connection settings and
rerun. Check that a fresh login works before closing your existing session.

The current port is read from the live SSH session, including when using
sudo or forcing `-e ansible_become=true`. An inventory port number may be
an external forwarded port, so it is not used as a substitute for the
server-side port.

For the new connection, Ansible uses `sshd_port` at the same address. If
you use port forwarding, forward that external port number to the new
server-side port before running. A port forced through extra variables
such as `-e ansible_ssh_port=22` cannot be replaced by the playbook and can
prevent the transition.

### Host key verification

A new SSH port has a separate `known_hosts` entry. If Ansible stops because
the key is not known there, make a manually verified connection on the new
port and rerun. Compare its host key with the already trusted key for the
same host or a fingerprint obtained through the provider console.

To inspect an existing entry:

```bash
ssh-keygen -F "[203.0.113.10]:2222"
```

`ssh-keyscan` collects candidate keys; it does not verify their identity.
Only remove a stale entry after checking that the key change is legitimate.

## Authentication checks

Password authentication is disabled by default. Before changing the host,
the playbook requires a non-empty `authorized_keys` file for at least one
checked user. The default list includes the inventory's SSH user and the
user identified from the running session.

Set `sshd_authorized_keys_check_users` to change that list. For external
authentication such as `AuthorizedKeysCommand` or SSH certificates,
`sshd_skip_authorized_keys_check: true` bypasses the file check. A non-empty
file alone does not prove that a particular key can authenticate; confirm
key-based access before deployment.

When logged in as root, the role also refuses
`sshd_permit_root_login: no` or `forced-commands-only`. If password
authentication remains enabled globally but root is restricted to keys,
it additionally requires a non-empty root `authorized_keys` file. With
passwords disabled globally, the general file check above applies.

Use a sudo-capable login if you intend to disable root access.
`sshd_skip_root_login_check: true` bypasses the root-specific guard when
shutting root out is intentional and another login is available. It does
not bypass the separate authorized-keys check.

`sshd_permit_root_login` accepts `yes`, `no`, `prohibit-password` and
`forced-commands-only`. Unquoted YAML `yes`/`no` values are accepted too.

## Configuration checks and rollback

The role writes `/etc/ssh/sshd_config.d/00-baseline.conf`, validates the
configuration with `sshd -t`, and compares global `sshd -T` output with
the intended settings before reloading or handing over sshd.

Every run reloads sshd, so that the running daemon uses the checked
configuration even if an earlier run was interrupted before its reload.
The reload keeps open sessions and is reported as a change only when the
drop-in changed.

A failed install or configuration check restores the previous managed
drop-in, or removes the new one if none existed, and leaves the running
sshd untouched. Common causes include:

- The main configuration does not include `sshd_config.d`.
- Another file sets an option before the baseline drop-in; sshd normally
  uses the first value it reads.
- Extra `Port` or explicitly ported `ListenAddress` lines add listeners the
  baseline does not configure. `Port` lines accumulate instead of following
  the usual first-value rule.

Set `sshd_verify_effective_settings: false` only when a difference from the
global baseline is intentional. The check does not evaluate per-user
`Match` blocks or options passed on sshd's command line.

### Preserving the session address

A separate check compares the current session's destination address and
port with the configured listeners. It rejects configurations that would
stop listening there, including pending `ListenAddress` or `AddressFamily`
restrictions. IPv6 link-local addresses are compared with their interface
scope. Listeners with `rdomain` do not count because the role cannot
establish whether the session arrived through that routing domain.

This check still runs with `sshd_verify_effective_settings: false` and
can refuse a converged host too, because every run reloads sshd. Correct
the conflicting configuration before rerunning.

## Ubuntu socket activation

On Debian-family hosts using `ssh.socket`, the role switches to
`ssh.service` so the sshd configuration controls listening ports. It first
writes and checks the new configuration, then performs the handover in an
independent systemd unit on the host.

The handover briefly stops new connections while switching units;
established sessions remained open in the tested scenarios. If the service
fails to start or the listener checks fail, the script attempts to restore
socket activation and stops the play. The new drop-in remains in place,
so a rerun can attempt the handover again.

For the default unit names, inspect a failure with:

```bash
sudo journalctl -u baseline-sshd-handover
sudo systemctl status ssh.socket ssh.service
```

Recovery here covers the handover checks. It is not a rollback of every
later failure, and matching a listener does not prove that every network
path can reach it; see [known limits](#known-limits).

## SELinux ports

On SELinux-enabled Rocky/Alma hosts, non-default SSH ports are added to
`ssh_port_t`. When the port changes, the role removes only the previous
custom port label recorded as managed by this repository, after sshd has
stopped listening on that port.

## Local runs and standalone role use

Without a readable SSH session, such as a console or scheduled local run,
the playbook stops before applying roles. Set
`sshd_current_connection_port_override` to the host's current SSH port
for that use case. It must equal `sshd_port`: without an SSH session the
playbook cannot confirm a port change. The override does not replace a
port read successfully from a session.

The SSH role used by itself does not orchestrate a reconnect. It therefore
refuses to remove the current session's port. Use `site.yml` to change
ports, or supply the current port in `sshd_transition_ports` and manage
the reconnect and cleanup yourself.

## Known limits

- **VRF-dependent SSH paths are not supported.** A socket bound to a VRF
  can be replaced by an unbound service listener that passes the address
  check but cannot accept that VRF's connections. The final wait can fail
  after access has already been lost. The `rdomain` refusal does not cover
  restrictions configured solely in the socket unit.
- **Global configuration checks do not cover every effective setting.**
  `Match` blocks and sshd command-line options need separate review.
- **A port can belong to another daemon.** A local port check alone does
  not establish SSH access; the port-change sequence also verifies a new
  Ansible login before removing the old port.
