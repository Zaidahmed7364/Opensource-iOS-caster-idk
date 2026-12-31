# OpenCaster

Use your phone as a camera for your computer, over your own Wi-Fi. No account,
no cloud, and nothing to install on the computer. An open source alternative to
DroidCam and EasyCast, starting with the iPhone. "OpenCaster" is a working name.

**State: first version, never run on an iPhone.** Read
[what is untested](#what-is-tested-and-what-is-not) first.

- Live video from the front or back camera, 720p or 1080p
- Shows its address and a six-digit access code on screen
- Opens in any browser, and in OBS
- Stays upright when you turn the phone
- No sound yet

It needs iOS 17 or later.

## Install it from Windows

You do not need a Mac: GitHub builds the app on one of its own.

1. On GitHub, open **Actions**, then **iOS app**, then the newest run with a
   green tick. Sign in, or the download is not offered.
2. Download **OpenCaster-unsigned-ipa** and unzip it to get
   `OpenCaster-unsigned.ipa`.
3. Install [Sideloadly](https://sideloadly.io) and iTunes. Sideloadly
   [says](https://sideloadly.io/faq) to use the iTunes from Apple's website, not
   the Microsoft Store one, if the phone is not found.
4. Connect the iPhone by USB, drop the `.ipa` on Sideloadly, enter an Apple
   Account and press Start. Sideloadly is not part of this project and you give
   it your sign-in, so consider a second Apple Account made for this.
5. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode**.
   If the app is refused as untrusted, trust your account under
   **Settings > General > VPN & Device Management**.

With a free Apple Account the app stops opening after 7 days and has to be
installed again, and you can have 3 such apps at once. Sideloadly can renew it
automatically. A paid Apple Developer account makes that a year.

## Build it on a Mac

You need Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
cd ios
xcodegen
open OpenCaster.xcodeproj
```

In Xcode, choose your team under **Signing & Capabilities**, pick your iPhone
and press Run. The Simulator has no camera.

## Use it

1. Put the phone and the computer on the same Wi-Fi.
2. Open OpenCaster, allow the camera, and tap **Start streaming**.
3. On the computer, open the address the phone shows, such as
   `http://192.168.1.20:8080`, and type the access code.

Keep the app on screen. iOS stops the camera when you leave the app or lock the
phone. The stream comes back when you return.

**OBS:** add a **Browser** source and paste the address shown under the picture
in your browser. Set width and height to 1280 × 720 or 1920 × 1080. Avoid a Media
source: it assumes 25 frames per second and falls further behind.

**Zoom, Teams, Discord and other apps:** set up OBS as above, press **Start
Virtual Camera**, and choose **OBS Virtual Camera** in the other app.

**The page does not open?** Guest, school and office Wi-Fi often keep devices
apart. Turn on Personal Hotspot on the iPhone, connect the computer to it, and
use the address the app then shows.

**Privacy:** the picture is not encrypted, so use a network you trust. **New
code** disconnects everyone who used the old one.

## What is tested, and what is not

Tested on Linux:

- The streaming code in `ios/StreamCore`: request parsing, access codes, video
  framing and skipping frames for slow viewers, with 11 automated tests.
- The viewer page in Chromium, with a test server that uses the same code and
  sends test pictures: wrong code, live picture, and reconnecting.
- Reading the stream with FFmpeg.

**Not tested, because it needs a Mac or an iPhone:**

- Everything in `ios/OpenCaster` has only had its syntax checked. It has not
  been compiled: camera, preview, rotation, camera switching, the network
  server and the screens.
- `ios/project.yml`, the GitHub build and the `.ipa` it makes.
- Installing with Sideloadly. Those steps come from its documentation.
- Frame rate, delay, heat and battery use on a real phone.
- OBS itself, and browsers on Windows.

## Guesses to confirm

| Guess | Why |
|---|---|
| Webcam before screen casting | Smaller, and useful on its own |
| MJPEG over HTTP, not H.264 | Works in a browser with no computer app. It uses far more bandwidth |
| iOS 17 or later | Apple's current way to keep video upright starts there |
| Access code always on | Otherwise anyone on the Wi-Fi could watch |
| No sound | Kept the first version small |
| Port 8080, 720p by default | Common choices |
| The name OpenCaster | Taken from the repository name |

There is no licence yet, so legally others may not reuse the code. That choice
is still open.

## For developers

- [`docs/PROTOCOL.md`](docs/PROTOCOL.md): what the phone and computer say to
  each other. An Android app should follow it.
- `ios/StreamCore`: everything that does not need Apple's SDKs. Run
  `swift test` there on macOS or Linux.
- `ios/OpenCaster`: the app.

To work on the viewer without a phone, serve a folder of JPEG files:

```sh
cd ios/StreamCore
swift run demo-server path/to/jpegs 8080 123456
```
