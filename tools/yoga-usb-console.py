#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read the Yoga Snapboot CDC console and optionally send complete command lines."""

import argparse
import queue
import sys
import threading
from pathlib import Path


SHELL_READY = b"YOGA_USB_SHELL_READY"


def read_commands(commands):
    for line in sys.stdin:
        commands.put(line.rstrip("\r\n"))


def connect_console(port, display, log, commands):
    pending = b""
    ready = False
    while True:
        chunk = port.read(4096)
        if chunk:
            log.write(chunk)
            log.flush()
            display.write(chunk)
            display.flush()
            if not ready:
                seen = pending + chunk
                ready = SHELL_READY in seen
                pending = seen[-len(SHELL_READY) + 1:]
        try:
            line = commands.get_nowait()
        except queue.Empty:
            continue
        if not ready:
            print("Waiting for YOGA_USB_SHELL_READY. Command discarded.", file=sys.stderr)
            continue
        data = line.encode("utf-8") + b"\r"
        if len(data) > 1024 or any(byte < 0x20 or byte == 0x7f for byte in data[:-1]):
            print("Enter one command line of up to 1023 bytes.", file=sys.stderr)
            continue
        if port.write(data) != len(data):
            raise OSError("short write; check the guest before trying the command again")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, help="explicit CDC port, e.g. COM5 or /dev/ttyACM0")
    parser.add_argument("--log", type=Path, required=True)
    parser.add_argument("--interactive", action="store_true", help="send lines after the guest shell is ready")
    args = parser.parse_args()
    try:
        import serial
    except ImportError:
        parser.error("pySerial is required for a real CDC port (python -m pip install pyserial)")

    try:
        with serial.Serial(args.device, 115200, timeout=0.20, write_timeout=2) as port, args.log.open("ab") as log:
            commands = queue.Queue(maxsize=16)
            if args.interactive:
                threading.Thread(target=read_commands, args=(commands,), daemon=True).start()
            connect_console(port, sys.stdout.buffer, log, commands)
    except KeyboardInterrupt:
        return 0
    except (OSError, serial.SerialException) as error:
        print(f"Yoga console disconnected: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
