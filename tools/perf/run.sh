#!/bin/sh
# Runs tools/perf/Perf.hx on Ash, one process a scene, and prints their perf lines.
#   tools/perf/run.sh [scene...]     default: redraw spinners cards fades scroll lines
# PERF_FRAMES sets the frames measured. Timings mean something only on a machine doing nothing else.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
[ $# -gt 0 ] || set -- redraw spinners cards fades scroll lines
echo "load: $(sysctl -n vm.loadavg 2>/dev/null || cat /proc/loadavg)"
for scene in "$@"; do
	PERF_SCENE=$scene "$here/../snapshot/run.sh" "$here/Perf.hx" | grep '^perf ' || echo "perf scene=$scene failed; see .ashui/snapshots/events.log"
done
