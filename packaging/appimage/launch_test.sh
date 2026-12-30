#!/usr/bin/env bash
# Tests for AppRun and launch.py: in an AppDir whose name has spaces, with a
# pretend station and pretend xdg-open, id, getent, loginctl, notify-send and
# sudo. PATH holds nothing else, so that no real one can be run. Everything
# listens on 127.0.0.1, on a free port that is not Link705's own.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
finished=no
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
# All processes of this test have the name of its folder in their command line.
processes() { ps -A -ww -o pid= -o args= | grep -F "$tmp/" | grep -v -F 'grep -F'; }
clean_up() {
  code=$?
  # Also those a case has suspended. Twice, for what was just being started.
  for _ in 1 2; do
    processes | while read -r pid _; do kill -CONT "$pid"; kill -KILL "$pid"; done
  done 2>/dev/null
  wait 2>/dev/null
  rm -rf "${tmp:?}"
  [ "$finished" = yes ] || { [ "$code" -ne 0 ] || code=1; exit "$code"; }
}
trap clean_up EXIT

for f in AppRun launch.py; do [ -f "$here/$f" ] || fail "packaging/appimage/$f is missing"; done
[ -x "$here/AppRun" ] || fail "AppRun is not executable"

python=/usr/bin/python3
[ -x "$python" ] || python=$(command -v python3) || fail "there is no python3"
# On a Mac /usr/bin/python3 only starts the real one.
python=$("$python" -c 'import sys; print(sys.executable)') || fail "python3 does not run"

# --- the AppDir -------------------------------------------------------------

app="$tmp/link70 (1)"
lib="$app/usr/lib/link705"
mkdir -p "$lib/python/bin" "$lib/lib/station/link705station" "$lib/share"
cp "$here/AppRun" "$here/launch.py" "$app/"
ln -s "$python" "$lib/python/bin/python3"
echo 1.6-beta2 > "$lib/share/version"
echo appimage > "$lib/share/kind"
: > "$lib/lib/station/link705station/__init__.py"

# The pretend station. Files in $T say how it is to behave: slow (seconds from
# the port to the first answer), exit (a code to end with at once), stop (the
# code after a stop), closing (seconds a stop takes), hold (seconds the runner
# keeps its lock after the station), wedged (a stop is not obeyed), mate (one
# more process in the station's group).
cat > "$lib/lib/station/link705station/__main__.py" <<'EOT'
import os
files = []
for fd in range(3, 64):
    try:
        os.fstat(fd)
        files.append(fd)
    except OSError:
        pass
# Not before the list: a module may open a file of its own.
import fcntl, http.server, json, select, signal, subprocess, sys, threading, time

T = os.environ["T"]


def told(name, default):
    try:
        with open(f"{T}/{name}") as f:
            return float(f.read())
    except FileNotFoundError:
        return default


def note(text):
    with open(f"{T}/station.log", "a") as f:
        f.write(text + "\n")


if sys.argv[1] == "mate":
    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(number, lambda number, frame: note(f"mate got {number}"))
    note(f"mate {os.getpid()}")
    while True:
        time.sleep(1)
if sys.argv[1] == "runner":
    lock = open(sys.argv[2], "a")
    fcntl.flock(lock, fcntl.LOCK_EX)
    print("held", flush=True)
    sys.stdin.read()
    time.sleep(told("hold", 0))
    note("released")
    os._exit(0)

args = dict(zip(sys.argv[2::2], sys.argv[3::2]))
with open(f"{T}/station.json", "w") as f:
    json.dump({"args": sys.argv[1:], "env": dict(os.environ), "cwd": os.getcwd(), "files": files,
               "leader": os.getsid(0) == os.getpid(), "json": json.__file__}, f)
note(f"started {os.getpid()}")
if told("exit", None) is not None:
    os._exit(int(told("exit", 0)))
stops, wake = os.pipe()


def term(number, frame):
    note("TERM")
    os.write(wake, b"x")


signal.signal(signal.SIGTERM, term)


class Pages(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(args["--home"] + "/share/version") as f:
            version = f.read().strip()
        body = json.dumps({"name": "link705", "kind": "appimage", "version": version}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


try:
    server = http.server.ThreadingHTTPServer(
        ("127.0.0.1", int(os.environ["LINK705_STATION_PORT"])), Pages)
except OSError:
    os._exit(3)
runner = subprocess.Popen(
    [sys.executable, "-m", "link705station", "runner", args["--run"] + "/runner.lock"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, start_new_session=True)
runner.stdout.readline()
note(f"runner {runner.pid}")
if told("mate", None) is not None:
    subprocess.Popen([sys.executable, "-m", "link705station", "mate", T + "/"])
time.sleep(told("slow", 0))
threading.Thread(target=server.serve_forever, daemon=True).start()
lifeline = int(args["--lifeline"])
while True:
    ready = select.select([stops, lifeline], [], [])[0]
    if stops not in ready:
        note("lifeline closed")
    else:
        os.read(stops, 1)
    if told("wedged", None) is None or stops not in ready:
        break
time.sleep(told("closing", 0))
runner.stdin.close()
runner.wait()
note("ended")
os._exit(int(told("stop", 0)))
EOT

# The same with short limits, for what happens when they run out. Which one runs
# out first is as with the real ones: launch.py's before that of `stop`.
short="$tmp/short (1)"
cp -R "$app" "$short"
sed -e 's/^START_LIMIT = 90 /START_LIMIT = 3 /' -e 's/^STOP_LIMIT = 50 /STOP_LIMIT = 2 /' \
  -e 's/^STOP_WAIT = 55 /STOP_WAIT = 6 /' -e 's/^GONE_LIMIT = 45 /GONE_LIMIT = 2 /' \
  -e 's/^KEEPER_LIMIT = 60 /KEEPER_LIMIT = 2 /' \
  "$here/launch.py" > "$short/launch.py"
[ "$(diff "$here/launch.py" "$short/launch.py" | grep -c '^>')" -eq 5 ] ||
  fail "launch.py's limits are not 90, 50, 55, 45 and 60 seconds"

# --- the pretend programs ---------------------------------------------------

bin="$tmp/bin"
mkdir "$bin"
ln -s "$BASH" "$bin/bash"
for p in env readlink dirname; do ln -s "$(command -v $p)" "$bin/$p"; done
cat > "$bin/id" <<'EOT'
#!/bin/sh
case "$*" in
  -u) echo "${FAKE_UID:-1000}" ;;
  -nG) echo "${FAKE_GROUPS-sam dialout}" ;;
  -un) echo sam ;;
  *) exit 1 ;;
esac
EOT
cat > "$bin/getent" <<'EOT'
#!/bin/sh
case " ${FAKE_KNOWN-dialout} " in *" $2 "*) echo "$2:x:20:" ;; *) exit 2 ;; esac
EOT
cat > "$bin/loginctl" <<'EOT'
#!/bin/sh
echo "$*" >> "$T/loginctl.log"
[ ! -e "$T/session-gone" ] || exit 1
if [ -e "$T/session-closing" ]; then echo closing; else echo active; fi
EOT
cat > "$bin/xdg-open" <<'EOT'
#!/bin/sh
exec "$FAKE_PYTHON" "$FAKE_BROWSER" "$@"
EOT
cat > "$tmp/browser.py" <<'EOT'
import os
files = []
for fd in range(3, 64):
    try:
        os.fstat(fd)
        files.append(fd)
    except OSError:
        pass
import json, sys, urllib.request
null = os.stat(os.devnull).st_rdev
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
try:
    answer = opener.open(f"http://127.0.0.1:{os.environ['LINK705_STATION_PORT']}/station", timeout=5).status
except OSError as e:
    answer = str(e)
seen = {"args": sys.argv[1:], "files": files, "answer": answer, "leader": os.getsid(0) == os.getpid(),
        "null": all(os.fstat(fd).st_rdev == null for fd in (0, 1, 2)),
        "python": [name for name in os.environ if name.startswith("PYTHON")]}
with open(os.environ["T"] + "/browser.log", "a") as f:
    f.write(json.dumps(seen) + "\n")
sys.exit(int(os.environ.get("FAKE_BROWSER_EXIT", 0)))
EOT
for p in notify-send sudo; do
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$T/%s.log"\n' "$p" > "$bin/$p"
done
chmod 755 "$bin"/{id,getent,loginctl,xdg-open,notify-send,sudo}

# Another program: DEB, OLD, FOREIGN (an answer, but not Link705's), SILENT,
# DRIP (an answer that never ends), ENDING (gone in the middle of a request).
cat > "$tmp/other.py" <<'EOT'
import http.server, json, os, sys, time
kind, port, ready = sys.argv[1], int(sys.argv[2]), sys.argv[3]


class Pages(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if kind == "ENDING":
            os._exit(0)
        if kind == "SILENT":
            time.sleep(60)
        if kind == "DRIP":
            while True:
                self.wfile.write(b"H")
                time.sleep(0.5)
        told = {"name": "link705", "kind": "deb" if kind == "DEB" else "appimage", "version": "1.5"}
        body = b"<html>" if kind == "FOREIGN" else json.dumps(told).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except OSError:
            pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Pages)
open(ready, "w").close()
server.serve_forever()
EOT

# RUN READY SECONDS: holds appimage.lock, and runner.lock for that long. After a
# TERM the first one has another number, one that stop never signals.
cat > "$tmp/again.py" <<'EOT'
import fcntl, os, signal, sys, time
run, ready, work = sys.argv[1], sys.argv[2], float(sys.argv[3])
fd = os.open(run + "/appimage.lock", os.O_RDWR | os.O_CREAT, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX)
os.write(fd, b"%d\n" % os.getpid())
runner = os.open(run + "/runner.lock", os.O_RDWR | os.O_CREAT, 0o600)
if work:
    fcntl.flock(runner, fcntl.LOCK_EX)


def term(number, frame):
    os.pwrite(fd, b"1\n", 0)
    os.ftruncate(fd, 2)


signal.signal(signal.SIGTERM, term)
open(ready, "w").close()
until = time.monotonic() + work
while time.monotonic() < until:
    time.sleep(0.1)
os.close(runner)
time.sleep(60)
EOT
# may_lock FILE: whether a runner could take it at once.
may_lock() { "$python" -c 'import fcntl, sys; fcntl.flock(open(sys.argv[1], "a"), fcntl.LOCK_EX | fcntl.LOCK_NB)' "$1" 2>/dev/null; }

# --- running it -------------------------------------------------------------

free_port() {
  "$python" -c '
import random, socket
while True:
    port = random.randrange(20000, 30000)
    with socket.socket() as s:
        try:
            s.bind(("127.0.0.1", port))
        except OSError:
            continue
    print(port)
    break'
}
# until SECONDS COMMAND...: whether it comes true within that time.
until_true() {
  local tries=$(($1 * 10)); shift
  while ! "$@" >/dev/null 2>&1; do
    tries=$((tries - 1)); [ "$tries" -gt 0 ] || return 1
    sleep 0.1
  done
}
none_left() { [ -z "$(processes)" ]; }
# fresh: a new home for the next case, once nothing of the last one runs.
cases=0
fresh() {
  until_true 10 none_left || fail "processes are left: $(processes)"
  wait
  cases=$((cases + 1))
  T="$tmp/case$cases" port=$(free_port) use=$app
  home="$T/home" run="$T/runtime/link705" url="http://localhost:$port"
  mkdir -p "$home" "$T/runtime" "$T/away" "$T/root"
  settings="$home/.config/link705"
}
# prepare [VAR=VALUE]... [-- ARG...]: the environment and the arguments of a start.
prepare() {
  vars=("PATH=$bin" "HOME=$home" "T=$T" "XDG_RUNTIME_DIR=$T/runtime" "DISPLAY=:7"
    "LINK705_STATION_PORT=$port" "LINK705_APPIMAGE_ROOT=$T/root"
    "FAKE_PYTHON=$python" "FAKE_BROWSER=$tmp/browser.py")
  args=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
  [ "$#" -eq 0 ] || shift
  args=(${1+"$@"})
}
# start NAME ...: in the background; NAME.out, NAME.err, and its number in $pid.
start() {
  local name=$1; shift
  prepare ${1+"$@"}
  (cd "$T/away" && exec env -i "${vars[@]}" "$use/AppRun" ${args[@]+"${args[@]}"}) >"$T/$name.out" 2>"$T/$name.err" </dev/null &
  pid=$!
}
# once ...: to its end; $rc, $out and $err.
once() {
  start once ${1+"$@"}
  ended "$pid"
  out=$(cat "$T/once.out") err=$(cat "$T/once.err")
}
gone() { ! kill -0 "$1"; }
# ended PID: its exit code in $rc. No case takes nearly as long as the limit.
# Bash would say on standard error that a killed one was killed.
ended() {
  local late=no
  { if until_true 90 gone "$1"; then wait "$1"; rc=$?; else late=yes; fi; } 2>/dev/null
  [ "$late" = no ] || fail "process $1 does not end"
}
says() { grep -q -x -F -- "$2" "$T/$1"; }
runs() { until_true 15 says "$1.out" "Link705 is running: $url" || fail "$1 does not run: $(tail -n 20 "$T"/*.out "$T"/*.err "$T"/station.log 2>&1)"; }
station() { sed -n 's/^started //p' "$T/station.log" | tail -1; }
starts() { if [ -f "$T/station.log" ]; then grep -c '^started' "$T/station.log"; else echo 0; fi; }
browsers() { if [ -f "$T/browser.log" ]; then grep -c . "$T/browser.log"; else echo 0; fi; }
other() { "$python" "$tmp/other.py" "$1" "$port" "$T/ready" & other=$!; until_true 10 test -e "$T/ready" || fail "the pretend program does not run"; }
# end PID: TERM and a clean end.
end() { kill -TERM "$1"; ended "$1"; [ "$rc" -eq 0 ] || fail "after TERM: exit $rc: $(cat "$T"/*.err)"; }
# json FILE EXPRESSION: true when the expression over its content d is.
json() { "$python" -c 'import json, sys; d = [json.loads(l) for l in open(sys.argv[1])][-1]; T = sys.argv[3]; sys.exit(not eval(sys.argv[2]))' "$T/$1" "$2" "$T"; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
file_lines='Link705 is running: URL
To stop it: Ctrl-C here, or "FILE stop".'
# running FILE: the text of a running one with a desktop.
running() { local t=${file_lines/URL/$url}; printf '%s\n' "${t/FILE/$1}"; }
quoted="'$app/AppRun'"

# --- a start ----------------------------------------------------------------

fresh; start a; runs a
until_true 5 test -s "$T/browser.log" || fail "no browser"
json station.json "d['args'][:7] == ['serve', '--home', '$lib', '--settings', '$settings', '--run', '$run'] and d['args'][7] == '--lifeline' and len(d['args']) == 9" ||
  fail "the station's arguments: $(cat "$T/station.json")"
json station.json "d['cwd'] == '/' and d['leader'] and len(d['files']) == 2 and int(d['args'][8]) in d['files']" ||
  fail "the station's folder, session or files: $(cat "$T/station.json")"
json browser.log "d['args'] == ['$url']" || fail "the browser: $(cat "$T/browser.log")"
[ "$(cat "$T/a.out")" = "$(running "$quoted")" ] || fail "it says: $(cat "$T/a.out")"
[ ! -s "$T/a.err" ] || fail "it complains: $(cat "$T/a.err")"
ok "no command: the station is started in / with the three folders and a lifeline, then the browser with http://localhost:<port>"
json browser.log "d['answer'] == 200 and d['files'] == [] and d['null'] and d['leader'] and d['python'] == []" || fail "the browser: $(cat "$T/browser.log")"
ok "the browser is opened after the pages answer, and holds no file of ours"
end "$pid"
grep -q -x "Stopping: the radio is returned to receive." "$T/a.out" || fail "no word at the stop: $(cat "$T/a.out")"
until_true 5 none_left || fail "left: $(processes)"
ok "a clean end leaves no process"

fresh; start a -- serve; runs a
[ "$(cat "$T/a.out")" = "$(running "$quoted")" ] || fail "serve says: $(cat "$T/a.out")"
sleep 0.5; [ "$(browsers)" -eq 0 ] || fail "serve opened a browser"
end "$pid"
fresh; start a DISPLAY= -- serve; runs a
ssh="From another computer: ssh -L 8705:127.0.0.1:8705 sam@$("$python" -c 'import socket; print(socket.gethostname())'), then open the same address there."
until_true 5 says a.out "$ssh" || fail "without a desktop it says: $(cat "$T/a.out")"
end "$pid"
fresh; start a DISPLAY=; runs a; sleep 0.5
says a.out "$ssh" && [ "$(browsers)" -eq 0 ] || fail "no command, no desktop: $(cat "$T/a.out")"
end "$pid"
ok "serve: no browser; without a desktop the address and the ssh line are printed"

fresh; mv "$bin/xdg-open" "$tmp/"; start a; runs a; sleep 0.5; kill -0 "$pid" || fail "it ended without xdg-open"
until_true 5 grep -q -F "$url" "$T/notify-send.log" || fail "without xdg-open nobody sees the address"
mv "$tmp/xdg-open" "$bin/"; end "$pid"
fresh; start a FAKE_BROWSER_EXIT=3; runs a
until_true 5 grep -q -F "$url" "$T/notify-send.log" || fail "xdg-open failed and nobody sees the address"
kill -0 "$pid" || fail "it ended when xdg-open failed"
end "$pid"
ok "xdg-open missing or failing: the address is printed, Link705 runs on"

fresh; start a "APPIMAGE=$T/Link705 (1).AppImage" "APPDIR=$app"; runs a
[ "$(cat "$T/a.out")" = "$(running "'$T/Link705 (1).AppImage'")" ] || fail "it says: $(cat "$T/a.out")"
end "$pid"
fresh; start a "APPIMAGE=$T/another.AppImage" "APPDIR=$T"; runs a
[ "$(cat "$T/a.out")" = "$(running "$quoted")" ] || fail "with another AppImage's names it says: $(cat "$T/a.out")"
end "$pid"
ok "the file to stop it with is this AppImage, not one that was named before"

# --- folders and environment ------------------------------------------------

folders() { json station.json "d['args'][4] == '$1' and d['args'][6] == '$2'" || fail "not $1 and $2: $(cat "$T/station.json")"; }
fresh; start a XDG_CONFIG_HOME="$T/conf"; runs a; folders "$T/conf/link705" "$run"
[ "$(mode "$T/conf/link705") $(mode "$run")" = "700 700" ] || fail "the modes: $(mode "$T/conf/link705") $(mode "$run")"
[ "$(cat "$run/appimage.lock")" = "$pid" ] || fail "appimage.lock: $(cat "$run/appimage.lock")"
end "$pid"
fresh; start a XDG_RUNTIME_DIR=; runs a; folders "$settings" "$settings/run"; end "$pid"
ok "settings and running folders: XDG_CONFIG_HOME, ~/.config, XDG_RUNTIME_DIR, SETTINGS/run"
fresh; start a XDG_CONFIG_HOME=conf "XDG_RUNTIME_DIR=$T/none"; runs a; folders "$settings" "$settings/run"
[ ! -e "$T/none" ] && [ ! -e "$T/away/conf" ] || fail "a folder was made that is not to be used"
end "$pid"
ok "a relative XDG_CONFIG_HOME and an XDG_RUNTIME_DIR that is not there are not used"

fresh; mkdir "$T/evil"
for f in "$T/away/json.py" "$T/evil/json.py" "$T/evil/socket.py"; do echo "open('$T/loaded', 'a').close()" > "$f"; done
start a "PYTHONPATH=$T/evil" "PYTHONHOME=$T/evil" "PYTHONSTARTUP=$T/evil/json.py" LD_LIBRARY_PATH=/kept; runs a
[ ! -e "$T/loaded" ] || fail "a file of the owner's was loaded"
json station.json "{k: v for k, v in d['env'].items() if k.startswith('PYTHON')} == {'PYTHONPATH': '$lib/lib/station', 'PYTHONSAFEPATH': '1', 'PYTHONNOUSERSITE': '1', 'PYTHONDONTWRITEBYTECODE': '1'}" ||
  fail "the station's environment: $(cat "$T/station.json")"
json station.json "d['env'].get('LD_LIBRARY_PATH') == '/kept' and T not in d['json']" || fail "the station's environment: $(cat "$T/station.json")"
end "$pid"
ok "PYTHONPATH, PYTHONHOME and a json.py in the current folder reach nothing"

# --- a second start ---------------------------------------------------------

fresh; start a; runs a; first=$pid; until_true 5 test -s "$T/browser.log" || fail "no browser"
once; [ "$rc" -eq 0 ] && [ "$out" = "Link705 is already running: $url" ] && [ "$(browsers)" -eq 2 ] || fail "a second start: exit $rc: $out $err"
once -- serve; [ "$rc" -eq 1 ] && [ "$out$err" = "Link705 is already running: $url" ] && [ "$(browsers)" -eq 2 ] || fail "a second serve: exit $rc: $out $err"
kill -0 "$first" && [ "$(starts)" -eq 1 ] || fail "the first one does not run on"
end "$first"
ok "a second start opens the browser and ends with 0; with serve it ends with 1; the first runs on"

fresh; echo 1 > "$T/slow"; start a; first=$pid; start b; second=$pid
runs_one() { [ "$(cat "$T/a.out" "$T/b.out" | grep -c -x -e "Link705 is running: $url" -e "Link705 is already running: $url")" -eq 2 ]; }
until_true 20 runs_one || fail "two starts: $(cat "$T"/[ab].*)"
says a.out "Link705 is running: $url" || { t=$first; first=$second; second=$t; }
ended "$second"; [ "$rc" -eq 0 ] || fail "the one that came second: exit $rc: $(cat "$T"/[ab].err)"
[ "$(starts)" -eq 1 ] || fail "$(starts) stations were started"
end "$first"
ok "two starts at the same moment: one station"

# 6 seconds: longer than one look, and than another program is given.
fresh; echo 6 > "$T/slow"; start a; first=$pid
until_true 10 grep -q '^runner' "$T/station.log" || fail "the station does not start"
once; [ "$rc" -eq 0 ] && [ "$out" = "Link705 is already running: $url" ] || fail "a second start beside a silent station: exit $rc: $out $err"
runs a; [ ! -s "$T/a.err" ] && [ "$(starts)" -eq 1 ] || fail "a silent station: $(cat "$T/a.err")"
end "$first"
ok "a station that has its port and does not answer yet is waited for, also by a second start"

fresh; start a; runs a; first=$pid
sleep 0.5; cp -R "$app" "$T/new"; echo 1.6 > "$T/new/usr/lib/link705/share/version"
use="$T/new"; once
[ "$rc" -eq 0 ] && [ "$out" = "Link705 is already running: $url
It is version 1.6-beta2, and this file is 1.6. To change over: \"$T/new/AppRun stop\", then start this file." ] || fail "another version: exit $rc: $out $err"
grep -q -F "It is version 1.6-beta2" "$T/notify-send.log" || fail "another version: no message after a double click"
end "$first"
ok "a second start of another version names both versions"

fresh; echo 3 > "$T/closing"; start a; runs a; kill -9 "$pid"; ended "$pid"
start b; runs b
[ "$(starts)" -eq 2 ] && [ "$(sed -n '/^ended/=;/^started/=' "$T/station.log" | tail -2 | wc -l)" -eq 2 ] &&
  [ "$(grep -e '^started' -e '^ended' "$T/station.log" | sed 's/ .*//' | tr '\n' ' ')" = "started ended started " ] || fail "the order: $(cat "$T/station.log")"
rm "$T/closing"; end "$pid"
ok "launch.py killed a moment ago: a start waits for its station to go away, then starts its own"

fresh; use=$short; other OLD; once
[ "$rc" -eq 0 ] && [ "$(starts)" -eq 0 ] && [ "$(browsers)" -eq 1 ] && [ "$(sed -n 1p "$T/once.out")" = "Link705 is already running: $url" ] || fail "another user's: exit $rc: $out $err"
once -- stop
[ "$rc" -eq 1 ] && [ "$out$err" = "Link705 is running, but this user did not start it from an AppImage. Nothing was stopped." ] || fail "stop beside another user's: exit $rc: $out $err"
kill -0 "$other" || fail "another user's was stopped"
kill "$other"
ok "one that stays is another user's: a start opens its pages, stop leaves it alone"

fresh; other DEB; once
[ "$rc" -eq 1 ] && [ "$out$err" = "Link705 is already running on this computer, from its deb package: $url. To use this file, remove the package first: sudo apt remove link705" ] || fail "the deb's: exit $rc: $out $err"
[ "$(browsers)$(starts)" = 00 ] && [ ! -e "$settings" ] || fail "beside the deb's something was opened, started or made"
once -- stop
[ "$rc" -eq 1 ] && [ "$out$err" = "Link705 is running, but this user did not start it from an AppImage. Nothing was stopped." ] || fail "stop beside the deb's: exit $rc: $out $err"
kill "$other"
ok "the deb's station: its text, exit 1, no browser, no station started"

for kind in FOREIGN SILENT DRIP; do
  fresh; other $kind; began=$(date +%s); once; took=$(($(date +%s) - began))
  [ "$rc" -eq 1 ] && [ "$out$err" = "Port $port is used by another program. Link705 needs it." ] && [ "$took" -le 5 ] && [ "$(starts)" -eq 0 ] || fail "$kind: exit $rc after $took s: $out $err"
  kill "$other"
done
fresh; echo 3 > "$T/exit"; once
[ "$rc" -eq 1 ] && [ "$out$err" = "Port $port is used by another program. Link705 needs it." ] && [ "$(starts)" -eq 1 ] || fail "the station's exit 3: exit $rc: $out $err"
ok "another program on the port, also one that never answers: exit 1 within 5 seconds"

fresh; other ENDING; start a; runs a; end "$pid"
ok "a station that ends while it is asked is not another program: a start goes on"

# --- refusals ---------------------------------------------------------------

nothing_made() { [ ! -e "$home/.config" ] && [ ! -e "$run" ] && [ "$(starts)" -eq 0 ]; }
fresh; mkdir -p "$T/root/usr/local/share/link705"; echo 1.5 > "$T/root/usr/local/share/link705/version"
for c in '' serve; do
  once -- $c
  [ "$rc" -eq 1 ] && [ "$out$err" = "This computer is a Link705 card, or was set up by install.sh. It has all of this already: open its own pages." ] && nothing_made || fail "a card: exit $rc: $out $err"
done
ok "a card's marker: exit 1, no folder made"
fresh; once FAKE_UID=0
[ "$rc" -eq 1 ] && [ "$out$err" = "Link705 does not run as root. Start it as your own user, without sudo." ] && nothing_made || fail "root: exit $rc: $out $err"
once FAKE_UID=0 -- stop
[ "$rc" -eq 1 ] && [ "$out$err" = "Link705 does not run as root. Start it as your own user, without sudo." ] && nothing_made || fail "stop as root: exit $rc: $out $err"
ok "root: exit 1, no folder made, also for stop"

needs() { echo "Your user is not in the group $1, which may open the radio's serial port. Run this once, then log out and in again: sudo usermod -aG $1 sam"; }
fresh; start a FAKE_GROUPS="sam dialouts"; runs a; [ "$(cat "$T/a.err")" = "$(needs dialout)" ] || fail "not in dialout: $(cat "$T/a.err")"
[ ! -e "$T/sudo.log" ] || fail "sudo was run"; end "$pid"
fresh; start a FAKE_GROUPS=sam FAKE_KNOWN=uucp; runs a; [ "$(cat "$T/a.err")" = "$(needs uucp)" ] || fail "not in uucp: $(cat "$T/a.err")"
[ ! -e "$T/sudo.log" ] || fail "sudo was run"; end "$pid"
fresh; start a FAKE_GROUPS=sam FAKE_KNOWN=; runs a; [ ! -s "$T/a.err" ] || fail "neither group is there: $(cat "$T/a.err")"; end "$pid"
fresh; start a FAKE_GROUPS="sam uucp" FAKE_KNOWN=uucp; runs a; [ ! -s "$T/a.err" ] || fail "in uucp: $(cat "$T/a.err")"; end "$pid"
ok "not in dialout: the one command; uucp where there is no dialout; in the group: nothing; sudo is never run"

# --- a stop -----------------------------------------------------------------

fresh; echo 1 > "$T/closing"; start a; runs a; first=$pid
once -- stop; [ "$rc" -eq 0 ] && [ -z "$out$err" ] || fail "stop: exit $rc: $out $err"
says station.log ended || fail "stop came back before the station had ended"
until_true 1 gone "$first" || fail "stop came back before launch.py had ended"
ended "$first"; [ "$rc" -eq 0 ] && [ "$(grep -c TERM "$T/station.log")" -eq 1 ] || fail "the stopped one: exit $rc: $(cat "$T/station.log")"
"$python" -c 'import socket, sys; s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1])))' "$port" || fail "the port is not free"
once -- stop; [ "$rc" -eq 0 ] && [ "$out" = "Link705 is not running." ] || fail "stop again: exit $rc: $out $err"
fresh; once -- stop; [ "$rc" -eq 0 ] && [ "$out" = "Link705 is not running." ] && nothing_made || fail "stop, never started: exit $rc: $out $err"
ok "stop ends the running one with TERM and returns after it; the port is free; nothing running: exit 0"

fresh; mkdir -m 700 "$run"; "$python" -c 'import time; time.sleep(60)' "$tmp/" & sleeper=$!
echo "$sleeper" > "$run/appimage.lock"
once -- stop; [ "$rc" -eq 0 ] && [ "$out" = "Link705 is not running." ] && kill -0 "$sleeper" || fail "an old number: exit $rc: $out $err"
kill "$sleeper"
ok "stop does not signal a process number left in an old lock file"

fresh; echo 2 > "$T/closing"; start a; runs a; kill -9 "$pid"; ended "$pid"
once -- stop; [ "$rc" -eq 0 ] && says station.log ended || fail "stop after a kill: exit $rc: $out $err"
ok "stop waits for the station of a launch.py that was killed"

fresh; echo 1 > "$T/closing"; start a; runs a; kill -INT "$pid"; until_true 5 says station.log TERM || fail "no TERM"
kill -INT "$pid"; ended "$pid"
[ "$rc" -eq 0 ] && says station.log ended && [ "$(grep -c TERM "$T/station.log")" -eq 1 ] && [ "$(grep -c Stopping "$T/a.out")" -eq 1 ] || fail "Ctrl-C twice: exit $rc: $(cat "$T/a.out" "$T/a.err" "$T/station.log")"
ok "Ctrl-C twice: one TERM to the station, exit 0 after it has ended"
# As when the runtime passes on what the whole process group got.
for code in 0 1; do
  fresh; echo 1 > "$T/closing"; echo $code > "$T/stop"; start a; runs a
  kill -TERM "$pid"; kill -TERM "$pid"; until_true 5 says station.log TERM || fail "no TERM"
  kill -TERM "$pid"; ended "$pid"
  [ "$rc" -eq $code ] && says station.log ended && [ "$(grep -c TERM "$T/station.log")" -eq 1 ] && [ "$(grep -c Stopping "$T/a.out")" -eq 1 ] && [ "$(grep -c . "$T/a.err")" -eq $code ] || fail "TERM twice: exit $rc, not $code: $(cat "$T/a.out" "$T/a.err" "$T/station.log")"
done
ok "TERM twice at once, and once more: one TERM to the station, one text, the exit of one TERM"
fresh; start a; runs a; kill -HUP "$pid"; ended "$pid"; [ "$rc" -eq 0 ] && says station.log ended || fail "HUP: exit $rc"
ok "the end of the terminal is a stop"

fresh; log="See $settings/link705.log"; echo 1 > "$T/stop"; start a; runs a; kill -INT "$pid"; ended "$pid"
[ "$rc" -eq 1 ] && [ "$(cat "$T/a.err")" = "Link705 stopped, but the radio may not be in receive: check it. $log" ] || fail "a stop that went wrong: exit $rc: $(cat "$T/a.err")"
ok "a station that ends with anything but 0 after a stop: the radio may not be in receive, exit 1"
not_well() { echo "Link705 stopped, but the radio may not be in receive: check it. See $settings/link705.log"; }
fresh; echo 1 > "$T/stop"; echo 1 > "$T/closing"; start a; runs a; first=$pid
once -- stop
[ "$rc" -eq 1 ] && [ -z "$out" ] && [ "$err" = "$(not_well)" ] || fail "stop, and the station ends with 1: exit $rc: $out $err"
ended "$first"; [ "$rc" -eq 1 ] || fail "the stopped one: exit $rc"
start b; runs b; rm "$T/stop"
once -- stop; [ "$rc" -eq 0 ] && [ -z "$out$err" ] || fail "stop after the next start: exit $rc: $out $err"
ok "stop from elsewhere says so too, exit 1; after the next start it is forgotten"

hung() { echo "Link705 did not stop within 50 seconds. The radio may not be in receive: check it. See $settings/link705.log"; }
fresh; use=$short; echo 1 > "$T/wedged"; echo 1 > "$T/mate"; start a; runs a; first=$pid
until_true 10 grep -q '^mate ' "$T/station.log" || fail "the station has no second process"
mate=$(sed -n 's/^mate //p' "$T/station.log") its=$(station)
once -- stop; [ "$rc" -eq 1 ] && [ "$err" = "$(hung)" ] && [ -z "$out" ] || fail "a stop that does not come: exit $rc: $out $err"
ended "$first"; err=$(cat "$T/a.err")
[ "$rc" -eq 1 ] && [ "$err" = "$(hung)" ] || fail "not ended in time: exit $rc: $err"
ok "a station that does not stop in time: launch.py and stop say so, both exit 1"
until_true 2 gone "$its" && ! says station.log ended || fail "the hung station was not killed"
until_true 5 says station.log released || fail "the runner does not see the station's end"
kill -0 "$mate" 2>/dev/null && ! grep -q '^mate got' "$T/station.log" || fail "another process of the station's group was signalled: $(cat "$T/station.log")"
kill -9 "$mate"
ok "the hung station is killed, so that its runner goes on; no other process of its group is"

# The runner goes on for 7 seconds after the kill: longer than the short limit.
fresh; use=$short; echo 7 > "$T/hold"; start a; runs a; first=$pid; kill -STOP "$(station)"
once -- stop; [ "$rc" -eq 1 ] && [ "$out$err" = "$(hung)" ] || fail "stop with a suspended station: exit $rc: $out $err"
ended "$first"; [ "$rc" -eq 1 ] && [ "$(cat "$T/a.err")" = "$(hung)" ] || fail "a suspended station: exit $rc: $(cat "$T/a.err")"
once -- stop; ! says station.log released || fail "the runner was done too early for this case"
[ "$rc" -eq 1 ] && [ "$out$err" = "$(hung)" ] || fail "a second stop while the runner is at work: exit $rc: $out $err"
until_true 10 says station.log released || fail "the runner of a suspended station does not go on"
once -- stop; [ "$rc" -eq 0 ] && [ "$out" = "Link705 is not running." ] || fail "stop after the runner is done: exit $rc: $out $err"
ok "a suspended station: launch.py and stop exit 1, a second stop too until its runner is done"

fresh; use=$short; echo 7 > "$T/hold"; start a; runs a; kill -STOP "$(station)"; kill -INT "$pid"; ended "$pid"
[ "$rc" -eq 1 ] && [ "$(cat "$T/a.err")" = "$(hung)" ] || fail "Ctrl-C with a suspended station: exit $rc: $(cat "$T/a.err")"
once -- stop; ! says station.log released || fail "the runner was done too early for this case"
[ "$rc" -eq 1 ] && [ "$out$err" = "$(hung)" ] || fail "stop after a Ctrl-C that went wrong: exit $rc: $out $err"
ok "stop after a Ctrl-C that went wrong does not end with 0 while the runner is at work"

fresh; echo 3 > "$T/hold"; start a; runs a; kill -9 "$(station)"; ended "$pid"
[ "$rc" -eq 1 ] || fail "a killed station: exit $rc"
once -- stop; [ "$rc" -eq 0 ] && [ "$out" = "Link705 is not running." ] && says station.log released || fail "stop after the station's own end: exit $rc: $out $err"
may_lock "$run/runner.lock" || fail "stop has kept runner.lock"
fresh; use=$short; echo 6 > "$T/hold"; start a; runs a; kill -9 "$(station)"; ended "$pid"
once -- stop; ! says station.log released || fail "the runner was done too early for this case"
[ "$rc" -eq 1 ] && [ "$out$err" = "$(hung)" ] || fail "stop after the station's own end, a slow runner: exit $rc: $out $err"
# The station ends while launch.py is suspended, so that stop still finds it.
fresh; use=$short; echo 7 > "$T/hold"; start a; runs a; first=$pid; kill -STOP "$first"; kill -9 "$(station)"
once -- stop; ! says station.log released || fail "the runner was done too early for this case"
[ "$rc" -eq 1 ] && [ "$out$err" = "$(not_well)" ] || fail "stop beside the station's own end: exit $rc: $out $err"
ended "$first"
ok "the station ended by itself: stop waits for its runner, keeps no lock, and exits 1 if it takes too long"

# As when another start takes the lock that a launch.py gave up: its number is
# another one after the TERM. The old runner may still be at work.
for work in 0 7; do
  fresh; use=$short; mkdir -m 700 "$run"
  "$python" "$tmp/again.py" "$run" "$T/ready" $work & other=$!
  until_true 10 test -e "$T/ready" || fail "the pretend holder does not run"
  once -- stop
  if [ $work = 0 ]; then
    [ "$rc" -eq 0 ] && [ -z "$out$err" ] || fail "started again since: exit $rc: $out $err"
  else
    [ "$rc" -eq 1 ] && [ "$out$err" = "$(hung)" ] || fail "started again since, the old runner at work: exit $rc: $out $err"
  fi
  kill -9 "$other"
done
ok "started again since the stop: exit 0 only when the runner is done"

fresh; mkdir -m 700 "$run"; once -- stop
[ "$rc" -eq 0 ] && [ "$out" = "Link705 is not running." ] && [ -z "$(ls -A "$run")" ] || fail "no runner.lock: exit $rc: $out $err"
mkdir "$run/runner.lock"; once -- stop
[ "$rc" -eq 1 ] && [ "$out$err" = "$(hung)" ] || fail "a runner.lock that cannot be opened: exit $rc: $out $err"
ok "no runner.lock: not running; one that cannot be opened: exit 1"

fresh; use=$short; start a; runs a; its=$(station); kill -STOP "$its"; kill -9 "$pid"; ended "$pid"
once -- stop; [ "$rc" -eq 1 ] && [ "$out$err" = "$(hung)" ] || fail "stop, no launch.py and a suspended station: exit $rc: $out $err"
kill -9 "$its"
# 7 seconds: longer than two looks at the port.
fresh; echo 7 > "$T/slow"; start a; until_true 10 grep -q '^runner' "$T/station.log" || fail "the station does not start"
kill -9 "$pid"; ended "$pid"
once -- stop; [ "$rc" -eq 0 ] && [ -z "$out$err" ] && says station.log ended || fail "stop, no launch.py and a silent station: exit $rc: $out $err"
fresh; other FOREIGN; once -- stop; [ "$rc" -eq 0 ] && [ "$out" = "Link705 is not running." ] || fail "stop beside another program: exit $rc: $out $err"
kill "$other"
ok "stop with a free lock and a silent port waits for it; exit 1 if it stays"

fresh; use=$short; start a; runs a; kill -STOP "$pid"; first=$pid
once -- stop; [ "$rc" -eq 0 ] && says station.log ended || fail "stop of one that Ctrl-Z suspended: exit $rc: $out $err"
ended "$first"
ok "stop ends one that was suspended with Ctrl-Z"

fresh; prepare
(cd "$T/away" && exec env -i "${vars[@]}" "$python" -c '
import os, signal, sys
signal.pthread_sigmask(signal.SIG_BLOCK, (signal.SIGTERM, signal.SIGINT, signal.SIGHUP, signal.SIGCHLD))
os.execv(sys.argv[1], sys.argv[1:])' "$app/AppRun") > "$T/a.out" 2> "$T/a.err" < /dev/null &
pid=$!
runs a; kill -TERM "$pid"; until_true 5 gone "$pid" || fail "TERM does nothing when the caller had blocked it"
ended "$pid"; [ "$rc" -eq 0 ] || fail "started with signals blocked: exit $rc"
ok "started with its signals blocked, it is stopped all the same"

fresh; log="See $settings/link705.log"; use=$short; echo 5 > "$T/slow"; once
[ "$rc" -eq 1 ] && says once.err "Link705 did not start within 90 seconds. $log" || fail "no answer in time: exit $rc: $out $err"
until_true 10 says station.log TERM || fail "the station that did not answer got no TERM"
ok "a start that takes too long: its text and exit 1"

fresh; log="See $settings/link705.log"; start a; runs a; kill -9 "$(station)"; ended "$pid"
[ "$rc" -eq 1 ] && [ "$(cat "$T/a.err")" = "Link705 ended unexpectedly. The radio may not be in receive: check it. $log" ] || fail "the station's own end: exit $rc: $(cat "$T/a.err")"
ok "the station ended by itself: its text and exit 1"

# --- the lifeline and the keeper --------------------------------------------

fresh; start a; runs a; kill -9 "$pid"; ended "$pid"
until_true 5 says station.log "lifeline closed" || fail "the station does not see it: $(cat "$T/station.log")"
ok "launch.py killed: the station sees the lifeline close"

# File 9 stands for the runtime's pipe: "gone" comes when its last holder ends.
# File 4 is one more, with a low number.
fresh; echo 3 > "$T/hold"; mkfifo "$T/fifo" "$T/fifo4"
{ cat "$T/fifo4"; echo gone4 > "$T/gone4"; } &
{ cat "$T/fifo"; echo gone >> "$T/station.log"; } &
start a 9>"$T/fifo" 4>"$T/fifo4"; runs a
json station.json "len(d['files']) == 2 and 9 not in d['files'] and 4 not in d['files']" || fail "the station has the inherited file: $(cat "$T/station.json")"
kill -9 "$pid" "$(station)"; ended "$pid"
sleep 1; ! says station.log gone && [ ! -e "$T/gone4" ] || fail "the file was let go while the runner was at work"
processes | grep -q -F "$app/launch.py" || fail "there is no keeper"
until_true 10 says station.log gone || fail "the keeper does not end: $(processes)"
[ "$(tail -2 "$T/station.log" | tr '\n' ' ')" = "released gone " ] || fail "the order: $(cat "$T/station.log")"
until_true 5 none_left && [ -e "$T/gone4" ] || fail "left: $(processes)"
ok "launch.py and the station killed: the keeper holds every inherited file until runner.lock is free, then ends"

fresh; echo 2 > "$T/hold"; start a; runs a
keeper=$(processes | grep -F "$app/launch.py" | while read -r p _; do [ "$p" = "$pid" ] || echo "$p"; done)
[ -n "$keeper" ] || fail "there is no keeper"
kill -INT "$keeper"; kill -TERM "$keeper"; kill -HUP "$keeper"; sleep 0.5; kill -0 "$keeper" || fail "a signal ended the keeper"
end "$pid"
ok "the keeper is ended by no INT, TERM or HUP"

# The runner's lock is a folder here, so that nobody can open it.
fresh; use=$short; echo 3 > "$T/closing"; mkdir -m 700 "$run"; mkdir "$run/runner.lock"; mkfifo "$T/fifo"
{ cat "$T/fifo"; echo gone >> "$T/station.log"; } &
start a 9>"$T/fifo"; runs a; kill -9 "$pid"; ended "$pid"
until_true 15 says station.log gone || fail "the keeper does not end: $(processes)"
[ "$(tail -2 "$T/station.log" | tr '\n' ' ')" = "ended gone " ] || fail "a keeper without runner.lock: $(cat "$T/station.log")"
ok "a keeper that cannot open runner.lock still waits for the station's end"

# --- the session ------------------------------------------------------------

fresh; start a XDG_SESSION_ID=c7; runs a; [ "$(cat "$T/loginctl.log")" = "show-session c7 -p State --value" ] || fail "loginctl: $(cat "$T/loginctl.log")"
: > "$T/session-closing"; until_true 10 gone "$pid" || fail "a closing session ends nothing"; ended "$pid"
[ "$rc" -eq 0 ] && says station.log ended || fail "a closing session: exit $rc: $(cat "$T/a.err")"
fresh; start a XDG_SESSION_ID=c7; runs a; : > "$T/session-gone"
until_true 15 gone "$pid" || fail "a session that is gone ends nothing"; ended "$pid"
[ "$rc" -eq 0 ] && [ "$(grep -c . "$T/loginctl.log")" -eq 3 ] || fail "a session that is gone: exit $rc: $(cat "$T/loginctl.log")"
fresh; start a XDG_SESSION_ID=c7 DISPLAY= -- serve; runs a; [ ! -e "$T/loginctl.log" ] || fail "asked without a desktop"; end "$pid"
fresh; mv "$bin/loginctl" "$tmp/"; start a XDG_SESSION_ID=c7; runs a; mv "$tmp/loginctl" "$bin/"
sleep 6; kill -0 "$pid" && [ ! -e "$T/loginctl.log" ] || fail "without loginctl the session was asked for"
mv "$T/runtime" "$T/removed"; until_true 10 gone "$pid" || fail "it runs on without its running folder"
ended "$pid"; [ "$rc" -eq 0 ] || fail "its running folder was removed: exit $rc: $(cat "$T/a.err")"
ok "a session that is closing is a stop; without loginctl nothing is asked"

# --- the rest ---------------------------------------------------------------

fresh; once FAKE_UID=0 -- --version; [ "$rc" -eq 0 ] && [ "$out" = "Link705 1.6-beta2" ] && [ -z "$err" ] && nothing_made || fail "--version: exit $rc: $out $err"
for c in help "serve now" "--version stop"; do
  once -- $c; [ "$rc" -eq 2 ] && [ -z "$out" ] && [ "$err" = "Usage: $quoted [serve | stop | --version]" ] && nothing_made || fail "$c: exit $rc: $out $err"
done
ok "--version prints the version and makes no folder; an unknown word is exit 2"

fresh; once FAKE_UID=0; until_true 5 test -s "$T/notify-send.log" || fail "no message without a terminal"
[ "$(cat "$T/notify-send.log")" = "Link705 $err" ] || fail "the message: $(cat "$T/notify-send.log")"
rm "$T/notify-send.log"
prepare FAKE_UID=0
env -i "${vars[@]}" "$python" -c '
import os, pty, subprocess, sys
master, slave = pty.openpty()
child = subprocess.Popen(sys.argv[1:], stdin=slave, stdout=slave, stderr=slave)
child.wait()
sys.exit(not (child.returncode == 1 and b"as root" in os.read(master, 4096)))' "$app/AppRun" || fail "in a terminal"
sleep 0.5; [ ! -e "$T/notify-send.log" ] || fail "a message in a terminal too: $(cat "$T/notify-send.log")"
ok "a message goes to notify-send only when standard error is no terminal"

until_true 10 none_left || fail "processes are left: $(processes)"
finished=yes
