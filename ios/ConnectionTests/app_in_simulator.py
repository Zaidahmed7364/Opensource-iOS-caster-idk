"""Checks the real app, running in the iPhone Simulator, from several "computers".

Needs the addresses from Tests/ConnectionTests/Client.swift. The Simulator has no camera,
so this covers connecting and broken input, not the picture.
"""
import json
import random
import socket
import struct
import subprocess
import sys
import time

USB, PHONE, STRANGER, ANOTHER = "127.0.0.1", "10.77.0.1", "10.77.0.3", "10.77.0.4"


class PC:
    def __init__(self, source):
        self.socket = socket.create_connection(
            (USB if source == USB else PHONE, 47200), timeout=5, source_address=(source, 0))
        self.data = b""

    def send(self, message):
        body = message if isinstance(message, bytes) else json.dumps(message).encode()
        try:
            self.socket.sendall(struct.pack("<BBHIq", 1, 0, 0, len(body), 0) + body)
        except OSError:
            return False
        return True

    def wait(self, kind, seconds=5):
        """The next message of this kind, or None when it does not come or the phone closes."""
        end = time.time() + seconds
        while True:
            while len(self.data) >= 16:
                length = struct.unpack("<I", self.data[4:8])[0]
                if len(self.data) < 16 + length:
                    break
                packet, self.data = self.data[:16 + length], self.data[16 + length:]
                if packet[0] == 1 and json.loads(packet[16:])["t"] == kind:
                    return json.loads(packet[16:])
            left = end - time.time()
            if left <= 0:
                return None
            self.socket.settimeout(left)
            try:
                more = self.socket.recv(65536)
            except OSError:
                return None
            if not more:
                return None
            self.data += more

    def close(self):
        self.socket.close()


def check(ok, what):
    print(("ok      " if ok else "FAILED  ") + what, flush=True)
    if not ok:
        sys.exit(1)


def app_id():
    lines = subprocess.run(["pgrep", "-f", "AnyCam.app/AnyCam"], capture_output=True, text=True).stdout.split()
    return lines[0] if lines else None


for _ in range(120):
    try:
        PC(USB).close()
        break
    except OSError:
        time.sleep(1)
first_id = app_id()
check(first_id, "the app runs and listens")
time.sleep(1)

pc = PC(USB)
hello = pc.wait("hello")
check(hello and hello["role"] == "camera", "a PC on the cable is greeted")
check(pc.wait("caps"), "a PC on the cable gets the list of cameras without a question")
stranger = PC(STRANGER)
event = stranger.wait("event")
check(event and event["code"] == "busy", "a stranger is turned away while the cable is in use")
pc.send({"t": "ping", "id": 5})
check((pc.wait("pong") or {}).get("id") == 5, "the PC on the cable does not notice")

kinds = ["hello", "configure", "start", "stop", "set", "focus", "keyframe", "tally", "photo", "ping", "ui", "what"]
keys = ["width", "height", "fps", "bitrate", "keyframeInterval", "codec", "orientation", "audio", "camera", "zoom",
        "zoomRate", "focusMode", "lensPosition", "ev", "iso", "shutter", "exposureMode", "wbMode", "temperature", "tint",
        "torch", "hdr", "stabilization", "x", "y", "focus", "id", "format", "dim", "live", "proto", "name"]
values = [0, -1, 1, 1e300, -1e300, 2 ** 63, 2 ** 62, 1e-300, "nan", "inf", "", "manual", "x" * 5000, None, True, [], {}, [[1]]]
random.seed(1)
for n in range(1500):
    message = {"t": random.choice(kinds)}
    for key in random.sample(keys, random.randint(0, 8)):
        message[key] = random.choice(values)
    if not pc.send(message):
        check(False, "the connection stays open during 1500 strange messages")
pc.send({"t": "stop"})
pc.send({"t": "ping", "id": 6})
deadline = time.time() + 30
while (answer := pc.wait("pong", 30)) and answer.get("id") != 6 and time.time() < deadline:
    pass
check(answer and answer.get("id") == 6, "the app still answers after 1500 strange messages")
pc.close()

# The camera has its own queue, which may still be busy with hundreds of starts and stops.
pc = PC(USB)
began = time.time()
cameras = None
while not cameras and time.time() - began < 90 and pc.send({"t": "ping"}):  # silent PCs are dropped
    cameras = pc.wait("caps", 1)
check(cameras, "the camera part still answers too")
print(f"        after {time.time() - began:.1f} s")
pc.close()
time.sleep(1)

stranger = PC(STRANGER)
check(stranger.wait("hello"), "a new PC on Wi-Fi is greeted")
stranger.send({"t": "start"})
stranger.send({"t": "ping", "id": 1})
check(stranger.wait("pong"), "it is kept waiting")
check(stranger.wait("caps", 2) is None, "it gets nothing before the user says yes")
other = PC(ANOTHER)
event = other.wait("event")
check(event and event["code"] == "busy", "a second PC cannot swap the question")
pc = PC(USB)
check(pc.wait("caps"), "the cable works while the question is on the screen")
check(app_id() == first_id, "the app never crashed")
