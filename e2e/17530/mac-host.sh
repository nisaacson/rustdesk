#!/bin/bash
# Issue 17530 e2e, macOS controlled side: the official 1.5.5 build, as in the report.
#   mac-host.sh start <dmg> <secret.txt>   install, configure, start --server and the sink
#   mac-host.sh collect                    stop everything and gather the results
set -u
W=/tmp/e2e17530
OUT=$W/out
HERE=$(cd "$(dirname "$0")" && pwd)
APP=/Applications/RustDesk.app
BIN=$APP/Contents/MacOS/RustDesk
C="$HOME/Library/Preferences/com.carriez.RustDesk"
mkdir -p "$OUT"

ts() { python3 -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%S.%f")[:-3])'; }
log() { echo "$(ts) $*" | tee -a "$OUT/timeline.txt"; }
front() { lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | sed 's/.*=//'; }

case $1 in
start)
  DMG=$2
  { read -r IP; read -r KEY; read -r HOSTID; read -r PW; } < "$3"
  log "macOS $(sw_vers -productVersion) $(uname -m); $(csrutil status 2>&1)"
  log "screen: $(system_profiler SPDisplaysDataType 2>/dev/null | grep -i resolution | head -1 | tr -s ' ')"

  mnt=$(hdiutil attach -nobrowse -readonly "$DMG" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
  ditto "$mnt/RustDesk.app" "$APP"
  hdiutil detach "$mnt" >/dev/null
  log "installed $(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString)"

  rm -rf "$C"; mkdir -p "$C"
  printf "id = '%s'\npassword = '%s'\n" "$HOSTID" "$PW" > "$C/RustDesk.toml"
  cat > "$C/RustDesk2.toml" <<EOF
[options]
custom-rendezvous-server = '$IP:31116'
relay-server = '$IP:31117'
key = '$KEY'
enable-hwcodec = 'N'
enable-lan-discovery = 'N'
enable-check-update = 'N'
approve-mode = 'password'
verification-method = 'use-permanent-password'
allow-hide-cm = 'Y'
EOF

  nohup "$BIN" --server >> "$OUT/server-stdout.log" 2>&1 &
  echo $! > "$W/server.pid"
  sleep 15

  open "$W/Sink.app"
  sleep 5
  log "frontmost after opening the sink: $(front)"
  # Keep the sink in front: a CM window or a system prompt must not take the keys.
  nohup bash -c '
    last=
    while :; do
      f=$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | sed "s/.*=//")
      if [ "$f" != "\"Sink\"" ]; then
        [ "$f" != "$last" ] && echo "$(date -u +%H:%M:%S) frontmost $f, reopening the sink"
        open "'"$W"'/Sink.app"
      fi
      last=$f
      sleep 2
    done' >> "$OUT/front.log" 2>&1 &
  echo $! > "$W/front.pid"

  # Each controller gets a freshly started host: in run 48558193278, 1.5.5 started no video service
  # for a session opened 12 s after the previous one closed.
  nohup bash -c '
    closed() { cat "$HOME"/Library/Logs/RustDesk/server/*.log 2>/dev/null | grep -c "Connection closed"; }
    seen=$(closed)
    while :; do
      n=$(closed)
      if [ "$n" -gt "$seen" ]; then
        seen=$n
        echo "$(date -u +%H:%M:%S) session closed, restarting the server"
        pkill -9 -x RustDesk
        sleep 3
        nohup "'"$BIN"'" --server >> "'"$OUT"'/server-stdout.log" 2>&1 &
        sleep 10
        open "'"$W"'/Sink.app"
      fi
      sleep 2
    done' >> "$OUT/restart.log" 2>&1 &
  echo $! > "$W/restart.pid"

  for _ in $(seq 60); do
    grep -q "start rendezvous mediator" "$HOME/Library/Logs/RustDesk/server/RustDesk_rCURRENT.log" 2>/dev/null && break
    sleep 2
  done
  sleep 20
  log "server running: $(pgrep -f "RustDesk --server" | wc -l | tr -d ' ') process(es)"
  screencapture -x "$OUT/ready.png" 2>/dev/null || log "screencapture failed"
  ;;
collect)
  screencapture -x "$OUT/final.png" 2>/dev/null || log "screencapture failed"
  kill "$(cat "$W/front.pid")" "$(cat "$W/restart.pid")" 2>/dev/null
  pkill -9 -f "$APP/Contents/MacOS/RustDesk"
  sleep 2
  cp -R "$HOME/Library/Logs/RustDesk" "$OUT/rustdesk-log" 2>/dev/null
  cp "$W/sink.log" "$W/sink-text.txt" "$OUT/" 2>/dev/null
  log "sink text:"
  cat "$W/sink-text.txt" | tee -a "$OUT/timeline.txt"
  echo
  ;;
esac
