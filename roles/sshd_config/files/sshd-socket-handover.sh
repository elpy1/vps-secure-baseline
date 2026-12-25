# Switches sshd on a Debian-family host from socket activation to a plain
# service. The sshd_config role runs this text with "sh -c" as a systemd unit
# of its own (systemd-run), so that it finishes even when the SSH session
# that started it goes away.
#
# usage: sh -c "<this text>" sh <service unit> <socket unit> "<port> ..."
#          [<address>]
#
# The ports are those sshd has to listen on afterwards, and the address is
# the one of this host that the SSH session of the play arrived on. The
# socket can have been set to another port than the sshd configuration
# names, and an address that sshd is limited to, in its configuration or on
# its command line, has no effect while sshd is started through the socket.
# The service would then come up where nobody logs in.
#
# systemd substitutes variables in a command before it runs it: a dollar sign
# followed by an opening brace starts one, and two dollar signs become one.
# Use neither in this file.
#
# Enabling the service while the socket-activated sshd runs can make systemd
# lose track of that process: cloud-init refers to sshd.service, a name that
# only becomes an alias of ssh.service when that is enabled, and the reload
# that follows can drop the running state. The service then looks stopped, a
# second sshd is started and cannot bind the port, its failure removes
# /run/sshd, and the first sshd refuses every new login.
#
# So: change what the next boot starts without a reload, stop both units
# while systemd still knows the process, reload, and start the service. For
# the moment in between nothing accepts new connections. Open sessions carry
# on.
service=$1
socket=$2
ports=$3
# An address of one interface only, such as fe80::1, comes with the name of
# that interface behind it. Leave the name out: cut at the first character
# that cannot be part of an address.
address=$(echo "$4" | sed 's/[^0-9A-Fa-f.:].*//')
case $address in
  *:*) every=:: ;;
  *) every=0.0.0.0 ;;
esac

# Succeeds when sshd listens on port $1 for connections to that address: on
# the address itself, or on every address of its family, which "ss" prints
# as 0.0.0.0, as [::] or, for both families at once, as *. Without an
# address, any sshd that listens on the port will do.
listens() {
  if [ -z "$address" ]; then
    ss -H -ltnp "sport = :$1" | grep -q '"sshd"'
    return
  fi
  ss -H -ltnp "sport = :$1" | grep '"sshd"' | awk '{ print $4 }' |
    sed -e 's/:[0-9]*$//' -e 's/[][]//g' -e 's/[^0-9A-Fa-f.:*].*//' |
    grep -q -x -F -e "$address" -e "$every" -e '*'
}

systemctl --no-reload enable "$service" || exit 1
systemctl --no-reload disable "$socket" || exit 1
systemctl stop "$socket" "$service" ||
  echo "stopping $socket and $service failed, carrying on"

# An sshd that systemd lost track of earlier still listens, and would keep
# the port from the new one.
tries=0
while [ "$tries" -lt 10 ]; do
  stale=
  for pid in $(ss -H -ltnp | grep -o '"sshd",pid=[0-9]*' | cut -d= -f2 | sort -u); do
    if grep -q "/$service\$" "/proc/$pid/cgroup" 2>/dev/null; then
      stale="$stale $pid"
      if [ "$tries" -lt 5 ]; then
        kill "$pid" 2>/dev/null
      else
        kill -9 "$pid" 2>/dev/null
      fi
    fi
  done
  [ -n "$stale" ] || break
  echo "ended an sshd that systemd had lost track of, pid$stale"
  tries=$((tries + 1))
  sleep 1
done

systemctl daemon-reload
systemctl reset-failed "$service" 2>/dev/null
if systemctl start "$service"; then
  missing=
  for port in $ports; do
    tries=0
    until listens "$port"; do
      tries=$((tries + 1))
      if [ "$tries" -ge 5 ]; then
        missing="$missing $port"
        break
      fi
      sleep 1
    done
  done
  [ -n "$missing" ] || exit 0
  if [ -n "$address" ]; then
    echo "$service started, but sshd does not listen on port$missing of $address"
  else
    echo "$service started, but sshd does not listen on port$missing"
  fi
else
  echo "$service did not start"
fi

# Back to socket activation. The service is stopped first, so that a restart
# systemd may have scheduled for it cannot take the port ahead of the socket.
# The service stays enabled. Next to the socket that does no harm: it is then
# started with the listeners of the socket and does not bind the port itself.
echo "going back to socket activation"
systemctl enable "$socket"
systemctl stop "$service"
systemctl start "$socket" || exit 3
exit 2
