# Open source phone camera for your computer

Use your iPhone as a webcam on Windows, for free. An open source alternative to
DroidCam, with EasyCast-style screen sharing over USB. Android is planned next.

It is built on [AnyCam](https://github.com/kalyancodedifficult/AnyCam) (MIT),
and still uses that name inside the apps. A name of its own is not chosen yet.

**State: early.** It works over Wi-Fi on one real iPhone so far. Read
[what is tested](#what-is-tested-and-what-is-not) first.

## What it does

- Webcam named "AnyCam" for Teams, Zoom, Discord, OBS and others (Windows 11)
- USB or Wi-Fi, up to 4K, with sound
- The iPhone's screen in a window of its own for OBS, with app sound and the
  phone's microphone (USB only, [how to](docs/SETUP.md#share-the-iphones-screen-usb-only))
- Zoom, focus, exposure and lens choice from the PC
- Records the phone's original video on the PC
- Can also be watched in a web browser on any computer, with nothing installed

[AnyCam's own readme](docs/ANYCAM-README.md) has the full list.

## Install

You need an iPhone with iOS 17 or later, and a Windows PC. You do not need a
Mac: GitHub builds the iPhone app. Follow **[docs/SETUP.md](docs/SETUP.md)**.

**AnyCam Updater** keeps the Windows app up to date. The iPhone app tells you when
there is a new version.

With a free Apple Account the iPhone app has to be renewed every 7 days, which
Sideloadly can do for you. The webcam part needs Windows 11. On Windows 10 use
the browser way.

## What we added to AnyCam

- **Watch in a web browser**, protected by a six-digit code
  ([how it works](docs/BROWSER.md)).
- **The phone asks before a new PC may use the camera.** In AnyCam, any device
  on the same Wi-Fi can turn the camera on while the app is open.
- **Screen sharing over USB**, with the sound of apps and the microphone.
- **One PC at a time.** While your PC uses the phone, others on the network cannot
  push it out or make the phone ask again.
- **An updater for the Windows app**, and a notice on the phone about new versions.
- **A button on the phone to switch between front and back cameras.**

Video is not encrypted, over Wi-Fi or in the browser. Use a network you trust.

## What is tested, and what is not

Tested:

- GitHub builds the iPhone app, the Windows app and the webcam driver.
- The browser viewer: 17 automated tests, and in Chromium with test pictures.
- The Windows app's 39 automated tests pass, and its screen window can be captured
  the way OBS does it.
- Who may connect: several computers at once, and broken input, against the iPhone
  app's network code on a Mac and the whole app in the iPhone Simulator.
- Streaming over Wi-Fi from an iPhone 13 Pro Max on iOS 27, installed with
  Sideloadly.
- Screen sharing over USB from the same iPhone, at 888×1920.

**Not tested:**

- Full-resolution screen sharing (iOS 27, experimental). A first version froze on a
  real iPhone once AnyCam was no longer on the screen.
- USB with a real iPhone. Reconnecting after a replug is tested only against a
  stand-in for Apple's USB service.
- Other iPhone models, and delay, heat and battery use.

## For developers

| Folder | What |
|---|---|
| `ios/AnyCam` | iPhone app |
| `ios/ScreenShare` | Screen sharing. `swift test --package-path ios` tests it on a Mac |
| `ios/BrowserStream` | Browser viewing, the parts without Apple SDKs |
| `windows` | PC app, webcam driver and a simulated phone |
| `.github/workflows/release.yml` | Publishes both apps after every change on the main branch |
| `docs/PROTOCOL.md` | How phone and PC talk. An Android app should follow it |
| `docs/BROWSER.md` | How browser viewing works |

Forks publish their own releases, and their updater looks only at the fork. A pull
request is built and tested but never published.

To work on the viewer page without a phone, serve a folder of JPEG files:

```sh
cd ios/BrowserStream
swift run demo-server path/to/jpegs 8080 123456
```

## License

[MIT](LICENSE). Most of the code is copyright of the AnyCam contributors.
