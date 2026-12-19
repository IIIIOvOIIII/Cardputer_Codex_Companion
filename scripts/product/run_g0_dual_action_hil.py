#!/usr/bin/env python3
"""Run a metrics-only G0 chord-then-microphone hardware gate."""

from __future__ import annotations

import argparse
from contextlib import contextmanager
import getpass
import hashlib
import http.client
import ipaddress
import json
import os
import re
import select
import subprocess
import sys
import ssl
import threading
import time
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit, urlunsplit


def validate_device_url(value: str) -> str:
    parsed = urlsplit(value)
    host = parsed.hostname
    if (
        parsed.scheme != "https"
        or host is None
        or parsed.username is not None
        or parsed.password is not None
        or parsed.path not in {"", "/"}
        or parsed.query
        or parsed.fragment
    ):
        raise ValueError("device URL must be a local HTTPS base URL")
    try:
        is_local = ipaddress.ip_address(host).is_private
    except ValueError:
        is_local = host.lower().endswith(".local")
    if not is_local:
        raise ValueError("device URL must be a local HTTPS base URL")
    authority = host if parsed.port is None else f"{host}:{parsed.port}"
    return urlunsplit(("https", authority, "", "", ""))


def g0_config(enabled: bool, modifiers: int, usage: int) -> dict[str, Any]:
    if not 0 <= modifiers <= 15:
        raise ValueError("modifiers must be within 0..15")
    if not 4 <= usage <= 101:
        raise ValueError("usage must be within 4..101")
    return {
        "enabled": bool(enabled),
        "modifiers": modifiers,
        "usages": [usage],
    }


class PinnedDevice:
    """Use the already-paired Agent leaf as the only TLS trust anchor."""

    def __init__(self, base_url: str, pairing: str, digest: str) -> None:
        address = urlsplit(validate_device_url(base_url))
        self.host = address.hostname
        self.port = address.port or 443
        if not re.fullmatch(r"[0-9]{8}", pairing):
            raise ValueError("device PIN must be exactly 8 digits")
        if not re.fullmatch(r"[a-fA-F0-9]{64}", digest):
            raise ValueError("paired device certificate fingerprint required")
        self.digest = digest.lower()
        self.pairing = pairing
        pem = ssl.get_server_certificate((self.host, self.port), timeout=5)
        self._check_leaf(ssl.PEM_cert_to_DER_cert(pem))
        # Cardputer certificates identify the device independently of its LAN IP.
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        self.context.check_hostname = False
        self.context.load_verify_locations(cadata=pem)

    def _check_leaf(self, leaf: bytes) -> None:
        if hashlib.sha256(leaf).hexdigest() != self.digest:
            raise ValueError("device certificate mismatch")

    def request(
        self, path: str, *, method: str = "GET",
        payload: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        connection = http.client.HTTPSConnection(
            self.host, self.port, timeout=10, context=self.context,
        )
        try:
            connection.connect()
            self._check_leaf(connection.sock.getpeercert(binary_form=True))
            body = None if payload is None else json.dumps(payload).encode()
            connection.request(method, path, body=body, headers={
                "Content-Type": "application/json",
                "X-Cardputer-Pairing": self.pairing,
            })
            response = connection.getresponse()
            if not 200 <= response.status < 300:
                raise RuntimeError(f"device HTTP {response.status}")
            value = json.loads(response.read(65536))
            if not isinstance(value, dict):
                raise RuntimeError("device returned a non-object response")
            return value
        finally:
            connection.close()


def _paired_fingerprint() -> str:
    config = (Path.home() / "Library/Application Support"
              / "CardputerCodexCompanion/config.json")
    if not config.exists() or config.stat().st_mode & 0o077:
        raise ValueError("pair the Mac Agent first or provide --certificate-sha256")
    return str(json.loads(config.read_text()).get("certificate_sha256", ""))


def microphone_state(snapshot: dict[str, Any]) -> str:
    microphone = snapshot.get("microphone")
    if not isinstance(microphone, dict):
        return ""
    return str(microphone.get("state", "")).upper()


def _json_from_line(line: str) -> dict[str, Any] | None:
    start = line.find("{")
    if start < 0:
        return None
    try:
        value = json.loads(line[start:])
    except json.JSONDecodeError:
        return None
    return value if isinstance(value, dict) else None


def _hid_values(lines: list[str], key: str) -> list[int]:
    values = []
    for line in lines:
        value = _json_from_line(line)
        hid = value.get("hid") if value is not None else None
        if isinstance(hid, dict) and type(hid.get(key)) is int:
            values.append(hid[key])
    return values


def _task_stack_free_values(lines: list[str], name: str) -> list[int]:
    values = []
    for line in lines:
        value = _json_from_line(line)
        tasks = value.get("tasks") if value is not None else None
        if not isinstance(tasks, list):
            continue
        for task in tasks:
            if (
                isinstance(task, dict)
                and task.get("name") == name
                and "high_water_free_bytes" in task
            ):
                values.append(int(task["high_water_free_bytes"]))
    return values


def _reset_reason(lines: list[str]) -> tuple[int, str]:
    reasons = []
    for line in lines:
        match = re.search(r"rst:0x[0-9a-fA-F]+\s+\(([^)]+)\)", line)
        if match:
            reasons.append(match.group(1))
    return len(reasons), reasons[-1] if reasons else "none"


def _queue_delta(lines: list[str]) -> int | None:
    values = _hid_values(lines, "queue_failures")
    if len(values) < 2 or values[0] < 0 or values != sorted(values):
        return None
    return values[-1] - values[0]


def _completion_successes(lines: list[str]) -> list[bool]:
    prefix = "g0 dual action completed result="
    return [
        bool(re.fullmatch(r"1(?:\x1b\[0m)?", line.split(prefix, 1)[1].strip()))
        for line in lines if prefix in line
    ]


def build_report(
    lines: list[str],
    *,
    before_state: str,
    after_state: str,
    command_result: str,
    elapsed_ms: int,
    host_chord_received: bool = False,
) -> dict[str, Any]:
    queue_delta = _queue_delta(lines)
    completions = _completion_successes(lines)
    boot_count, reset_reason = _reset_reason(lines)
    return {
        "microphone_before": before_state,
        "microphone_after": after_state,
        "microphone_transitioned": (
            _is_stable_microphone_state(before_state)
            and _is_stable_microphone_state(after_state)
            and _microphone_is_live(before_state) != _microphone_is_live(after_state)
        ),
        "command_result": command_result,
        "completed": bool(completions),
        "ble_chord_sent": completions == [True],
        "host_chord_received": host_chord_received,
        "elapsed_ms": int(elapsed_ms),
        "boot_count": boot_count,
        "reset_reason": reset_reason,
        "hid_queue_failure_delta": queue_delta,
    }


def validate_report(report: dict[str, Any], *, enabled: bool = True) -> None:
    if int(report["boot_count"]) != 0:
        raise ValueError("device reset during G0 HIL")
    if not report["microphone_transitioned"]:
        raise ValueError("microphone state did not transition")
    if report.get("hid_queue_failure_delta") != 0:
        raise ValueError("HID queue failure observed")
    if enabled:
        if report["command_result"] != "queued":
            raise ValueError("G0 dual action was not queued")
        if not report["completed"]:
            raise ValueError("G0 dual action did not complete")
        if report.get("ble_chord_sent") is not True:
            raise ValueError("BLE chord transmission failed or ambiguous")
        if report.get("host_chord_received") is not True:
            raise ValueError("host chord press and release unverified")
    else:
        if report["command_result"] != "mic_only":
            raise ValueError("disabled G0 did not use Mic-only path")
        if report["completed"] or report.get("host_chord_received"):
            raise ValueError("disabled G0 unexpectedly ran dual action")


def build_stress_report(
    lines: list[str],
    *,
    expected_iterations: int,
    microphone_transition_count: int,
    elapsed_ms: int,
    host_chord_count: int = 0,
) -> dict[str, Any]:
    queue_delta = _queue_delta(lines)
    completions = _completion_successes(lines)
    stack_values = _task_stack_free_values(lines, "g0-dual")
    boot_count, reset_reason = _reset_reason(lines)
    return {
        "expected_iterations": int(expected_iterations),
        "acknowledgement_count": sum(
            "HIL G0 CLICK " in line for line in lines
        ),
        "queued_count": sum(
            line.strip() == "HIL G0 CLICK QUEUED" for line in lines
        ),
        "completion_count": len(completions),
        "ble_chord_count": sum(completions),
        "host_chord_count": host_chord_count,
        "microphone_transition_count": int(
            microphone_transition_count
        ),
        "boot_count": boot_count,
        "reset_reason": reset_reason,
        "hid_queue_failure_delta": queue_delta,
        "g0_stack_min_free_bytes": (
            min(stack_values) if stack_values else 0
        ),
        "elapsed_ms": int(elapsed_ms),
    }


def validate_stress_report(
    report: dict[str, Any],
    *,
    expected_iterations: int,
    minimum_stack_free_bytes: int = 768,
) -> None:
    if int(report["boot_count"]) != 0:
        raise ValueError("device reset during repeated G0 HIL")
    if int(report["acknowledgement_count"]) != expected_iterations:
        raise ValueError("G0 acknowledgement count mismatch")
    if int(report["completion_count"]) != expected_iterations:
        raise ValueError("G0 completion count mismatch")
    if report.get("queued_count") != expected_iterations:
        raise ValueError("G0 queue acknowledgement mismatch")
    if report.get("ble_chord_count") != expected_iterations:
        raise ValueError("BLE chord transmission failed")
    if report.get("host_chord_count") != expected_iterations:
        raise ValueError("host chord press and release unverified")
    if int(report["microphone_transition_count"]) != expected_iterations:
        raise ValueError("microphone transition count mismatch")
    if report.get("hid_queue_failure_delta") != 0:
        raise ValueError("HID queue failure observed")
    if int(report["g0_stack_min_free_bytes"]) < minimum_stack_free_bytes:
        raise ValueError("G0 task stack headroom below minimum")


class SerialMonitor:
    def __init__(self, descriptor: int) -> None:
        self._descriptor = descriptor
        self._stop = threading.Event()
        self._condition = threading.Condition()
        self._lines: list[str] = []
        self._thread = threading.Thread(target=self._read, daemon=True)

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._thread.join(timeout=2)

    def send(self, command: bytes) -> None:
        pending = memoryview(command)
        deadline = time.monotonic() + 5
        while pending:
            try:
                written = os.write(self._descriptor, pending)
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError("serial command write timed out")
                select.select([], [self._descriptor], [], remaining)
                continue
            if written <= 0:
                raise OSError("serial command write made no progress")
            pending = pending[written:]

    def wait_for_any(
        self, patterns: tuple[str, ...], timeout: float
    ) -> str | None:
        deadline = time.monotonic() + timeout
        with self._condition:
            while True:
                for pattern in patterns:
                    if any(pattern in line for line in self._lines):
                        return pattern
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return None
                self._condition.wait(remaining)

    def wait_for_line_count(
        self, pattern: str, count: int, timeout: float
    ) -> bool:
        deadline = time.monotonic() + timeout
        with self._condition:
            while True:
                if sum(pattern in line for line in self._lines) >= count:
                    return True
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._condition.wait(remaining)

    def wait_for_metric_count(self, count: int, timeout: float) -> bool:
        deadline = time.monotonic() + timeout
        with self._condition:
            while True:
                if len(_hid_values(self._lines, "queue_failures")) >= count:
                    return True
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._condition.wait(remaining)

    def wait_for_task_metric_count(
        self, name: str, count: int, timeout: float
    ) -> bool:
        deadline = time.monotonic() + timeout
        with self._condition:
            while True:
                if len(_task_stack_free_values(self._lines, name)) >= count:
                    return True
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._condition.wait(remaining)

    @property
    def lines(self) -> list[str]:
        with self._condition:
            return list(self._lines)

    def _read(self) -> None:
        pending = b""
        while not self._stop.is_set():
            try:
                ready, _, _ = select.select(
                    [self._descriptor], [], [], 0.25
                )
                if not ready:
                    continue
                chunk = os.read(self._descriptor, 4096)
            except (BlockingIOError, OSError):
                if self._stop.is_set():
                    return
                continue
            if not chunk:
                continue
            pending += chunk
            while b"\n" in pending:
                raw, pending = pending.split(b"\n", 1)
                line = raw.decode("utf-8", errors="replace").rstrip("\r")
                with self._condition:
                    self._lines.append(line)
                    if len(self._lines) > 2048:
                        del self._lines[:-2048]
                    self._condition.notify_all()


def _read_pin(path: Path | None) -> str:
    if path is None:
        value = getpass.getpass("Cardputer device PIN: ").strip()
    else:
        if path.stat().st_mode & 0o077:
            raise ValueError("PIN file must not be accessible by group/other")
        value = path.read_text().strip()
    if not re.fullmatch(r"[0-9]{8}", value):
        raise ValueError("device PIN must be exactly 8 digits")
    return value


def _is_stable_microphone_state(state: str) -> bool:
    return state == "READY" or state in {"LIVE16", "LIVE24"}


def _microphone_is_live(state: str) -> bool:
    return state in {"LIVE16", "LIVE24"}


def _wait_for_stable_microphone_state(
    device: PinnedDevice,
    timeout: float = 10,
    *,
    opposite_of: str | None = None,
) -> str:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        state = microphone_state(
            device.request("/api/v1/status")
        )
        if _is_stable_microphone_state(state) and (
            opposite_of is None
            or _microphone_is_live(state)
            != _microphone_is_live(opposite_of)
        ):
            return state
        time.sleep(0.1)
    if opposite_of is None:
        raise TimeoutError("microphone did not reach a stable state")
    raise TimeoutError("microphone did not reach the opposite stable state")


def _bounded_iterations(value: str) -> int:
    parsed = int(value)
    if not 1 <= parsed <= 100:
        raise argparse.ArgumentTypeError("iterations must be within 1..100")
    return parsed


@contextmanager
def _observe_host_chord(probe: Path, modifiers: int, usage: int):
    with subprocess.Popen(
        [str(probe), str(modifiers), str(usage)], stdout=subprocess.PIPE,
    ) as process:
        try:
            stream = process.stdout
            if (not select.select([stream], [], [], 5)[0]
                    or stream.readline() != b"READY\n"):
                raise RuntimeError(
                    "host probe unavailable; check Cardputer and Input Monitoring"
                )
            yield
            if process.wait(timeout=5) != 0:
                raise RuntimeError("host did not observe the exact chord and release")
        finally:
            if process.poll() is None:
                process.kill()


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", required=True, type=Path)
    parser.add_argument(
        "--device-url", required=True, type=validate_device_url
    )
    parser.add_argument("--pin-file", type=Path)
    parser.add_argument("--certificate-sha256", help="default: paired Mac Agent leaf fingerprint")
    parser.add_argument("--modifiers", type=int, default=4)
    parser.add_argument("--usage", type=int, default=25)
    parser.add_argument("--disabled", action="store_true")
    parser.add_argument(
        "--host-probe", type=Path, default=Path("build/hil/g0_host_probe"),
        help="compiled macOS g0_host_probe.m (required for enabled G0)",
    )
    parser.add_argument(
        "--iterations", type=_bounded_iterations, default=1
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("build/hil/g0-dual-action.json"),
    )
    args = parser.parse_args(argv)
    if args.disabled and args.iterations != 1:
        parser.error("--disabled requires --iterations 1")
    return args


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if not args.disabled and not os.access(args.host_probe, os.X_OK):
        raise SystemExit("build scripts/product/g0_host_probe.m before enabled G0 HIL")
    if not args.port.exists():
        raise SystemExit(f"serial port not found: {args.port}")
    try:
        pairing = _read_pin(args.pin_file)
        desired = g0_config(
            not args.disabled, args.modifiers, args.usage
        )
    except ValueError as error:
        raise SystemExit(str(error)) from error

    device = PinnedDevice(
        args.device_url, pairing, args.certificate_sha256 or _paired_fingerprint()
    )
    prior = device.request("/api/v1/settings/g0-chord")
    descriptor = os.open(args.port, os.O_RDWR | os.O_NONBLOCK)
    monitor = SerialMonitor(descriptor)
    monitor.start()
    after_state = ""
    triggered = False
    try:
        saved = device.request(
            "/api/v1/settings/g0-chord",
            method="PUT",
            payload=desired,
        )
        if saved.get("saved") is not True:
            raise RuntimeError("device did not confirm G0 settings")
        if device.request("/api/v1/settings/g0-chord") != desired:
            raise RuntimeError("G0 settings readback mismatch")
        if not monitor.wait_for_metric_count(1, timeout=3):
            raise TimeoutError("runtime metrics unavailable")
        if not monitor.wait_for_task_metric_count(
            "g0-dual", 1, timeout=3
        ):
            raise TimeoutError("G0 task metrics unavailable")
        started_at = time.monotonic()
        if args.disabled:
            before_state = _wait_for_stable_microphone_state(device)
            triggered = True
            monitor.send(b"HIL G0 CLICK\n")
            if not monitor.wait_for_line_count(
                "HIL G0 CLICK ", 1, timeout=2
            ):
                raise TimeoutError(
                    "G0 HIL command acknowledgement timed out"
                )
            response = next(
                line
                for line in reversed(monitor.lines)
                if "HIL G0 CLICK " in line
            )
            command_result = response.rsplit(" ", 1)[-1].lower()
            after_state = _wait_for_stable_microphone_state(
                device, opposite_of=before_state
            )
            metric_count = len(_hid_values(monitor.lines, "queue_failures"))
            if not monitor.wait_for_metric_count(metric_count + 1, timeout=3):
                raise TimeoutError("post-action runtime metrics unavailable")
            elapsed_ms = int(
                (time.monotonic() - started_at) * 1000
            )
            report = build_report(
                monitor.lines,
                before_state=before_state,
                after_state=after_state,
                command_result=command_result,
                elapsed_ms=elapsed_ms,
            )
            validate_report(report, enabled=False)
        else:
            transition_count = 0
            host_chord_count = 0
            for iteration in range(1, args.iterations + 1):
                before_state = _wait_for_stable_microphone_state(device)
                with _observe_host_chord(args.host_probe, args.modifiers, args.usage):
                    triggered = True
                    monitor.send(b"HIL G0 CLICK\n")
                    if not monitor.wait_for_line_count(
                        "HIL G0 CLICK ", iteration, timeout=2
                    ):
                        raise TimeoutError("G0 HIL acknowledgement timed out")
                    if not monitor.wait_for_line_count(
                        "g0 dual action completed result=", iteration, timeout=2
                    ):
                        raise TimeoutError("G0 HIL completion timed out")
                    lines = monitor.lines
                    acknowledgements = [
                        line.strip() for line in lines if "HIL G0 CLICK " in line
                    ]
                    if acknowledgements != ["HIL G0 CLICK QUEUED"] * iteration:
                        raise RuntimeError("G0 dual action was not queued exactly once")
                    if _completion_successes(lines) != [True] * iteration:
                        raise RuntimeError("G0 BLE chord failed or duplicated")
                host_chord_count += 1
                after_state = _wait_for_stable_microphone_state(
                    device, opposite_of=before_state,
                )
                transition_count += 1
            metric_count = len(_hid_values(monitor.lines, "queue_failures"))
            g0_metric_count = len(_task_stack_free_values(monitor.lines, "g0-dual"))
            if not monitor.wait_for_metric_count(
                metric_count + 1, timeout=3
            ):
                raise TimeoutError("post-action runtime metrics unavailable")
            if not monitor.wait_for_task_metric_count(
                "g0-dual", g0_metric_count + 1, timeout=3
            ):
                raise TimeoutError("post-action G0 metrics unavailable")
            elapsed_ms = int(
                (time.monotonic() - started_at) * 1000
            )
            report = build_stress_report(
                monitor.lines,
                expected_iterations=args.iterations,
                microphone_transition_count=transition_count,
                host_chord_count=host_chord_count,
                elapsed_ms=elapsed_ms,
            )
            validate_stress_report(
                report,
                expected_iterations=args.iterations,
            )
    finally:
        try:
            try:
                if triggered:
                    monitor.send(b"HIL MIC STOP\n")
                    if not monitor.wait_for_any(
                        ("HIL MIC STOP ACCEPTED", "HIL MIC STOP NOOP"),
                        timeout=2,
                    ):
                        raise RuntimeError("check microphone: stop was not confirmed")
                    if _wait_for_stable_microphone_state(device) != "READY":
                        raise RuntimeError("check microphone: still live after cleanup")
            finally:
                device.request(
                    "/api/v1/settings/g0-chord", method="PUT", payload=prior,
                )
                if device.request("/api/v1/settings/g0-chord") != prior:
                    raise RuntimeError("G0 settings restore failed")
        finally:
            monitor.stop()
            os.close(descriptor)

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        json.dumps(report, indent=2, sort_keys=True) + "\n"
    )
    print(f"PASS: {args.output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
