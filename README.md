# Open source phone camera for your computer

Use your iPhone as a webcam on Windows, for free. An open source alternative to
DroidCam, with EasyCast-style screen casting and Android planned next.

It is built on [AnyCam](https://github.com/kalyancodedifficult/AnyCam) (MIT),
and still uses that name inside the apps. A name of its own is not chosen yet.

**State: never run on a real iPhone.** Read
[what is tested](#what-is-tested-and-what-is-not) first.

## What it does

- Webcam named "AnyCam" for Teams, Zoom, Discord, OBS and others (Windows 11)
- USB or Wi-Fi, up to 4K, with sound
- Zoom, focus, exposure and lens choice from the PC
- Records the phone's original video on the PC
- Can also be watched in a web browser on any computer, with nothing installed

[AnyCam's own readme](docs/ANYCAM-README.md) has the full list.

## Install

You need an iPhone with iOS 17 or later, and a Windows PC. You do not need a
Mac: GitHub builds the iPhone app. Follow **[docs/SETUP.md](docs/SETUP.md)**.

With a free Apple Account the iPhone app has to be renewed every 7 days, which
Sideloadly can do for you. The webcam part needs Windows 11. On Windows 10 use
the browser way.

## What we added to AnyCam

- **Watch in a web browser**, protected by a six-digit code
  ([how it works](docs/BROWSER.md)).
- **The phone asks before a new PC may use the camera.** In AnyCam, any device
  on the same Wi-Fi can turn the camera on while the app is open.
- **A button on the phone to switch between front and back cameras.**

Video is not encrypted, over Wi-Fi or in the browser. Use a network you trust.

## What is tested, and what is not

Tested on Linux:

- The browser viewer: 11 automated tests, and in Chromium with test pictures.
- The Windows app compiles, and AnyCam's 25 tests for it pass.

**Not tested:**

- **The iPhone app as changed here has only had its syntax checked.** It has not
  been compiled or run. AnyCam says its own version compiles but was not tried
  on a real iPhone.
- The Windows app has not been run by us. AnyCam reports that it works on
  Windows 11 with a simulated phone. The webcam driver (C++) has not been
  compiled here.
- The GitHub builds, Sideloadly, and delay, heat and battery use.

## For developers

| Folder | What |
|---|---|
| `ios/AnyCam` | iPhone app |
| `ios/BrowserStream` | Browser viewing, the parts without Apple SDKs |
| `windows` | PC app, webcam driver and a simulated phone |
| `docs/PROTOCOL.md` | How phone and PC talk. An Android app should follow it |
| `docs/BROWSER.md` | How browser viewing works |

To work on the viewer page without a phone, serve a folder of JPEG files:

```sh
cd ios/BrowserStream
swift run demo-server path/to/jpegs 8080 123456
```

## License

[MIT](LICENSE). Most of the code is copyright of the AnyCam contributors.
