# OpenCaster streaming protocol, version 1

The phone is an HTTP/1.1 server on TCP port **8080**. The computer connects to
it. Anything that can show a web page or read an MJPEG stream can be a viewer,
so an Android app only has to serve the same four addresses.

There is no encryption. See [Security](#security).

## Requests

Only `GET` is used. The server ignores headers and bodies, closes the
connection after each response, and may refuse a header larger than 16 KB.

| Address | Needs code | Response |
|---|---|---|
| `/` | no | The viewer page (HTML). |
| `/video?code=…` | yes | The live stream, see below. |
| `/snapshot.jpg?code=…` | yes | One `image/jpeg`. `503` if no picture arrives within 2 seconds. |
| `/status?code=…` | yes | JSON, see below. |

`code` is the access code: exactly six ASCII digits, which may start with 0.
Servers must ignore query names they do not know. The viewer page uses `t` to
get past browser caches and `obs` to show the picture alone.

| Status | Meaning |
|---|---|
| 400 | Not a valid HTTP request. |
| 403 | Wrong or missing code. Sent after a delay of 1 second. |
| 404 | Unknown address. |
| 405 | Not `GET`. |
| 503 | No picture available, or too many connections. |

## Video

```
HTTP/1.1 200 OK
Content-Type: multipart/x-mixed-replace; boundary=opencaster-frame

--opencaster-frame
Content-Type: image/jpeg
Content-Length: 48213

<48213 bytes of JPEG>
--opencaster-frame
Content-Type: image/jpeg
…
```

Line ends are CRLF. Rules for a server:

- Each part is one complete, upright JPEG. No viewer has to rotate anything.
  Width and height can change between parts, when the phone is turned or the
  resolution changes.
- Send the next boundary directly after each JPEG, not with the next frame.
  Some browsers draw a frame only when they see the boundary after it.
- When a viewer is slow, drop frames. Keep at most one waiting frame for each
  viewer, always the newest, so the delay does not grow.
- The front camera is **not** mirrored.

Rules for a viewer:

- Read `boundary` and `Content-Length` from the headers. Do not assume values.
- Show each frame on arrival. The stream has no timestamps and no fixed frame
  rate, and a player that assumes one (FFmpeg assumes 25 per second) falls
  behind a faster stream. For FFmpeg use `-use_wallclock_as_timestamps 1`.

## Status

```json
{"camera":"back","device":"iPhone","height":720,"protocol":1,"viewers":1,"width":1280}
```

`camera` is `front` or `back`. `width` and `height` are those of the latest
picture, or 0 before the first. `viewers` counts open `/video` streams.
`protocol` goes up only for a change that breaks existing viewers; new fields
can appear at any time, so ignore unknown ones.

## Security

- Every address that shows anything about the camera needs the code.
- To make guessing slow, a server delays each refusal by 1 second and allows at
  most 12 connections at once. That is about 12 guesses per second for a
  million codes.
- Traffic, including the code, is plain HTTP. Someone who can record traffic on
  the same network can watch. Use a network you trust.
- The iPhone server refuses cellular connections.

## Not in version 1

Sound, H.264/HEVC video, automatic discovery of the phone, control of the phone
from the computer, and screen casting.
