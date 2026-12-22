#!/bin/bash
# Starts a virtual desktop, audio, Sunshine (streaming) and USDX.
set -euo pipefail

export DISPLAY=:0
export XDG_RUNTIME_DIR=/tmp/runtime-usdx
mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
RES="${RESOLUTION:-1280x720}"

# The game runs from /opt/usdx and keeps its config, song database and songs
# folder right there. Point those at the /data and /songs volumes so they
# survive rebuilds.
export HOME=/data
mkdir -p /data/state /data/remote
persist() {  # persist <name-in-game-folder> <target>
  [ -L "/opt/usdx/$1" ] || rm -rf "/opt/usdx/$1"
  ln -sfn "$2" "/opt/usdx/$1"
}
persist songs /songs
persist config.ini /data/state/config.ini
persist Ultrastar.db /data/state/Ultrastar.db
persist playlists /data/state/playlists
mkdir -p /data/state/playlists
persist remote /data/remote

# MODE=server: no game, no streaming - just what the Apple TV app talks to:
# the song library + queue (port 80), and the phone-mic pages (https 8443).
if [ "${MODE:-stream}" = "server" ]; then
  export KARAOKE_SONGS=/songs
  [ -n "${PUBLIC_URL:-}" ] && echo "$PUBLIC_URL" > /data/remote/public-url.txt
  if [ ! -f /data/mics.pem ]; then
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=karaoke" \
      -keyout /data/mics.key -out /data/mics.pem 2>/dev/null
  fi
  mkdir -p /tmp/phonemics
  MIC_PIPE_DIR=/tmp/phonemics python3 /opt/mics/server.py /data/mics.pem /data/mics.key &
  /opt/remote/run-queue.sh /data/remote &
  wait
  exit 0
fi

# Controller navigation: Moonlight's controller / Siri Remote arrive as virtual
# gamepads. Turn on USDX's joypad support, and tell SDL to find them without
# udev (there's no udev daemon in a container).
export SDL_JOYSTICK_DISABLE_UDEV=1
INI=/data/state/config.ini
python3 /opt/ini_set.py "$INI" Controller Joypad On
# No monitor here, so the game draws on the CPU (llvmpipe). Fewer frames cost
# less: cap the game's frame rate (MAX_FPS, default 30) and keep the software
# GL from taking every core (GL_THREADS, default 2) so audio/encoding can run.
python3 /opt/ini_set.py "$INI" Graphics MaxFramerate "${MAX_FPS:-30}"
export LP_NUM_THREADS="${GL_THREADS:-2}"
cd /opt/usdx

# A restarted container keeps /tmp: clear stale locks from the last run.
rm -f /tmp/.X0-lock /tmp/.X11-unix/X0
rm -rf "$XDG_RUNTIME_DIR/pulse" /tmp/phonemics
Xvfb :0 -screen 0 "${RES}x24" +extension GLX +render -noreset &
for _ in $(seq 50); do xdpyinfo -display :0 >/dev/null 2>&1 && break || sleep 0.2; done
openbox &
# Moonlight keyboard/mouse (uinput) -> the virtual screen; Xvfb ignores /dev/input.
python3 /opt/inputbridge/bridge.py &

pulseaudio --start --exit-idle-time=-1 --daemonize=yes
pactl load-module module-null-sink sink_name=usdx >/dev/null 2>&1 || true
pactl set-default-sink usdx >/dev/null 2>&1 || true

# Phone song queue (ui-v2): web server for guests; shares files with the game.
[ -n "${PUBLIC_URL:-}" ] && echo "$PUBLIC_URL" > /data/remote/public-url.txt
/opt/remote/run-queue.sh /data/remote &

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
