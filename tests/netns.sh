#!/bin/sh
# netns.sh -- run a command in a network namespace of its own, for the
# suites that cut a call's network (test_calls_video_rtc.tcl's `netem`
# cases): loopback up and a dummy interface with an address, so libwebrtc
# (which leaves loopback out) gathers a host candidate; the namespace's
# traffic, the call's UDP included, goes over lo, where a case puts
# `tc qdisc ... netem loss 100%` and takes it off again. Inside the image,
# as an unprivileged user:
#
#   docker/run.sh unshare -rn tests/netns.sh env TACKY_TEST_NETEM=1 \
#       tclsh9.0 tests/run.tcl test_calls_video_rtc.tcl
set -e
ip link set lo up
ip link add d0 type dummy
ip addr add 10.99.0.1/24 dev d0
ip link set d0 up
exec "$@"
