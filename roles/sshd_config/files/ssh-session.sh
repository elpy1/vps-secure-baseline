# Prints two lines about the SSH session a command runs in: the user who
# logged in, and SSH_CONNECTION as sshd set it for that login. The second
# line is empty when the command does not run in an SSH session.
#
# usage: sh -c "<this text>"
#
# sudo removes SSH_CONNECTION from the environment and changes the user, so a
# task that runs with become sees neither. The processes above it still do.
# This goes up the process tree to the nearest process that was started with
# SSH_CONNECTION, and from there to the first process of that login, which
# belongs to the user who logged in.
connection_of() {
  { tr '\0' '\n' < "/proc/$1/environ"; } 2>/dev/null |
    sed -n 's/^SSH_CONNECTION=//p' | head -n 1
}

parent_of() {
  sed -n 's/^PPid:[[:space:]]*//p' "/proc/$1/status" 2>/dev/null
}

# The real user id of a process: the first number of its Uid line.
uid_of() {
  sed -n 's/^Uid:[[:space:]]*\([0-9]*\).*/\1/p' "/proc/$1/status" 2>/dev/null
}

pid=$$
connection=
while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
  connection=$(connection_of "$pid")
  [ -z "$connection" ] || break
  pid=$(parent_of "$pid")
done

user=
if [ -n "$connection" ]; then
  while :; do
    parent=$(parent_of "$pid")
    if [ -z "$parent" ] || [ "$parent" -le 1 ]; then
      break
    fi
    [ "$(connection_of "$parent")" = "$connection" ] || break
    pid=$parent
  done
  uid=$(uid_of "$pid")
  [ -z "$uid" ] || user=$(getent passwd "$uid" | cut -d: -f1)
fi
[ -n "$user" ] || user=$(id -un)

printf '%s\n%s\n' "$user" "$connection"
