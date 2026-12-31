# Test rig: two MariaDB nodes on one container host, each on its own network plus
# a shared "link" network that stands in for the wire between two servers.
# Cutting the link is the partition. The nodes are started with the real
# `mariaduet up`, so the scenarios exercise the same path an operator uses.
# shellcheck shell=bash
CT=${MARIADUET_RUNTIME:-podman}
# no podman on this host (a Mac with Docker Desktop, for one) but docker is there: use it
if [ -z "${MARIADUET_RUNTIME:-}" ] && ! command -v podman >/dev/null 2>&1 && command -v docker >/dev/null 2>&1; then CT=docker; fi
IMG=${MARIADUET_IMAGE:-docker.io/library/mariadb:11.8}
PA=${MARIADUET_TEST_PORT_A:-13306}
PB=${MARIADUET_TEST_PORT_B:-23306}
LINK_SUBNET=10.98.0.0/24
IP_A=10.98.0.11
IP_B=10.98.0.12
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# A fresh name and a private child directory are allocated even if KEEP=1.
WORK=$(python3 "$ROOT/test/sandbox.py" new "$CT" "$$") || exit 2
RIG=${WORK##*/}
readonly RIG WORK
echo "Test run $RIG" >&2
finish_sandbox() {
  if [ "${KEEP:-0}" = 1 ]; then
    echo "Retained $RIG. After this shell exits, run make clean RUN=$RIG" >&2
  else
    python3 "$ROOT/test/sandbox.py" finish "$WORK" "$$"
  fi
}
SERVERS=
# serve_stop: end the `mariaduet serve` processes a scenario started
# shellcheck disable=SC2086
serve_stop() { [ -z "$SERVERS" ] || kill $SERVERS 2>/dev/null; SERVERS=; }
sandbox_exit() {
  local result=$?
  serve_stop
  finish_sandbox || result=1
  exit "$result"
}
trap sandbox_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
M="python3 $ROOT/bin/mariaduet"
UP_EXTRA=${MARIADUET_UP_EXTRA:-}
export MARIADUET_RUNTIME=$CT MARIADUET_IMAGE=$IMG

# ct_rm SECONDS NAME...: remove containers, giving each SECONDS to stop first.
# `podman rm` takes the grace period itself (-t). `docker rm` has no such option
# (docker 29.7: "unknown shorthand flag: 't' in -t", nothing is removed), so with
# docker it is stop, then rm; -v also drops the anonymous volumes of the container.
ct_rm() {
  local t=$1 c rc=0; shift
  for c in "$@"; do
    if [ "$CT" = docker ]; then $CT stop -t "$t" "$c" >/dev/null 2>&1; $CT rm -f -v "$c" || rc=1
    else $CT rm -f -t "$t" "$c" || rc=1; fi
  done
  return $rc
}

# now_ns: nanoseconds since the epoch. `date +%s%N` where date knows %N (GNU date;
# the date of macOS 26.5 does too). A date that does not know it prints something
# that is not a number: then perl (Time::HiRes), then python3. Decided once, here.
case "$(date +%s%N 2>/dev/null)" in
  ''|*[!0-9]*)
    if perl -MTime::HiRes -e 1 >/dev/null 2>&1; then
      now_ns() { perl -MTime::HiRes=gettimeofday -e '($s, $u) = gettimeofday; printf "%d%06d000\n", $s, $u'; }
    else
      now_ns() { python3 -c 'import time; print(int(time.time() * 1000000) * 1000)'; }
    fi ;;
  *) now_ns() { date +%s%N; } ;;
esac

rig_down() {
  ct_rm 20 ${RIG}-a ${RIG}-b >/dev/null 2>&1
  $CT volume rm ${RIG}-a-data ${RIG}-b-data >/dev/null 2>&1
  $CT network rm ${RIG}-link ${RIG}-lan-a ${RIG}-lan-b >/dev/null 2>&1
  rm -rf "$WORK/conf-a" "$WORK/conf-b"
  return 0
}

rig_clean() { rig_down; }

node_opts() { # the options that describe node a|b on the rig
  local n=$1 id port ip peer link
  if [ "$n" = a ]; then
    id=1 port=$PA ip=$IP_A peer=$IP_B
  else
    id=2 port=$PB ip=$IP_B peer=$IP_A
  fi
  # Podman may replace the DNS gateway when this link is cut. The two
  # addresses are already fixed by linkheal and linkheal_a. Docker still
  # exercises a peer configured by name.
  if [ "$CT" = docker ]; then
    link="name=${RIG}-link,ip=$ip"
    if [ "$n" = a ]; then peer=$RIG-b; else peer=$RIG-a; fi
  else
    link="${RIG}-link:ip=$ip"
  fi
  echo "--name ${RIG}-$n --node-id $id --peer $peer --secret-file $WORK/secret --conf $WORK/conf-$n --data ${RIG}-$n-data --network ${RIG}-lan-$n --network $link --publish 127.0.0.1:$port:3306 $UP_EXTRA"
}
# shellcheck disable=SC2046
node_up() { local n=$1; shift; $M up $(node_opts "$n") "$@"; }   # the real `mariaduet up`
# The t06 writer runs on B. The link has fixed addresses even when it has no DNS.
kill_client_options() {
  printf '[client]\nuser=t06writer\npassword=%s\nhost=%s\n' "$1" "$IP_A"
}

# Each successful SELECT writes exactly one key, in order. Reject a truncated
# last line and gaps in the middle, even if the last key matches the line count.
confirmed_keys() {
  [ "$(tail -c 1 "$1" | wc -l | tr -d ' ')" = 1 ] || return 1
  awk '"x" $0 != "x" NR { bad=1; exit } END { if (bad || !NR) exit 1; print NR }' "$1"
}

Ma() { local c=$1; shift; $M "$c" --name ${RIG}-a "$@"; }
Mb() { local c=$1; shift; $M "$c" --name ${RIG}-b "$@"; }

# q NODE [client options]: SQL as local root, through the client inside the container
q() { local n=$1; shift; $CT exec -i "${RIG}-$n" mariadb --defaults-extra-file=/etc/mariaduet/local.cnf -N -B "$@"; }

ms() { echo $(( $(now_ns) / 1000000 )); }

# waitq NODE SQL EXPECTED [SECONDS] -> prints elapsed ms, fails on timeout. Each try starts a client (~0.15 s).
waitq() {
  local n=$1 sql=$2 want=$3 limit=${4:-30} t0
  t0=$(ms)
  while :; do
    [ "$(q "$n" -e "$sql" 2>/dev/null)" = "$want" ] && { echo $(( $(ms) - t0 )); return 0; }
    [ $(( $(ms) - t0 )) -ge $(( limit * 1000 )) ] && return 1
    sleep 0.1
  done
}

# applied FROM TO [SECONDS]: wait until TO has applied everything FROM has written so far
applied() {
  local pos; pos=$(q "$1" -e 'select @@gtid_binlog_pos' 2>/dev/null)
  [ -z "$pos" ] || [ "$(q "$2" -e "select master_gtid_wait('$pos', ${3:-120})" 2>/dev/null)" = 0 ]
}
both_caught() { applied a b "${1:-120}" && applied b a "${1:-120}"; }

# settled NODE [SECONDS]: wait until NODE has dealt with everything its peer has written so far: either applied
# it, or stopped at it (the apply thread is stopped with an error). Fails on timeout. This is what to wait for
# before looking at a conflict; how long a change takes to arrive after a cut is not the same on every host.
settled() {
  local n=$1 peer limit=${2:-60} pos t0
  if [ "$n" = a ]; then peer=b; else peer=a; fi
  pos=$(q "$peer" -e 'select @@gtid_binlog_pos' 2>/dev/null); t0=$(ms)
  while :; do
    case "$(sqlthread "$n" 2>/dev/null)" in stopped*) return 0 ;; esac
    if [ -z "$pos" ] || [ "$(q "$n" -e "select master_gtid_wait('$pos', 1)" 2>/dev/null)" = 0 ]; then return 0; fi
    [ $(( $(ms) - t0 )) -ge $(( limit * 1000 )) ] && return 1
  done
}
both_settled() { settled a "${1:-60}" && settled b "${1:-60}"; }

wait_healthy() { for _ in $(seq 60); do Ma status --timeout 3 >/dev/null 2>&1 && Mb status --timeout 3 >/dev/null 2>&1 && return 0; sleep 1; done; echo "not healthy:" >&2; Ma status --timeout 3 >&2; return 1; }

rig_networks() {
  "$CT" network create --subnet "$LINK_SUBNET" "$RIG-link" >/dev/null || return 1
  # With the test link disconnected, a Podman node must have no
  # default route through which it could look for that address.
  local side
  for side in a b; do
    if [ "$CT" = podman ]; then
      "$CT" network create --internal "$RIG-lan-$side" >/dev/null || return 1
    else
      "$CT" network create "$RIG-lan-$side" >/dev/null || return 1
    fi
  done
}

rig_up() {
  rig_down; mkdir -p "$WORK"
  rig_networks || return 1
  [ -s "$WORK/secret" ] || (umask 077; $M secret > "$WORK/secret")
  node_up a --first >/dev/null || return 1
  node_up b >/dev/null || return 1
  wait_healthy
}

free_port() { python3 -c 'import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# http_until SECONDS PORT/PATH=CODE...: wait until all of them answer like that; prints the milliseconds it took
# http_sample SECONDS PORT/PATH...: ask them every 50 ms; prints how often each combination of answers was seen
http_ask() { python3 -c 'import http.client, sys, time
def code(port, path):
    c = http.client.HTTPConnection("127.0.0.1", int(port), timeout=3)
    try:
        c.request("GET", "/" + path)
        return c.getresponse().status
    except OSError:
        return 0
    finally:
        c.close()
t0, limit, seen = time.monotonic(), float(sys.argv[2]), {}
want = [w.replace("=", "/").split("/") for w in sys.argv[3:]]
while True:
    got = [code(w[0], w[1]) for w in want]
    if sys.argv[1] == "until" and got == [int(w[2]) for w in want]:
        print(int((time.monotonic() - t0) * 1000)); sys.exit(0)
    key = "+".join(map(str, got))
    seen[key] = seen.get(key, 0) + 1
    if time.monotonic() - t0 > limit:
        if sys.argv[1] == "until":
            print("got", got); sys.exit(1)
        print(" ".join("%s:%d" % item for item in sorted(seen.items()))); sys.exit(0)
    time.sleep(0.05)' "$@"; }
http_until() { http_ask until "$@"; }
http_sample() { http_ask sample "$@"; }
http_body() { python3 -c 'import sys, urllib.request
print(urllib.request.urlopen("http://127.0.0.1:%s/%s" % tuple(sys.argv[1:]), timeout=3).read().decode())' "$@"; }

linkcut() { $CT network disconnect ${RIG}-link ${RIG}-b; }
linkheal() { $CT network connect --ip $IP_B ${RIG}-link ${RIG}-b; }
# the same cut made on A's side, for when B's container is being replaced
linkcut_a() { $CT network disconnect ${RIG}-link ${RIG}-a; }
linkheal_a() { $CT network connect --ip $IP_A ${RIG}-link ${RIG}-a; }

# show SQL -> "A=[..] B=[..]"
show() { printf 'A=[%s] B=[%s]' "$(q a -e "$1" 2>&1 | tr '\n\t' ' /' | sed 's/ $//')" "$(q b -e "$1" 2>&1 | tr '\n\t' ' /' | sed 's/ $//')"; }
val() { q "$1" -e "select ifnull((select v from app.t where id=$2), '(gone)')"; }

# sqlthread NODE -> "running" or "stopped, error N": the thread that applies the peer's changes
sqlthread() { $CT exec -i "${RIG}-$1" mariadb --defaults-extra-file=/etc/mariaduet/local.cnf -E -e 'show slave status' | awk '/Slave_SQL_Running:/{r=$2} /Last_SQL_Errno:/{e=$2} END{ if (r=="Yes") print "running"; else print "stopped, error " e }'; }

# What ran where, printed at the top of every run so that a saved log says by itself which versions it measured.
# No host name, no user name, no address: a log is meant to be published as it is.
TOOL_VERSION=$($M --version | sed 's/^mariaduet //')
env_header() {
  local os cpu mem
  case "$(uname -s)" in
    Linux)  os=$(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME"); cpu=$(nproc 2>/dev/null); mem=$(awk '/^MemTotal:/{print $2 * 1024}' /proc/meminfo 2>/dev/null) ;;
    Darwin) os="macOS $(sw_vers -productVersion 2>/dev/null)"; cpu=$(sysctl -n hw.ncpu 2>/dev/null); mem=$(sysctl -n hw.memsize 2>/dev/null) ;;
  esac
  echo "# tool: mariaduet $TOOL_VERSION, python $(python3 -c 'import platform; print(platform.python_version())'), bash $BASH_VERSION"
  echo "# host: $(uname -srm), ${os:-unknown OS}, ${cpu:-?} CPUs, ${mem:-?} B memory"
  if [ "$CT" = docker ]; then
    # with Docker Desktop the engine is a Linux VM with its own kernel, CPU count and memory
    echo "# runtime: docker client $($CT version --format '{{.Client.Version}}' 2>/dev/null), engine $($CT version --format '{{.Server.Version}} {{.Server.Os}}/{{.Server.Arch}}' 2>/dev/null), $($CT info --format '{{.OperatingSystem}}, kernel {{.KernelVersion}}, {{.NCPU}} CPUs, {{.MemTotal}} B memory' 2>/dev/null)"
  else
    echo "# runtime: $($CT --version), rootless $($CT info --format '{{.Host.Security.Rootless}}' 2>/dev/null), $($CT info --format '{{.Host.OCIRuntime.Name}}, network {{.Host.NetworkBackend}}, storage {{.Store.GraphDriverName}}' 2>/dev/null)"
  fi
}
# After the rig is up, so that the image is there even where `up` had to pull it first.
image_header() {
  local id
  id=$($CT image inspect --format '{{.Id}}' "$IMG" 2>/dev/null)
  echo "# image: $IMG, id sha256:${id#sha256:}, $($CT image inspect --format '{{.Os}}/{{.Architecture}}' "$IMG" 2>/dev/null), digest $($CT image inspect --format '{{range .RepoDigests}}{{.}} {{end}}' "$IMG" 2>/dev/null | sed 's/ $//; s/^$/none (image was loaded, not pulled)/')"
  echo "# server: A $(q a -e 'select @@version'), B $(q b -e 'select @@version')"
}

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "  ok    $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

# An early return or a scenario with no checks must not silently pass.
run_scenario() {
  local before_pass=$PASS before_fail=$FAIL scenario_rc=0 scenario_skipped=0
  "$1" || scenario_rc=$?
  [ "$FAIL" = "$before_fail" ] || return 0
  if [ "$scenario_rc" != 0 ]; then
    bad "$1 returned $scenario_rc before completing"
  elif [ "$PASS" = "$before_pass" ] && [ "$scenario_skipped" = 0 ]; then
    bad "$1 produced no checks"
  fi
}
skip_scenario() { scenario_skipped=1; echo "  skipped: $*"; }
