#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Based on OnAir by Kristijonas Adomaitis - https://on-air.dev
#
# End-to-end check of the sensors mode (OnAir's Sub-GHz sensors: rtl_433's decoders) on signals made here, at 250 kHz, on-off
# keyed: a short tap (4 repeats) and a hold (20) of a 25-bit pulse-width remote with a made-up id. The tap decodes nothing as
# rtl_433 ships and one line with --flex and --no-decoder; the hold gives one line either way; noise alone gives no line; a
# bad option, a rate too low and --pcap-port are refused. The signals are synthesised; no capture is used.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
bin=${ONAIR_RX:-$here/onair-rx}
[ -x "$bin" ] || { echo "FAIL: no binary at $bin (run ./build.sh)" >&2; exit 1; }
python3 -I - "$bin" <<'EOF'
import json, os, random, subprocess, sys
from array import array
BIN, RATE = sys.argv[1], 250000
FLEX = ("n=Remote-25bit,m=OOK_PWM,s=420,l=960,g=1100,r=9900,t=160,bits=25,repeats>=3,invert,unique,"
        "get=@0:{20}:id,get=@20:{4}:button")
OURS = ["--no-decoder", "68", "--flex", FLEX]

def keyed(spans):
    """(level, microseconds) spans as cs16, silence either side."""
    a = array("h")
    for on, us in [(0, 100000), *spans, (0, 200000)]:
        a.extend([16000 if on else 0, 0] * round(us * RATE / 1e6))
    return a.tobytes()

def remote(ident, button, repeats):
    code, s = ident << 4 | button, []
    for _ in range(repeats):
        for b in range(23, -1, -1):
            p = 960 if code >> b & 1 else 360
            s += [(1, p), (0, 1320 - p)]
        s += [(1, 360), (0, 9600)]
    return keyed(s)

def run(iq, *args, rate=RATE):
    p = subprocess.run([BIN, "--mode", "sensors", "--rate", str(rate), "--format", "cs16", "--freq", "433920000", *args],
                       input=iq, capture_output=True)
    return p.returncode, [json.loads(l) for l in p.stdout.splitlines()], p.stderr.decode()

def check(name, ok, got):
    if not ok:
        sys.exit(f"FAIL: {name}: {got}")
    print(f"ok: {name}")

ID = 0x0A5C3
st, l, _ = run(remote(ID, 5, 4))
check("a tap is under the nine repeats of rtl_433's Kerui decoder: no line", st == 0 and not l, l)
for button, n in ((5, 4), (13, 4), (5, 20)):
    st, l, _ = run(remote(ID, button, n), *OURS)
    check(f"button {button}, {n} repeats, with --flex and --no-decoder: one line",
          st == 0 and len(l) == 1 and (l[0]["model"], l[0]["id"], l[0]["button"]) == ("Remote-25bit", ID, button)
          and "rssi" in l[0] and "snr" in l[0], l)
st, l, _ = run(remote(ID, 5, 20))
check("a hold as rtl_433 ships: one Kerui-Security line", len(l) == 1 and l[0]["model"] == "Kerui-Security" and l[0]["id"] == ID, l)
rng = random.Random(1)
noise = array("h", (max(-32768, min(32767, round(rng.gauss(0, 6000)))) for _ in range(2 * RATE * 4)))
st, l, _ = run(noise.tobytes(), *OURS)
check("4 s of noise: no line, exit 0", st == 0 and not l, l)
st, l, _ = run(b"")
check("empty input: no line, exit 0", st == 0 and not l, l)
for args, want in ((["--flex", "nonsense"], "bad --flex nonsense"), (["--no-decoder", "9999"], "bad --no-decoder 9999"),
                   (["--no-decoder", "x"], "bad --no-decoder x"), (["--pcap-port", "5000"], "sensors has no packets"),
                   (["--drop"], "sensors takes no --drop")):
    st, l, err = run(b"", *args)
    check(f"{' '.join(args)} is refused", st == 2 and want in err, (st, err))
st, l, err = run(b"", rate=100000)
check("a rate under 200 kHz is refused", st == 2 and "too low for sensors" in err, (st, err))
p = subprocess.run([BIN, "--mode", "adsb", "--rate", "2400000", "--flex", FLEX], input=b"", capture_output=True)
check("another mode takes no --flex", p.returncode == 2 and b"adsb takes no --flex" in p.stderr, p.stderr)
EOF
