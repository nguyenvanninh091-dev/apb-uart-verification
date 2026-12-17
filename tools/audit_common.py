"""Shared consistency checks for reports produced by the UART testbench."""

import re
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEEP_LOGS = ROOT / "logs" / "deep"

# Independent reference: cycles per bit at 25 MHz, specification section 5.3.
BIT_CLOCKS = {
    2400: 10417,
    4800: 5208,
    9600: 2604,
    19200: 1302,
    38400: 651,
    57600: 434,
    115200: 217,
    230400: 109,
    460800: 54,
    921600: 27,
}
MANDATORY_BAUD = (2400, 4800, 9600, 19200, 38400, 57600, 115200)
RESULT = re.compile(
    r"^# RESULT (PASS|FAIL) (test=\w+ seed=\d+(?: part=\d+)?) checks=(\d+) errors=(\d+)$", re.M
)
FAILURE = re.compile(
    r"^# MISMATCH (test=\w+ seed=\d+(?: part=\d+)?) seq=(\d+) rule=([A-Z_]+) t=(\d+) ns "
    r"case=(.+) expected=([0-9a-fA-FxXzZ]{8}) actual=([0-9a-fA-FxXzZ]{8})$",
    re.M,
)
WRAP = re.compile(r"WRAP apb=(\d+)/(\d+) rx=(\d+)/(\d+) tx=(\d+)/(\d+) assertion_errors=(\d+)")


@dataclass(frozen=True)
class Run:
    verdict: str
    checks: int
    errors: int
    apb: int
    rx: int
    tx: int
    assertion_errors: int


def read_run(path: Path, test: str, seed: int = 1) -> tuple[str, Run]:
    """Reject incomplete runs before classifying any DUT mismatch."""
    content = path.read_text(encoding="utf-8", errors="replace")
    results = RESULT.findall(content)
    wraps = WRAP.findall(content)
    if len(results) != 1 or len(wraps) != 1 or "watchdog timeout" in content or "Fatal:" in content:
        raise ValueError(f"{path}: missing, duplicate or aborted result")
    verdict, run_id, checks, errors = results[0]
    expected = f"test={test} seed={seed}"
    if path.parent == DEEP_LOGS:
        expected += f" part={int(path.stem.removeprefix(test + '_'))}"
    if run_id != expected or content.count(f"# BEGIN {expected} time_unit=ns values=hex") != 1:
        raise ValueError(f"{path}: expected {expected}, found {run_id}")
    previous = count = 0
    for match in FAILURE.finditer(content):
        seq = int(match[2])
        if match[1] != run_id or not previous < seq <= int(checks):
            raise ValueError(f"{path}: invalid test ID or sequence at {match[0]}")
        previous = seq
        count += 1
    counts = tuple(map(int, wraps[0]))
    if any(counts[i] != counts[i + 1] for i in (0, 2, 4)):
        raise ValueError(f"{path}: transaction counts disagree {counts}")
    complete = count == int(errors) == content.count("MISMATCH ")
    if not complete or (verdict == "PASS") != (count == 0):
        raise ValueError(f"{path}: inconsistent verdict or mismatch count")
    return content, Run(verdict, int(checks), int(errors), *counts[::2])


def frame_bits(fmt: int) -> int:
    """Start, data, optional parity, and stop bits for format index 0..23."""
    return 1 + 5 + fmt % 4 + (fmt >= 8) + 1 + (fmt // 4) % 2


def early_finish(line: str, fmt: int, baud: int) -> bool:
    """Recognize only the measured two-stop timing signature of U03."""
    if baud not in BIT_CLOCKS or not 0 <= fmt < 24 or not (fmt // 4) % 2:
        return False
    bit = BIT_CLOCKS[baud] * 40
    offset = re.search(r"TX completion offset (-?\d+) ns", line)
    duration = re.search(r"TX mean frame duration=(\d+)ns", line)
    if offset:
        return int(offset[1]) == 40 - bit
    return bool(duration and int(duration[1]) == (frame_bits(fmt) - 1) * bit + 40)
