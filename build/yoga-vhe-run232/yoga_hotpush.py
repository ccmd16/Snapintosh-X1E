# SPDX-License-Identifier: MIT
"""Push a file through the existing, confirmed macOS console."""
import base64
from hashlib import sha256
from itertools import chain
from pathlib import Path
from queue import Full
import re
from secrets import token_hex
import sys
from threading import Condition


ROOT = "/private/var/tmp/snapintosh-hot"
# Only the last independently encoded chunk may have base64 padding.
CHUNK_BYTES = 480
ACK_TIMEOUT = 45


class HotPush:
    def __init__(self, commands, event):
        self.commands = commands
        self.event = event
        self.condition = Condition()
        self.expected = None
        self.tail = b""
        self.acknowledged = False

    def observe(self, payload):
        with self.condition:
            if self.expected is None or self.acknowledged:
                return
            window = self.tail + payload
            if re.search(rb"(?:^|[\r\n])" + re.escape(self.expected) + rb"(?=[\r\n])", window):
                self.acknowledged = True
                self.condition.notify()
            self.tail = window[-(len(self.expected) + 2):]

    def exchange(self, command, token, step):
        # printf receives separate arguments so terminal input echo cannot be an ACK.
        line = command + f" && printf '\\nYOGA_HOTPUSH %s %s\\n' {token} {step}"
        if len(line.encode("ascii")) > 1023:
            raise ValueError("Hot-push command exceeds the console line limit.")

        with self.condition:
            self.expected = f"YOGA_HOTPUSH {token} {step}".encode("ascii")
            self.tail = b""
            self.acknowledged = False
        try:
            for _ in range(2):
                try:
                    self.commands.put(line, timeout=ACK_TIMEOUT)
                except Full as error:
                    raise TimeoutError("The guest console did not drain its command queue.") from error
                with self.condition:
                    if self.condition.wait_for(lambda: self.acknowledged, ACK_TIMEOUT):
                        return
            raise TimeoutError(f"No guest acknowledgement for {step}.")
        finally:
            with self.condition:
                self.expected = None

    def push(self, path):
        path = Path(path)
        token = token_hex(8)
        name = re.sub(r"[^A-Za-z0-9._-]", "_", path.name)[:52]
        pending = f"{ROOT}/.incoming-{token}"

        with path.open("rb") as source:
            digest = sha256()
            for block in iter(lambda: source.read(1 << 20), b""):
                digest.update(block)
            expected = digest.hexdigest()
            size = source.tell()
            source.seek(0)
            destination = f"{ROOT}/{expected[:20]}-{name}"
            self.event(f"HOT_PUSH_BEGIN bytes={size} sha256={expected}")
            self.exchange(
                f"{{ [ -d {ROOT} ] || /bin/mkdir -m 700 {ROOT}; }} && "
                f"[ ! -L {ROOT} ] && [ -O {ROOT} ] && /bin/chmod 700 {ROOT} && "
                f"{{ [ -d {pending} ] || /bin/mkdir -m 700 {pending}; }} && "
                f"[ ! -L {pending} ] && [ -O {pending} ]",
                token, "prepare",
            )
            pieces = chain((source.read(CHUNK_BYTES),), iter(lambda: source.read(CHUNK_BYTES), b""))
            sent = 0
            for index, piece in enumerate(pieces):
                encoded = base64.b64encode(piece).decode("ascii")
                self.exchange(
                    f"printf '%s' '{encoded}' > {pending}/p.{index:010d}", token, f"p{index:010d}",
                )
                sent += len(piece)
                if (index + 1) % 128 == 0:
                    self.event(f"HOT_PUSH_PROGRESS bytes={sent}")

        payload = f"{pending}/payload"
        self.exchange(
            f"/bin/cat {pending}/p.* | /usr/bin/base64 -D > {payload} && "
            f"/bin/chmod 600 {payload} && yoga_hp_sum=$(/usr/bin/shasum -a 256 {payload}) && "
            f'[ "${{yoga_hp_sum%% *}}" = {expected} ]',
            token, "verify",
        )
        self.exchange(
            f"[ ! -L {destination} ] && "
            f"{{ [ -f {destination} ] || /bin/ln {payload} {destination}; }} && "
            f"yoga_hp_sum=$(/usr/bin/shasum -a 256 {destination}) && "
            f'[ "${{yoga_hp_sum%% *}}" = {expected} ]',
            token, "publish",
        )
        self.event(f"HOT_PUSH_READY path={destination} bytes={size} sha256={expected}")
        try:
            self.exchange(
                f"/bin/sh -c 'if [ -d {pending} ]; then "
                f"/bin/rm -f {pending}/p.* {payload} && /bin/rmdir {pending}; fi'",
                token, "cleanup",
            )
        except OSError:
            self.event(f"HOT_PUSH_STAGING_REMAINS path={pending}")
        return destination


def read_commands(commands, milestones, hotpush, event):
    for line in sys.stdin:
        command = line.rstrip("\r\n")
        if not command.startswith(":push "):
            commands.put(command)
            continue
        if not milestones.confirmed:
            event("HOT_PUSH_WAITING_FOR_SHELL")
            continue
        try:
            hotpush.push(command[6:].strip().strip('"'))
        except (OSError, ValueError) as exc:
            event(f"HOT_PUSH_FAILED {exc}")
