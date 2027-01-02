#!/usr/bin/env bash
# The redirector on port 58080 (deploy/helpers/tci-page.py): where it sends a
# browser for each Host header, what it answers to every method, that nothing
# of a refused header comes back, that no connection is held for long and only
# so many at once, what it says when the port is taken, and its default port.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
prog="$here/../deploy/helpers/tci-page.py"
tmp=$(mktemp -d)
pid=''
cleanup() { [ -z "$pid" ] || { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; }; rm -rf "$tmp"; }
trap cleanup EXIT
fail() { echo "FAIL: $1" >&2; [ ! -s "$tmp/log" ] || cat "$tmp/log" >&2; exit 1; }
ok() { echo "ok - $1"; }

# The card's TCI programs open 58080; the other tests here give a port of their own.
grep -q -x 'PORT = 58080' "$prog" && grep -q -F 'os.environ.get("TCI_PAGE_PORT") or PORT' "$prog" \
  || fail "the program's default port is not 58080"
ok "the program's default port is 58080"

port=$(python3 -I -c 'import socket; s = socket.socket(socket.AF_INET6); s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0); s.bind(("::", 0)); print(s.getsockname()[1])')
TCI_PAGE_PORT=$port python3 -I "$prog" > "$tmp/log" 2>&1 & pid=$!

req() { curl -s -g -m 5 --noproxy '*' "$@"; }
# loc ADDRESS HOST: the Location of GET / with that Host header.
loc() { req -o /dev/null -D - -H "Host: $2" "http://$1:$port/" | tr -d '\r' | sed -n 's/^Location: //p'; }
is() { local got; got=$(loc "$1" "$2"); [ "$got" = "$3" ] || fail "Host '$2' at $1: Location '$got', not '$3'"; }

up=no
for _ in $(seq 100); do
  req -o /dev/null "http://127.0.0.1:$port/" && { up=yes; break; }
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
[ "$up" = yes ] || fail "the program does not answer on port $port"

is 127.0.0.1 TX-500MP.local:58080 http://tx-500mp.local/radio   # lower case, no port
is 127.0.0.1 tx-500mp.local http://tx-500mp.local/radio
is 127.0.0.1 192.168.1.240:58080 http://192.168.1.240/radio
is 127.0.0.1 '[FD7A::1]:58080' 'http://[fd7a::1]/radio'
is 127.0.0.1 other.example http://other.example/radio           # well formed: the pages refuse it, not this program
l63=$(printf 'a%.0s' $(seq 63))
longest="$l63.$l63.$l63.$(printf 'b%.0s' $(seq 61))"            # 253 characters
is 127.0.0.1 "$longest:58080" "http://$longest/radio"
ok "a well-formed Host is where the browser is sent: lower case, no port, IPv6 in brackets"

# The whole answer, but for the date: nothing of the Host can be in it.
whole() { req -i "$@" | tr -d '\r' | grep -v '^Date: '; }
plain=$(printf 'HTTP/1.0 302 Found\nServer: Link705 \nLocation: http://127.0.0.1/radio\nContent-Length: 0')
for bad in '[bad' 'user@tx-500mp.local' 'tx-500mp.local/x' 'a..b' '-a.local' 'a-.local' 'a b' 'tx_500mp.local' \
    'tx-500mp.local.' 'tx-500mp.local:' 'tx-500mp.local:x' 'fd7a::1' '[fe80::1%wlan0]' '[127.0.0.1]' \
    "a$l63.local" "${longest}b" "$(printf 'a%.0s' $(seq 300))"; do
  got=$(whole -H "Host: $bad" "http://127.0.0.1:$port/")
  [ "$got" = "$plain" ] || fail "refused Host '$bad': the answer is '$got'"   # also: not ::ffff:127.0.0.1
done
is '[::1]' '[bad' 'http://[::1]/radio'
ok "any other Host is sent to the address the request arrived at, and is in no answer"

got=$(whole -0 -H 'Host:' "http://127.0.0.1:$port/")
[ "$got" = "$plain" ] || fail "no Host header: '$got'"
for path in / '/a/b?c=d'; do
  got=$(whole -H 'Host:' "http://127.0.0.1:$port$path")
  [ "$got" = "$plain" ] || fail "GET $path: '$got'"
done
got=$(whole -I -H 'Host:' "http://127.0.0.1:$port/a")
[ "$got" = "$plain" ] || fail "HEAD: '$got'"
ok "no Host header, any path and HEAD: 302 with no body"

refused=$(printf 'HTTP/1.0 405 Method Not Allowed\nServer: Link705 \nAllow: GET, HEAD\nContent-Length: 0')
for method in POST PUT DELETE OPTIONS; do
  got=$(whole -X "$method" -H 'Host: secret@x' "http://127.0.0.1:$port/")
  [ "$got" = "$refused" ] || fail "$method: '$got'"
done
ok "POST, PUT, DELETE and OPTIONS: 405 with Allow, no body"

# What curl cannot send, and the silent connection.
python3 -I - "$port" <<'EOF' || fail "raw requests (above)"
import socket, sys, time
port = int(sys.argv[1])

def ask(data):
    with socket.create_connection(("127.0.0.1", port), timeout=5) as s:
        s.sendall(data)
        answer = b""
        try:
            while True:
                part = s.recv(4096)
                if not part:
                    return answer
                answer += part
        except ConnectionResetError:
            return answer

def check(what, data, status):
    answer = ask(data)
    head, _, body = answer.partition(b"\r\n\r\n")
    if not head.startswith(b"HTTP/1.0 %d " % status) or body or b"secret" in answer.lower():
        sys.exit("%s: %r" % (what, answer[:300]))
    return head

head = check("a Host on two lines", b"GET / HTTP/1.1\r\nHost: secret\r\n .local\r\n\r\n", 302)
if b"Location: http://127.0.0.1/radio" not in head:
    sys.exit("a Host on two lines: %r" % head)
check("a bad request line", b"secret secret secret secret\r\n\r\n", 400)
check("a bad version", b"GET / HTTP/secret\r\n\r\n", 400)
check("an over-long request line", b"GET /secret" + b"a" * 65536, 414)
check("an over-long header", b"GET / HTTP/1.1\r\nHost: secret" + b"a" * 65536, 431)
check("a method of no kind", b"secret / HTTP/1.1\r\n\r\n", 405)

start = time.monotonic()
silent = socket.create_connection(("127.0.0.1", port), timeout=15)
if not ask(b"GET / HTTP/1.0\r\n\r\n").startswith(b"HTTP/1.0 302 "):
    sys.exit("no answer beside a silent connection")
if time.monotonic() - start > 2:
    sys.exit("the silent connection held up another request")
if silent.recv(1) != b"":
    sys.exit("the silent connection was sent something")
if time.monotonic() - start > 12:
    sys.exit("the silent connection stayed open too long")
EOF
ok "error answers carry no request text; a silent connection is closed within 12 s and holds up nobody"

# More silent connections than the cap, then a client that never stops sending.
python3 -I - "$port" <<'EOF' || fail "many or slow connections (above)"
import select, socket, sys, time
port = int(sys.argv[1])

def connect():
    return socket.create_connection(("127.0.0.1", port), timeout=5)

def gone(s, wait):
    """The program closed s, within wait seconds."""
    if not select.select([s], [], [], wait)[0]:
        return False
    try:
        data = s.recv(4096)
    except ConnectionError:
        return True
    if data:
        sys.exit("a held connection was sent %r" % data[:100])
    return True

def answered():
    end = time.monotonic() + 3
    while time.monotonic() < end:
        try:
            with connect() as s:
                s.sendall(b"GET / HTTP/1.0\r\n\r\n")
                if s.recv(4096).startswith(b"HTTP/1.0 302 "):
                    return True
        except OSError:
            pass
        time.sleep(0.05)
    return False

if not answered():                      # and the slots of the tests before are free
    sys.exit("no answer before the cap test")
time.sleep(0.2)
held = [connect() for _ in range(32)]
over = [connect() for _ in range(8)]
for s in over:
    if not gone(s, 2):
        sys.exit("a connection above the cap of 32 was not closed at once")
if any(gone(s, 0) for s in held):
    sys.exit("a connection within the cap was closed")
held.pop().close()
if not answered():
    sys.exit("no answer after one of the held connections was closed")
for s in held + over:
    s.close()
if not answered():
    sys.exit("no answer after the held connections were closed")
time.sleep(0.2)

start = time.monotonic()
with connect() as slow:
    while True:
        try:
            slow.sendall(b"G")
        except OSError:
            break
        if gone(slow, 2):
            break
        if time.monotonic() - start > 12:
            sys.exit("a client sending a byte every 2 s was not closed within 12 s")
took = time.monotonic() - start
if not 8 < took <= 12:
    sys.exit("a client sending a byte every 2 s was closed after %.1f s" % took)
EOF
ok "32 connections at once, the rest closed at once; a trickling client is closed after 10 s"

# The port is taken: one line for the journal, no traceback.
TCI_PAGE_PORT=$port python3 -I "$prog" > "$tmp/second" 2>&1 & second=$!
for _ in $(seq 50); do kill -0 "$second" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$second" 2>/dev/null; then kill "$second"; wait "$second" 2>/dev/null; fail "a second copy on the port is still running"; fi
wait "$second"; r=$?
[ "$r" -eq 1 ] && [ "$(wc -l < "$tmp/second")" -eq 1 ] && ! grep -q Traceback "$tmp/second" \
  && grep -q "^tci-page: .*port $port: " "$tmp/second" || fail "port taken: exit $r: $(cat "$tmp/second")"
ok "with the port taken: one line naming the port and the error, exit 1"

head -n 1 "$prog" | grep -q -x '#!/usr/bin/python3 -I' && [ -x "$prog" ] || fail "not run isolated, or not executable"
ok "the program starts its Python isolated and is executable"

kill -0 "$pid" 2>/dev/null || fail "the program has ended"
[ ! -s "$tmp/log" ] || fail "the program wrote something"
ok "nothing is printed or logged for a request"
