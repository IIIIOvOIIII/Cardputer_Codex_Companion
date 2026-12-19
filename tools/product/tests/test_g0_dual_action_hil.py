import importlib.util
import json
import hashlib
import ssl
from unittest.mock import Mock
from pathlib import Path

import pytest


SCRIPT = (
    Path(__file__).resolve().parents[3]
    / "scripts"
    / "product"
    / "run_g0_dual_action_hil.py"
)


def load_script():
    spec = importlib.util.spec_from_file_location("g0_hil", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_device_url_is_bounded_to_local_https():
    module = load_script()
    assert (
        module.validate_device_url("https://192.168.1.195")
        == "https://192.168.1.195"
    )
    assert (
        module.validate_device_url("https://cardputer.local/")
        == "https://cardputer.local"
    )
    for invalid in (
        "http://192.168.1.195",
        "https://8.8.8.8",
        "https://user:secret@192.168.1.195",
        "https://192.168.1.195/path",
    ):
        with pytest.raises(ValueError, match="local HTTPS"):
            module.validate_device_url(invalid)


def test_g0_config_is_single_key_and_retains_disabled_chord():
    module = load_script()
    assert module.g0_config(True, 4, 25) == {
        "enabled": True,
        "modifiers": 4,
        "usages": [25],
    }
    assert module.g0_config(False, 9, 40) == {
        "enabled": False,
        "modifiers": 9,
        "usages": [40],
    }
    with pytest.raises(ValueError):
        module.g0_config(True, 16, 25)
    with pytest.raises(ValueError):
        module.g0_config(True, 4, 0)


def test_pinned_connection_sends_no_pin_to_wrong_device(monkeypatch):
    module = load_script()
    # Public root as an offline stand-in for a pinned DER leaf.
    leaf = ssl.create_default_context().get_ca_certs(binary_form=True)[0]
    digest = hashlib.sha256(leaf).hexdigest()
    monkeypatch.setattr(module.ssl, "get_server_certificate",
                        lambda *a, **kw: ssl.DER_cert_to_PEM_cert(leaf))
    transport = Mock()
    factory = Mock(return_value=transport)
    monkeypatch.setattr(module.http.client, "HTTPSConnection", factory)
    process = Mock(side_effect=AssertionError("unexpected subprocess"))
    monkeypatch.setattr(module.subprocess, "run", process)
    pin = "12345678"
    url = "https://cardputer.local"
    with pytest.raises(ValueError, match="mismatch"):
        module.PinnedDevice(url, pin, "0" * 64)
    factory.assert_not_called()
    client = module.PinnedDevice(url, pin, digest)
    assert client.context.verify_mode == ssl.CERT_REQUIRED
    transport.sock.getpeercert.return_value = b"different certificate"
    with pytest.raises(ValueError, match="mismatch"):
        client.request("/api/v1/status")
    transport.request.assert_not_called()
    transport.sock.getpeercert.return_value = leaf
    response = transport.getresponse.return_value
    response.status = 200
    response.read.return_value = b'{"saved":true}'
    assert client.request("/api/v1/settings/g0-chord", method="PUT",
                          payload={"enabled": True}) == {"saved": True}
    sent = transport.request.call_args
    assert sent.kwargs["headers"]["X-Cardputer-Pairing"] == pin
    assert pin not in str(sent.args) and pin not in str(sent.kwargs["body"])
    process.assert_not_called()


def test_report_records_only_metrics_and_detects_reset_or_queue_failure():
    module = load_script()
    lines = [
        'I product: g0 dual action queued',
        '{"hid":{"queue_failures":7}}',
        'I product: g0 dual action completed result=1',
        '{"hid":{"queue_failures":7}}',
    ]
    report = module.build_report(
        lines,
        before_state="READY",
        after_state="LIVE24",
        command_result="queued",
        host_chord_received=True,
        elapsed_ms=43,
    )
    assert report == {
        "microphone_before": "READY",
        "microphone_after": "LIVE24",
        "microphone_transitioned": True,
        "command_result": "queued",
        "completed": True,
        "ble_chord_sent": True,
        "host_chord_received": True,
        "elapsed_ms": 43,
        "boot_count": 0,
        "reset_reason": "none",
        "hid_queue_failure_delta": 0,
    }
    assert "pin" not in json.dumps(report).lower()

    failed = module.build_report(
        [
            '{"hid":{"queue_failures":2}}',
            'rst:0xc (RTC_SW_CPU_RST),boot:0x8',
            '{"hid":{"queue_failures":3}}',
        ],
        before_state="READY",
        after_state="READY",
        command_result="fallback",
        elapsed_ms=1000,
    )
    assert failed["boot_count"] == 1
    assert failed["reset_reason"] == "RTC_SW_CPU_RST"
    assert failed["hid_queue_failure_delta"] == 1
    with pytest.raises(ValueError, match="reset"):
        module.validate_report(failed)


def test_report_gate_requires_mic_transition_and_completion():
    module = load_script()
    base = {
        "microphone_before": "READY",
        "microphone_after": "LIVE24",
        "microphone_transitioned": True,
        "command_result": "queued",
        "completed": True,
        "ble_chord_sent": True,
        "host_chord_received": True,
        "elapsed_ms": 30,
        "boot_count": 0,
        "reset_reason": "none",
        "hid_queue_failure_delta": 0,
    }
    module.validate_report(base)
    for key, value in (
        ("microphone_transitioned", False),
        ("completed", False),
        ("ble_chord_sent", False),
        ("host_chord_received", False),
        ("command_result", "fallback"),
        ("hid_queue_failure_delta", 1),
    ):
        report = dict(base)
        report[key] = value
        with pytest.raises(ValueError):
            module.validate_report(report)


def test_disabled_report_requires_mic_only_and_no_hid_activity():
    module = load_script()
    report = {
        "microphone_before": "READY",
        "microphone_after": "LIVE24",
        "microphone_transitioned": True,
        "command_result": "mic_only",
        "completed": False,
        "elapsed_ms": 30,
        "boot_count": 0,
        "reset_reason": "none",
        "hid_queue_failure_delta": 0,
    }
    module.validate_report(report, enabled=False)
    for key, value in (
        ("command_result", "queued"),
        ("completed", True),
    ):
        invalid = dict(report)
        invalid[key] = value
        with pytest.raises(ValueError):
            module.validate_report(invalid, enabled=False)


def stress_lines(iterations=20, stack_values=(1024, 912)):
    lines = ['{"hid":{"queue_failures":4}}']
    for _ in range(iterations):
        lines.extend(
            [
                "HIL G0 CLICK QUEUED",
                "I product: g0 dual action completed result=1",
            ]
        )
    for value in stack_values:
        lines.append(
            json.dumps(
                {
                    "hid": {"queue_failures": 4},
                    "tasks": [
                        {
                            "name": "g0-dual",
                            "configured": 3072,
                            "high_water_free_bytes": value,
                        }
                    ],
                }
            )
        )
    return lines


def test_stress_report_counts_repeated_actions_and_g0_stack_headroom():
    module = load_script()
    report = module.build_stress_report(
        stress_lines(),
        expected_iterations=20,
        microphone_transition_count=20,
        host_chord_count=20,
        elapsed_ms=12345,
    )

    assert report == {
        "expected_iterations": 20,
        "acknowledgement_count": 20,
        "completion_count": 20,
        "queued_count": 20,
        "ble_chord_count": 20,
        "host_chord_count": 20,
        "microphone_transition_count": 20,
        "boot_count": 0,
        "reset_reason": "none",
        "hid_queue_failure_delta": 0,
        "g0_stack_min_free_bytes": 912,
        "elapsed_ms": 12345,
    }
    module.validate_stress_report(
        report,
        expected_iterations=20,
        minimum_stack_free_bytes=768,
    )
    serialized = json.dumps(report).lower()
    for forbidden in ("pin", "device_url", "modifiers", "usage", "audio"):
        assert forbidden not in serialized


@pytest.mark.parametrize(
    ("field", "value", "message"),
    [
        ("acknowledgement_count", 19, "acknowledgement"),
        ("completion_count", 19, "completion"),
        ("queued_count", 19, "queue"),
        ("ble_chord_count", 19, "BLE"),
        ("host_chord_count", 19, "host"),
        ("microphone_transition_count", 19, "microphone"),
        ("boot_count", 1, "reset"),
        ("hid_queue_failure_delta", 1, "queue"),
        ("g0_stack_min_free_bytes", 767, "stack"),
    ],
)
def test_stress_gate_rejects_any_incomplete_or_unsafe_iteration(
    field, value, message
):
    module = load_script()
    report = module.build_stress_report(
        stress_lines(),
        expected_iterations=20,
        microphone_transition_count=20,
        host_chord_count=20,
        elapsed_ms=12345,
    )
    report[field] = value

    with pytest.raises(ValueError, match=message):
        module.validate_stress_report(
            report,
            expected_iterations=20,
            minimum_stack_free_bytes=768,
        )


def test_iterations_are_bounded_and_disabled_mode_is_single_click(tmp_path):
    module = load_script()
    common = [
        "--port",
        "/dev/null",
        "--device-url",
        "https://192.168.1.195",
        "--output",
        str(tmp_path / "report.json"),
    ]
    assert module.parse_args([*common, "--iterations", "20"]).iterations == 20
    for invalid in ("0", "101"):
        with pytest.raises(SystemExit):
            module.parse_args([*common, "--iterations", invalid])
    with pytest.raises(SystemExit):
        module.parse_args(
            [*common, "--disabled", "--iterations", "2"]
        )


@pytest.mark.parametrize("result", ["2", "0", "11", "", "1x"])
def test_failed_or_invalid_completion_cannot_pass_either_gate(result):
    module = load_script()
    lines = [line.replace("result=1", "result=" + result)
             for line in stress_lines(iterations=1)]
    single = module.build_report(
        lines, before_state="READY", after_state="LIVE16",
        command_result="queued", elapsed_ms=100, host_chord_received=True,
    )
    with pytest.raises(ValueError, match="BLE"):
        module.validate_report(single)
    repeated = module.build_stress_report(
        lines, expected_iterations=1, microphone_transition_count=1,
        host_chord_count=1, elapsed_ms=100,
    )
    with pytest.raises(ValueError, match="BLE"):
        module.validate_stress_report(repeated, expected_iterations=1)


def test_no_transport_or_host_evidence_means_no_pass():
    module = load_script()
    lines = stress_lines(iterations=1)
    kwargs = dict(before_state="READY", after_state="LIVE24",
                  command_result="queued", elapsed_ms=200)
    with pytest.raises(ValueError, match="host"):
        module.validate_report(module.build_report(lines, **kwargs))
    with pytest.raises(ValueError, match="queue"):
        module.validate_report(module.build_report(
            lines[:3], host_chord_received=True, **kwargs,
        ))
    with pytest.raises(ValueError, match="microphone"):
        module.validate_report(module.build_report(
            lines, host_chord_received=True,
            **{**kwargs, "after_state": "ERROR"},
        ))
    lines[1] = "HIL G0 CLICK FALLBACK"
    stress = module.build_stress_report(
        lines, expected_iterations=1, microphone_transition_count=1,
        host_chord_count=1, elapsed_ms=100,
    )
    with pytest.raises(ValueError, match="queue"):
        module.validate_stress_report(stress, expected_iterations=1)
