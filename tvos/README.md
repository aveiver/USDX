# Karaoke for Apple TV

A native tvOS app that plays your UltraStar songs from the NAS, shows lyrics,
and scores singing. Phones are the microphones (Apple TV can't take mics).

```
 phones --(pitch, https :8443)--> NAS server <--(songs, queue, pitch, http :80)-- Apple TV app
```

## 1. NAS side: run the server

The container has a lightweight "server" mode (no game, no streaming). See the
commented `karaoke-server` service at the bottom of `docker-compose.yml`:
use it *instead of* the `usdx` service. It scans `/songs`, serves songs/covers/
video to the app, runs the phone queue page and relays phone microphones.

After starting it, check what it found:

```
sudo docker compose logs karaoke-server | grep Scanned
```

The app can only play **mp3/m4a/aac/wav/flac** audio and **mp4/m4v/mov** video
(what Apple TV supports). `.ogg` audio can't be played yet; songs with
unsupported video just show the cover.

## 2. Mac side: build and install the app

Needs a Mac with Xcode (App Store) and a free Apple ID.

```
brew install xcodegen
cd tvos
xcodegen generate          # makes KaraokeTV.xcodeproj
open KaraokeTV.xcodeproj
```

In Xcode:
1. Select the **KaraokeTV** target > **Signing & Capabilities**, tick *Automatically
   manage signing*, and pick your Apple ID as **Team** (Xcode > Settings > Accounts
   to add it). If the bundle ID is rejected as taken, change
   `com.aveiver.KaraokeTV` to something unique.
2. Pair the Apple TV: on the TV open *Settings > Remotes and Devices > Remote App
   and Devices*; in Xcode open *Window > Devices and Simulators*, pick the Apple TV
   and enter the code shown on the TV.
3. Choose the Apple TV as the run destination and press Run (Cmd+R). If the TV or
   Xcode asks for Developer Mode / to trust the developer, accept.

A free Apple ID install expires after 7 days; run it from Xcode again to renew.

## 3. First run

*Settings* on the TV: set the server address (default `http://karaoke.home`),
players, difficulty. Each singer opens the "Sing with your phone" QR code on
their phone (accept the one-time certificate warning), picks a player number,
taps Start and sings. If the score seems to lag your singing, adjust *Microphone
delay* in settings.

Phones pick songs by scanning the "Pick songs" QR code.
