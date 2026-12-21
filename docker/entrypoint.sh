#!/bin/bash
# Starts a virtual desktop, audio, Sunshine (streaming) and USDX.
set -euo pipefail

export DISPLAY=:0
export XDG_RUNTIME_DIR=/tmp/runtime-usdx
mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
RES="${RESOLUTION:-1920x1080}"

# Songs and config persist in volumes: USDX looks in ~/.ultrastardx/songs
mkdir -p /data/.ultrastardx
ln -sfn /songs /data/.ultrastardx/songs
export HOME=/data
cd /opt/usdx

# A restarted container keeps /tmp: clear stale locks from the last run.
rm -f /tmp/.X0-lock /tmp/.X11-unix/X0
rm -rf "$XDG_RUNTIME_DIR/pulse" /tmp/phonemics
Xvfb :0 -screen 0 "${RES}x24" +extension GLX +render -noreset &
for _ in $(seq 50); do xdpyinfo -display :0 >/dev/null 2>&1 && break || sleep 0.2; done
openbox &

pulseaudio --start --exit-idle-time=-1 --daemonize=yes
pactl load-module module-null-sink sink_name=usdx >/dev/null 2>&1 || true
pactl set-default-sink usdx >/dev/null 2>&1 || true

# Phone microphones: one PulseAudio source per slot, fed by the web bridge.
PIPES=/tmp/phonemics; mkdir -p "$PIPES"
for n in 1 2 3 4; do
  pactl load-module module-pipe-source source_name="phone$n" file="$PIPES/phone$n.pipe" \
    format=s16le rate=48000 channels=1 \
    source_properties=device.description="Phone_mic_$n" >/dev/null 2>&1 || true
done
if [ ! -f /data/mics.pem ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=usdx" \
    -keyout /data/mics.key -out /data/mics.pem 2>/dev/null
fi
MIC_PIPE_DIR="$PIPES" python3 /opt/mics/server.py /data/mics.pem /data/mics.key &

# Sunshine config: web-UI credentials from env, X11 capture.
mkdir -p /data/.config/sunshine
cat > /data/.config/sunshine/sunshine.conf <<CONF
capture = x11
encoder = vaapi
system_tray = disabled
${SUNSHINE_ORIGINS:+csrf_allowed_origins = $SUNSHINE_ORIGINS}
adapter_name = /dev/dri/renderD128
sunshine_name = UltraStar Deluxe
CONF
cat > /data/.config/sunshine/apps.json <<'APPS'
{ "env": {}, "apps": [ { "name": "UltraStar Deluxe", "output": "", "cmd": "", "image-path": "desktop.png" } ] }
APPS
if [ -n "${SUNSHINE_USER:-}" ] && [ -n "${SUNSHINE_PASS:-}" ]; then
  sunshine --creds "$SUNSHINE_USER" "$SUNSHINE_PASS" || true
fi
sunshine /data/.config/sunshine/sunshine.conf &

# Keep the game running; restart if it exits.
while true; do
  ./ultrastardx || true
  sleep 2
done
