# A system for test.sh: BASE with systemd as its first process.
ARG BASE
FROM ${BASE}
# A mirror is sometimes caught in the middle of its own update: try again for
# up to five minutes.
RUN for try in 1 2 3 4 5 6; do \
      apt-get update -qq && break; \
      [ "$try" -lt 6 ] || exit 1; \
      echo "apt-get update failed (try $try); again in 60 s"; sleep 60; \
    done \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      systemd systemd-sysv dbus curl ca-certificates
# The base images forbid every start of a service with this file. The wait for
# the network would last two minutes here: nothing in a container manages it.
RUN rm -f /usr/sbin/policy-rc.d \
 && systemctl mask systemd-networkd-wait-online.service
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
