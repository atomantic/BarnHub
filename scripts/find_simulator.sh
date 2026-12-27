# shellcheck shell=bash
# Sourced by test.sh and take_screenshots.sh.
#
# find_simulator <wanted name> <fallback> [iOS version]
#
# Prints "<name>|<udid>|<os>" for the best available simulator: an exact name
# match on the newest runtime (or the pinned one, default SIM_OS), else a name
# starting with it, else one containing <fallback>. Fails if nothing matches.
find_simulator() {
    local wanted="$1" fallback="$2" pin="${3:-${SIM_OS:-}}"
    xcrun simctl list devices available -j | WANTED="$wanted" FALLBACK="$fallback" \
        PIN="$pin" python3 -c '
import json, os, sys
data = json.load(sys.stdin)["devices"]
wanted, fallback, pin = os.environ["WANTED"], os.environ["FALLBACK"], os.environ["PIN"]
def version(rt):
    try: return tuple(int(p) for p in rt.rsplit("iOS-", 1)[1].split("-"))
    except (IndexError, ValueError): return ()
runtimes = sorted((rt for rt in data if "SimRuntime.iOS-" in rt), key=version, reverse=True)
if pin:
    runtimes = [rt for rt in runtimes if ".".join(map(str, version(rt))).startswith(pin)]
for match in (lambda n: n == wanted, lambda n: n.startswith(wanted), lambda n: fallback in n):
    for rt in runtimes:
        for d in data[rt]:
            if d.get("isAvailable") and match(d["name"]):
                print("|".join([d["name"], d["udid"], ".".join(map(str, version(rt)))]))
                sys.exit(0)
sys.exit(1)
'
}
