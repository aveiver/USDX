# UltraStar Deluxe in Docker, played on Apple TV

```
docker compose up --build
```

Songs go in `./songs` (one folder per song). Edit `SUNSHINE_PASS` in
`docker-compose.yml` first.

## How the Apple TV part works

The Apple TV doesn't run USDX itself. The container runs the game on a virtual
screen and streams it with [Sunshine](https://github.com/LizardByte/Sunshine);
the Apple TV shows it with the **Moonlight** app (tvOS App Store).

1. Run the container on a Linux machine on the same network as the Apple TV.
2. Install Moonlight on the Apple TV and add the server's IP.
3. Open `https://<server-ip>:47990`, log in with `SUNSHINE_USER`/`SUNSHINE_PASS`,
   and enter the PIN Moonlight shows.
4. Start the "UltraStar Deluxe" app in Moonlight.

Navigate menus with a game controller or the Siri Remote.

## Microphones: use your phones

Apple TV can't take microphone input, so singers use their phones instead.
On each phone (same Wi-Fi) open `https://<nas-ip>:8443`, accept the
self-signed-certificate warning, pick a player slot (1-4), tap Start and allow
the microphone. In USDX, Options > Sound, choose "Phone mic 1" etc. as the
input for each player. Expect some delay; adjust USDX's mic delay setting to
compensate. Wired headphones on the phone are not needed, but keep the phone
away from the TV speakers to avoid picking up the backing track.

## Not included: a native tvOS app

A real tvOS build of USDX isn't practical: Free Pascal has no tvOS target,
the game depends on desktop OpenGL, and tvOS has no microphone input for
apps. Streaming is the realistic route.

## Status

Written without being able to run Docker (no daemon in the authoring
environment), so the image build and Sunshine startup are untested. Expect to
tweak things on first run (Sunshine .deb URL, uinput permissions, GPU
encoding). Hardware encoding assumes the NAS's Intel iGPU at /dev/dri/renderD128 (UGREEN DXP2800 / N100); if Sunshine fails to start, remove the `encoder`/`adapter_name` lines in `docker/entrypoint.sh` to fall back to software. The phone-mic bridge was tested alone (WebSocket to FIFO), but not with PulseAudio or USDX, and whether USDX's SDL input lists the "Phone mic" sources is unconfirmed.
