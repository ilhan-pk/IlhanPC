#!/bin/sh
# IlhanPC performance report. Run inside Alpine:  sh /usr/local/bin/ilhanpc-perf
# It only MEASURES (about 20 seconds) and changes nothing. Send a screenshot of the result.

now() { date +%s%N 2>/dev/null; }
ms() { echo $(( ($2 - $1) / 1000000 )); }

echo "=== IlhanPC performance report ==="
echo "arch: $(uname -m)   cores: $(nproc)"
echo "allowed cpus: $(grep Cpus_allowed_list /proc/self/status | cut -f2)"
echo "load: $(cut -d' ' -f1-3 /proc/loadavg)"
echo
echo "--- CPU clocks (MHz now / max) ---"
for c in /sys/devices/system/cpu/cpu[0-9]*; do
  n=${c##*/}
  cur=$(cat $c/cpufreq/scaling_cur_freq 2>/dev/null); max=$(cat $c/cpufreq/cpuinfo_max_freq 2>/dev/null)
  [ -n "$max" ] && printf "%s %s/%s " "$n" "$((cur / 1000))" "$((max / 1000))"
done
echo
echo "governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown)"
echo
echo "--- Memory (MB) ---"
awk '/MemTotal|MemAvailable|SwapTotal|SwapFree/ {printf "%s %d  ", $1, $2/1024} END {print ""}' /proc/meminfo
echo
echo "--- Screen / renderer ---"
command -v xdpyinfo >/dev/null 2>&1 && xdpyinfo 2>/dev/null | grep dimensions
echo "LP_NUM_THREADS=$LP_NUM_THREADS GALLIUM_DRIVER=$GALLIUM_DRIVER"
echo
echo "--- Busiest processes right now ---"
top -b -n 1 2>/dev/null | head -14
echo
echo "--- Speed tests ---"
t0=$(now); dd if=/dev/zero bs=1M count=48 2>/dev/null | md5sum >/dev/null; t1=$(now)
single=$(ms $t0 $t1)
echo "1 core, 48 MB hashing:  ${single} ms   (lower is better)"

N=$(nproc); t0=$(now)
i=0; while [ $i -lt $N ]; do ( dd if=/dev/zero bs=1M count=48 2>/dev/null | md5sum >/dev/null ) & i=$((i+1)); done; wait
t1=$(now); multi=$(ms $t0 $t1)
echo "$N at once, same work each: ${multi} ms   (close to the 1-core time = all cores really help)"

t0=$(now); i=0; while [ $i -lt 20000 ]; do [ -e /etc/passwd ]; i=$((i+1)); done; t1=$(now)
echo "20000 file checks (proot overhead): $(ms $t0 $t1) ms   (without proot this takes only about 30-100 ms)"

t0=$(now); i=0; while [ $i -lt 100 ]; do /bin/true; i=$((i+1)); done; t1=$(now)
echo "100 program starts: $(ms $t0 $t1) ms   (this is why apps open slowly under proot)"
echo
echo "Send a screenshot of this whole screen."
