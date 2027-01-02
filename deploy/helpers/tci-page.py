#!/usr/bin/python3 -I
"""tci-page: port 58080 opens the Radio tab.

Installed as /usr/local/lib/link705/tci-page, run as link705 by
link705-tci-page.service, which runs while TCI is on, with either TCI server.
A TCI program on a phone opens http://<card>:58080 for the radio's settings;
on the card those are on the Radio tab.

On port 58080, IPv4 and IPv6:

  - GET or HEAD, any path: 302 to http://<host>/radio, no body;
  - any other method: 405, Allow: GET, HEAD, no body.

<host> is the name in the Host header when it is well formed (an IPv4
address, an IPv6 address in brackets, or a host name of letters, digits,
hyphens and dots; each with or without a port), in lower case and without
the port. Anything else counts as no name, and <host> is then the address the
request arrived at. Whether a name is the card's is not asked here: the pages
check that themselves, and the browser was already asking for it.

Nothing else of a request is used, no error answer repeats any of it, and
nothing is stored or logged for it. The program reads no file and opens no
connection.

A connection is for one request. At most 32 are handled at once; one more is
closed at once. A connection is closed 10 seconds after it was accepted,
whatever its client sends or does not send. A port that cannot be listened on
(another program has it) is one line on stderr and exit 1.

TCI_PAGE_PORT (58080) is for the tests. Standard library only.
"""
import http.server
import ipaddress
import os
import re
import socket
import socketserver
import sys
import threading

PORT = 58080
# Connections handled at once, and the seconds each one has, accept to close.
# Without both, slow clients could use up the process's files.
AT_ONCE = 32
DEADLINE = 10

LABEL = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
NAME = re.compile(r"(%s(?:\.%s)*)(?::[0-9]{1,5})?" % (LABEL, LABEL))
# No "%": ipaddress would take a zone after it.
BRACKETS = re.compile(r"\[([0-9A-Fa-f:.]+)\](?::[0-9]{1,5})?")


def host_name(header):
    """The well-formed name in a Host header, in lower case, without the port,
    an IPv6 address in brackets; else None."""
    value = (header or "").strip(" \t")
    found = BRACKETS.fullmatch(value)
    if found:
        try:
            ipaddress.IPv6Address(found[1])
        except ValueError:
            return None
        return "[%s]" % found[1].lower()
    found = NAME.fullmatch(value)
    if found and len(found[1]) <= 253:
        return found[1].lower()
    return None


def arrival(sockname):
    """The address a request arrived at, as a URL writes it: IPv4 for
    ::ffff:a.b.c.d, brackets for IPv6, without the zone."""
    address = ipaddress.ip_address(sockname[0].partition("%")[0])
    if address.version == 4:
        return str(address)
    if address.ipv4_mapped:
        return str(address.ipv4_mapped)
    return "[%s]" % address


def cut(request):
    """End a connection that has had its time: its reads and writes return."""
    try:
        request.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass                    # gone already


class Redirect(http.server.BaseHTTPRequestHandler):
    server_version = "Link705"
    sys_version = ""
    # So that the answer to a request line that cannot be read has a status.
    default_request_version = "HTTP/1.0"

    def do_GET(self):
        host = host_name(self.headers.get("Host")) or arrival(self.connection.getsockname())
        self.answer(302, "Location", "http://%s/radio" % host)

    do_HEAD = do_GET

    def answer(self, code, name=None, value=None):
        self.send_response(code)
        if name:
            self.send_header(name, value)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def send_error(self, code, message=None, explain=None):
        """The base class's errors without their pages, which repeat the
        request. Its 501 is a method there is no do_ for: every method but GET
        and HEAD."""
        if code == 501:
            self.answer(405, "Allow", "GET, HEAD")
        else:
            self.answer(code)

    def log_message(self, format, *args):
        pass


class Server(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, address, handler):
        self.free = threading.BoundedSemaphore(AT_ONCE)
        super().__init__(address, handler)

    def process_request(self, request, client_address):
        if not self.free.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.free.release()             # no thread was started
            raise

    def process_request_thread(self, request, client_address):
        timer = threading.Timer(DEADLINE, cut, (request,))
        timer.daemon = True
        try:
            timer.start()
        except RuntimeError:                # no thread for the deadline
            self.free.release()
            self.shutdown_request(request)
            return
        try:
            super().process_request_thread(request, client_address)
        finally:
            timer.cancel()
            self.free.release()

    def server_bind(self):
        # One socket for IPv4 and IPv6. Not HTTPServer's server_bind, which
        # looks the address's name up.
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        socketserver.TCPServer.server_bind(self)

    def handle_error(self, request, client_address):
        # A client that went away is not worth a line in the journal.
        if not isinstance(sys.exc_info()[1], OSError):
            super().handle_error(request, client_address)


def main():
    port = int(os.environ.get("TCI_PAGE_PORT") or PORT)
    try:
        server = Server(("::", port), Redirect)
    except OSError as error:
        sys.exit("tci-page: cannot listen on port %d: %s" % (port, error.strerror or error))
    with server:
        server.serve_forever()


if __name__ == "__main__":
    main()
