#!/bin/bash
# Runs every provision.tcl scenario through the harness and asserts the
# reload decision. Plain bash 3 (macOS /bin/bash): no associative arrays.
set -e; cd "$(dirname "$0")"
rc=0
for pair in md5fail:no installfail:no upgradeok:YES nocfg:no cfg:YES; do
  sc=${pair%%:*}; want=${pair##*:}
  rm -f provision.log
  got=$(tclsh harness.tcl "$sc" | awk -F': ' '/RELOAD issued/{print $2}')
  if [ "$got" = "$want" ]; then echo "  PASS  $sc (reload=$got)"; else echo "  FAIL  $sc (reload=$got, want $want)"; rc=1; fi
done
rm -f provision.log; exit $rc
