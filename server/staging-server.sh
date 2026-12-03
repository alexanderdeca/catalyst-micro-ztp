#!/bin/bash
# staging-server.sh - start / stop / status of the CMICR staging server.
# Written for a Mac with a USB LAN adapter (en7 = 10.101.0.1) and dnsmasq
# from Homebrew. Other interface: sudo IFACE=en5 ./staging-server.sh start
# (and change interface= in dnsmasq.conf).
#
#   sudo ./staging-server.sh start     # address en7, start dnsmasq + HTTP
#   sudo ./staging-server.sh stop
#        ./staging-server.sh status
#
# Two services, both required:
#   dnsmasq  - DHCP (PnP options) + TFTP for the small files
#              (bootstrap.cfg, provision.tcl, configs/<SERIAL>.cfg)
#   http     - the 13 MB IOS tar. IOS 15.2(8)E3's TFTP client aborts on
#              the first retransmit ("Illegal operation"); HTTP (TCP) does
#              not care. python -m http.server on port 8080, same root.
set -euo pipefail

IFACE=${IFACE:-en7}
ADDR=10.101.0.1
ROOT=/private/tftpboot/cmicr
DNSMASQ=/opt/homebrew/sbin/dnsmasq
DNSMASQ_CONF=/opt/homebrew/etc/dnsmasq.conf
DNSMASQ_LOG=/opt/homebrew/var/log/dnsmasq.log
HTTP_PORT=8080
HTTP_LOG=/private/tftpboot/http.log
PY=${PY:-/usr/bin/python3}

status() {
    echo "$IFACE:     $(ifconfig $IFACE 2>/dev/null | grep -oE 'inet [0-9.]+|status: [a-z]+' | tr '\n' ' ')"
    echo "dnsmasq: $(pgrep -x dnsmasq >/dev/null && echo "running (pid $(pgrep -x dnsmasq | head -1))" || echo "NOT running")"
    echo "http:    $(pgrep -f "http.server $HTTP_PORT" >/dev/null && echo "running (pid $(pgrep -f "http.server $HTTP_PORT" | head -1))" || echo "NOT running")"
    echo "root:    $ROOT  ($(ls $ROOT/configs/*.cfg 2>/dev/null | wc -l | tr -d ' ') configs, images: $(ls $ROOT/images 2>/dev/null | tr '\n' ' '))"
    # A rival DHCP server is what matters, not an interface name: bridge100
    # also exists whenever Parallels / Docker / UTM run a shared network.
    # macOS Internet Sharing = bootpd running (it serves DHCP on port 67).
    if pgrep -x bootpd >/dev/null; then
        echo "rival DHCP: bootpd is RUNNING - macOS Internet Sharing is on, turn it off"
    else
        echo "rival DHCP: none (Internet Sharing off)"
    fi
}

case "${1:-status}" in
  start)
    [ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
    ifconfig $IFACE inet $ADDR netmask 255.255.255.0 up
    if pgrep -x dnsmasq >/dev/null; then pkill dnsmasq; sleep 1; fi
    $DNSMASQ -C $DNSMASQ_CONF
    if ! pgrep -f "http.server $HTTP_PORT" >/dev/null; then
        # run the HTTP server as the invoking user, not root
        sudo -u "${SUDO_USER:-$(id -un)}" nohup $PY -m http.server $HTTP_PORT --bind $ADDR --directory $ROOT >>$HTTP_LOG 2>&1 &
        sleep 1
    fi
    status
    echo; echo "watch:   tail -f $DNSMASQ_LOG"
    ;;
  stop)
    [ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
    pkill dnsmasq 2>/dev/null || true
    pkill -f "http.server $HTTP_PORT" 2>/dev/null || true
    status
    ;;
  status) status ;;
  *) echo "usage: $0 start|stop|status"; exit 2 ;;
esac
