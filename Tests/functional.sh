#!/bin/zsh
# End-to-end checks of the CLI against the running app: real commands, exit codes, cancel, pause, watch, script API, output.
cd "${0:A:h}"
B=beacon; H=~/Library/Application\ Support/Beacon
pass=0; fail=0
ok() { if eval "$2"; then pass=$((pass+1)); echo "PASS  $1"; else fail=$((fail+1)); echo "FAIL  $1   ($3)"; fi }
job() { python3 -c "import json,glob,os,sys; fs=sorted(glob.glob(os.path.expanduser('~/Library/Application Support/Beacon/jobs/*.json')),key=os.path.getmtime); d=[json.load(open(f)) for f in fs]; d=[x for x in d if x['name']=='$1']; print(json.dumps(d[-1]) if d else '{}')"; }
field() { job "$1" | python3 -c "import json,sys; v=json.load(sys.stdin).get('$2'); print('' if v is None else v)"; }
status_of() { python3 -c "import json,os; o=json.load(open(os.path.expanduser('~/Library/Application Support/Beacon/status.json'))); m=[j for j in o['jobs']+o['finished'] if j['name']=='$1']; print(json.dumps(m[0]) if m else '{}')"; }
T=$(mktemp -d)

# 1. a tqdm-style progress bar (carriage returns), success, ETA from the bar
cat > $T/bar.py <<'PY'
import sys, time
for i in range(0, 101, 5):
    sys.stderr.write(f"\rtrain: {i:3d}%|{'#'*(i//10):10s}| {i}/100 [00:{i//5:02d}<00:{(100-i)//5:02d}, 5.0it/s]"); sys.stderr.flush(); time.sleep(0.25)
print("\ndone")
PY
$B run --quiet --name t-bar -- python3 $T/bar.py & sleep 2.6
mid=$(field t-bar progress)
ok "tqdm progress is read mid-run" '[[ -n "$mid" ]] && (( $(echo "$mid > 0.2 && $mid < 0.9" | bc) ))' "progress=$mid"
ok "tqdm ETA is read" '[[ -n "$(field t-bar etaSec)" ]]' "eta=$(field t-bar etaSec)"
wait
ok "success is recorded" '[[ "$(field t-bar state)" == done && "$(field t-bar exitCode)" == 0 && "$(field t-bar progress)" == 1* ]]' "$(job t-bar | head -c 300)"
ok "log file kept" '[[ -s "$(field t-bar log)" ]]'

# 2. ffmpeg: progress from Duration + time=
ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=1920x1080:rate=60:duration=12 -c:v libx264 -preset ultrafast $T/src.mp4
$B run --quiet --name t-ffmpeg -- ffmpeg -y -hide_banner -i $T/src.mp4 -c:v libx264 -preset slow $T/out.mp4 & sleep 4
mid=$(field t-ffmpeg progress)
ok "ffmpeg progress is read" '[[ -n "$mid" ]] && (( $(echo "$mid > 0.01 && $mid < 1" | bc) ))' "progress=$mid"
wait
ok "ffmpeg finishes at 100%" '[[ "$(field t-ffmpeg state)" == done && "$(field t-ffmpeg progress)" == 1* ]]'

# 3. failure: exit code passes through
$B run --quiet --name t-fail -- sh -c 'echo working 50%; exit 3'; rc=$?
ok "exit code passes through" '[[ $rc == 3 ]]' "rc=$rc"
ok "failure is recorded" '[[ "$(field t-fail state)" == failed && "$(field t-fail exitCode)" == 3 ]]'

# 4. a command that can't start
$B run --quiet --name t-missing -- /no/such/program 2>/dev/null; rc=$?
ok "missing program -> 127, recorded" '[[ $rc == 127 && "$(field t-missing state)" == failed ]]' "rc=$rc"

# 5. cancel with ^C (SIGINT to the wrapper is forwarded to the whole process group)
$B run --quiet --name t-cancel -- sh -c 'sleep 30 & wait' & W=$!; sleep 1.5
kill -INT $W; wait $W; rc=$?
ok "^C cancels the task" '[[ "$(field t-cancel state)" == cancelled ]]' "state=$(field t-cancel state) rc=$rc"
ok "no orphan left behind" '! pgrep -f "sleep 30" >/dev/null'

# 5b. Stop from the app goes through the wrapper and is recorded as cancelled (simulated: SIGINT to the wrapper pid)
$B run --quiet --name t-stop -- python3 -c "import time; time.sleep(30)" & W=$!; sleep 1.5
kill -INT $(field t-stop wrapperPid); wait $W
ok "stop records cancelled, even when the task exits with a code" '[[ "$(field t-stop state)" == cancelled ]]' "$(field t-stop state)"

# 6. pause / resume (SIGSTOP the group) is seen by the app
$B run --quiet --name t-pause -- python3 -c "import time
for i in range(40): print(f'step {i}/40', flush=True); time.sleep(0.25)" & W=$!; sleep 2.5
PG=$(field t-pause pid); kill -STOP -$PG; sleep 3
ok "app shows paused" '[[ "$(status_of t-pause | python3 -c "import json,sys; print(json.load(sys.stdin).get(\"state\"))")" == paused ]]' "$(status_of t-pause | head -c 200)"
kill -CONT -$PG; sleep 3
ok "app shows running again" '[[ "$(status_of t-pause | python3 -c "import json,sys; print(json.load(sys.stdin).get(\"state\"))")" == running ]]'
wait $W
ok "step counter reaches the end" '[[ "$(field t-pause state)" == done ]]'

# 7. folder watch: files appearing count as progress, newest image is the preview
mkdir -p $T/frames
id=$($B watch --dir $T/frames --total 10 --name t-watch)
for i in 1 2 3 4; do ffmpeg -loglevel error -f lavfi -i color=c=blue:s=64x36 -frames:v 1 $T/frames/f_000$i.png; done; sleep 3
ok "watch counts files" '[[ "$(status_of t-watch | python3 -c "import json,sys; print(int(json.load(sys.stdin).get(\"done\",0)))")" == 4 ]]' "$(status_of t-watch | head -c 250)"
ok "watch shows the newest image" '[[ "$(status_of t-watch | python3 -c "import json,sys; print(json.load(sys.stdin).get(\"thumb\",\"\"))")" == *f_0004.png ]]'
for i in 5 6 7 8 9; do ffmpeg -loglevel error -f lavfi -i color=c=red:s=64x36 -frames:v 1 $T/frames/f_000$i.png; done
ffmpeg -loglevel error -f lavfi -i color=c=red:s=64x36 -frames:v 1 $T/frames/f_0010.png; sleep 3
ok "watch completes at the total" '[[ "$(field t-watch state)" == done ]]'

# 8. script API: start / update / finish
id=$($B start --name t-api --total 200 --unit pages)
$B update $id --done 50 --msg "chapter 2"; sleep 2
ok "update sets progress" '[[ "$(status_of t-api | python3 -c "import json,sys; print(json.load(sys.stdin).get(\"progress\"))")" == 0.25 ]]'
$B finish $id; sleep 1.5
ok "finish records done" '[[ "$(field t-api state)" == done ]]'

# 9. a task reporting through printed lines and $BEACON_JOB
$B run --quiet --name t-explicit -- sh -c 'echo BEACON_STAGE encoding; echo BEACON_PROGRESS 0.4; sleep 2.5; beacon update $BEACON_JOB --msg via-env --progress 0.7; sleep 2.5' & sleep 2
ok "BEACON_* lines are read" '[[ "$(field t-explicit progress)" == 0.4 && "$(field t-explicit stage)" == encoding ]]' "$(job t-explicit | head -c 200)"
sleep 2.2
ok "beacon update from inside the job sticks" '[[ "$(field t-explicit message)" == via-env && "$(field t-explicit progress)" == 0.7 ]]' "$(job t-explicit | head -c 300)"
wait

# 10. output is passed through unchanged, stdin is passed in
out=$(printf 'a\nb\n' | $B run --name t-pipe -- cat | od -c | head -2 | tr -s ' ')
ok "stdin in, output byte-identical" '[[ "$out" == *"a \\n b \\n"* ]]' "$out"
out=$($B run --name t-tty -- python3 -c "import sys; print(sys.stderr.isatty())")
ok "the task's progress channel is a terminal" '[[ "$out" == True* ]]' "$out"
out=$($B run --name t-ctty -- python3 -c "import os; print(os.tcgetpgrp(2) == os.getpgrp())")
ok "the task owns its terminal (job control, passwords)" '[[ "$out" == True* ]]' "$out"
$B run --name t-redirect -- sh -c 'echo data; echo "50% done" >&2' > $T/out.txt 2>/dev/null
ok "redirected stdout gets only the data" '[[ "$(cat $T/out.txt)" == data ]]' "$(od -c $T/out.txt | head -2)"
out=$($B run --no-pty --name t-notty -- python3 -c "import sys; print(sys.stdout.isatty())")
ok "--no-pty gives plain pipes" '[[ "$out" == False* ]]' "$out"

# 11. a finished 100% download bar must not pin the job at 100%
$B run --quiet --name t-dlbar -- sh -c 'printf "Fetching 4 files: 100%%|##########| 4/4 [00:00<00:00]\n"; echo now working; sleep 2.5' & sleep 1.8
ok "finished sub-bar doesn't read as 100%" '[[ -z "$(field t-dlbar progress)" ]]' "progress=$(field t-dlbar progress)"
wait

# 12. a render writing frames silently: output folder is found from the command line
mkdir -p $T/render
$B run --quiet --name t-render -- sh -c "echo TOTAL_FRAMES 8; for i in 1 2 3 4 5 6 7 8; do ffmpeg -loglevel error -f lavfi -i color=c=green:s=64x36 -frames:v 1 $T/render/f_\$i.png; sleep 0.6; done" & sleep 3.5
d=$(status_of t-render | python3 -c "import json,sys; j=json.load(sys.stdin); print(int(j.get('done',0)), j.get('thumb',''))")
ok "silent render: frames counted from its output folder" '[[ "$d" == [2-7]\ *render/f_* ]]' "$d"
wait

# 13. a job isn't over while what it started is still running
s0=$(date +%s); $B run --quiet --name t-tree -- sh -c '(sleep 2.5; echo late) & echo started'; s1=$(date +%s)
ok "waits for the job's child processes" '(( s1 - s0 >= 2 ))' "took $((s1 - s0)) s"

# 14. ETA text from the app: tool-reported ETA counts down from when it was printed
$B run --quiet --name t-eta -- sh -c 'printf " 50%%|#####     | 5/10 [00:05<00:40]\n"; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo still working; sleep 0.5; done' & sleep 3.5
e=$(status_of t-eta | python3 -c "import json,sys; print(json.load(sys.stdin).get('eta_sec',''))")
ok "log lines don't reset a reported ETA" '[[ -n "$e" ]] && (( e <= 38 ))' "eta=$e"
wait

# 15. plugins: a probe that fails once keeps the last known job; one that stops listing a job is "ended", not "done"
TH=$T/home; mkdir -p $TH; S=$T/probe_state
cat > $T/probe.sh <<'SH'
#!/bin/sh
case "$(cat "$1" 2>/dev/null)" in
  fail) echo "boom" >&2; exit 1 ;;
  gone) echo '{"jobs": [], "queued": []}' ;;
  *) echo '{"jobs": [{"name": "render A", "frames": 10, "frames_total": 100}], "queued": ["next"]}' ;;
esac
SH
chmod +x $T/probe.sh; echo ok > $S
printf '{"probes": [{"name": "flaky", "command": ["%s", "%s"], "interval": 1}]}' $T/probe.sh $S > $TH/config.json
if [[ -d ../build/BeaconTest.app ]]; then
  BEACON_HOME=$TH BEACON_NO_LAUNCH=1 ../build/BeaconTest.app/Contents/MacOS/Beacon >/dev/null 2>&1 & TP=$!; sleep 4
  st() { python3 -c "import json; o=json.load(open('$TH/status.json')); print(json.dumps(o))"; }
  ok "probe job shows" '[[ "$(st)" == *"render A"* ]]' "$(st | head -c 200)"
  echo fail > $S; sleep 3
  ok "a failing probe keeps the last known job (not done)" '[[ "$(st)" == *"render A"* && "$(st)" != *"\"state\": \"done\""* ]]' "$(st | head -c 300)"
  echo gone > $S; sleep 12
  ok "a job the probe stops listing is ended, not done" '[[ "$(st)" == *"\"state\": \"ended\""* && "$(st)" != *"\"state\": \"done\""* ]]' "$(st | head -c 400)"
  kill $TP
else echo "SKIP  plugin checks (run ./build.sh test once to create the test copy)"; fi

echo "$pass passed, $fail failed"
rm -rf $T
exit $fail
