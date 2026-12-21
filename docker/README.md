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

## Microphones (the hard part)

Apple TV apps can't send microphone audio to Moonlight, so singers can't use
Apple TV mics. Plug USB mics into the **server** (the compose file passes
`/dev/snd` through) and have people sing near it, or use a different server
audio setup. Choose the input device in USDX's Options > Sound.

## Not included: a native tvOS app

A real tvOS build of USDX isn't practical: Free Pascal has no tvOS target,
the game depends on desktop OpenGL, and tvOS has no microphone input for
apps. Streaming is the realistic route.

## Status

Written without being able to run Docker (no daemon in the authoring
environment), so the image build and Sunshine startup are untested. Expect to
tweak things on first run (Sunshine .deb URL, uinput permissions, GPU
encoding). Sunshine's X11 capture uses software encoding unless you pass a GPU.
