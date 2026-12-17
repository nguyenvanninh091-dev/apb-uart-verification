"""Check each sweep coordinate, scoreboard verdict and known failure signature."""

import re
import sys
from collections import Counter

from audit_common import BIT_CLOCKS, MANDATORY_BAUD, early_finish, frame_bits, read_run
from audit_common import DEEP_LOGS as base
from restart_evidence import audit_restart
from route_evidence import audit_route

parts = {
    "payload": 48,
    "skew": 72,
    "cts": 24,
    "resetpos": 48,
    "flags": 24,
    "monte": 12,
    "isolate": 16,
    "readback": 9,
    "restart": 1,
}


def space(group):
    if group == "readback":
        return {(0, i, v) for i, v in enumerate([0, 73, 73, 55, 55])} | {
            (1, r, t) for r in range(256) for t in range(256)
        }
    if group == "isolate":
        return {(s, v, v if s & 1 else v ^ 255) for s in range(16) for v in range(256)}
    if group == "monte":
        return {(s, i) for s in range(1000, 1096) for i in range(64)}
    if group in ("cts", "resetpos"):
        return {
            (f, b, k)
            for f in range(24)
            for b in ((6,) if group == "cts" else (0, 1))
            for k in range(BIT_CLOCKS[115200] * frame_bits(f))
        }
    last = {
        "restart": range(1),
        "payload": range(256),
        "skew": range(-200, 201),
        "flags": range(16),
    }[group]
    return {(f, b, k) for f in range(24) for b in range(7) for k in last}


def classify(line, measurements):
    m = re.search(r" f=(\d+) baud=(\d+) ", line)
    xy = re.search(r"expected=([0-9a-f]{8}) actual=([0-9a-f]{8})", line)
    if not m or not xy:
        return "other"
    f, baud = map(int, m.groups())
    expected, actual = (int(v, 16) for v in xy.groups())
    if "prdata addr=00 " in line and expected != actual:
        mv = re.search(r"case=isolate f=19 baud=115200 mask=([0-9a-f]) v=([0-9a-f]{2}) ", line)
        pair = re.search(r"case=readback f=3 baud=115200 tx=([0-9a-f]{2}) rx=([0-9a-f]{2}) ", line)
        if mv:
            mask, v = (int(x, 16) for x in mv.groups())
            if expected == (v if mask & 1 else v ^ 255) and actual == ((v + 73) & 255):
                return "U01"
        if pair and (expected, actual) == tuple(int(x, 16) for x in pair.groups()):
            return "U01"
    if "rule=TX_DATA " in line and expected ^ actual == (1 << (5 + f % 4)) - 1:
        return "U02"
    if (f // 4) % 2 and (expected, actual) == (1, 0):
        early = re.search(r"case=restart .*second start offset (-?\d+) ns", line)
        if early and baud in BIT_CLOCKS:
            bit = BIT_CLOCKS[baud] * 40
            first, irq, _, span, delta = measurements[f, bit]
            if irq - first == span - bit + 40 and -bit < int(early[1]) == delta < 0:
                return "U03"
        if early_finish(line, f, baud):
            return "U03"
    return "other"


def audit(group, record=None):
    wanted = space(group)
    seen = set()
    stats = Counter()
    unexpected = []
    lags = Counter()
    measurements = audit_restart(base) if group == "restart" else {}
    for part in range(parts[group]):
        path = base / f"{group}_{part}.log"
        content, run = read_run(path, group)
        # Each point in these sweeps sends exactly one complete frame via UartDriver.
        one_rx_per_point = group in {"payload", "skew", "flags", "monte", "isolate"}
        if one_rx_per_point and run.rx != content.count(f"POINT {group} "):
            raise ValueError(f"{path}: RX frame count disagrees with sweep points")
        stats["sva"] += run.assertion_errors
        timing = None
        bad = 0
        matrix_errors = Counter()
        recorded_errors = Counter()
        for lineno, line in enumerate(content.splitlines(), 1):
            if "POINT " in line:
                label, a, b, c, *extra = line.split("POINT ", 1)[1].split()
                assert label == group, line
                key = (int(a), int(b), int(c))
                if group == "restart":
                    assert (
                        timing == measurements[key[0], BIT_CLOCKS[MANDATORY_BAUD[key[1]]] * 40]
                    ), line
                    timing = None
                if group == "readback" and part:
                    assert key[0] == 1 and key[1] // 32 == part - 1 and len(extra) == 1, line
                    got = extra[0]
                    stats["matches_rx"] += got == f"{key[1]:08x}"
                    if got != f"{key[2]:08x}":
                        matrix_errors[key[1], key[2], got] += 1
                else:
                    assert not extra, line
                if group == "monte":
                    assert 0 <= key[2] < 24
                    key = key[:2]
                assert key in wanted and key not in seen, (path, key)
                seen.add(key)
            if "RESTART first_ns=" in line:
                assert timing is None, path
                timing = tuple(map(int, re.findall(r"=(-?\d+)", line)))
            if "TIMING phase" in line:
                lags[int(line.split("irq_lag_ns=")[1])] += 1
            if "MISMATCH " in line:
                bad += 1
                if group == "readback" and part and "addr=00 matrix" in line:
                    pair = re.search(r"tx=(\w+) rx=(\w+) .*expected=(\w+) actual=(\w+)", line)
                    assert pair and int(pair[1], 16) == int(pair[3], 16), line
                    recorded_errors[int(pair[2], 16), int(pair[1], 16), pair[4]] += 1
                label = classify(line, measurements)
                stats[label] += 1
                if record:
                    record(path, lineno, line, label)
                if label == "other":
                    unexpected.append(f"{path.name}:{lineno} {line}")
        assert matrix_errors == recorded_errors, path
        assert timing is None and bad == run.errors, path
        stats["checks"] += run.checks
        stats["errors"] += bad
    assert seen == wanted, (group, "missing coordinates", len(wanted - seen))
    if group == "flags":
        assert sum(lags.values()) == len(seen)
        print("RX IRQ lag from RTS in ns", dict(lags))
    if group == "readback":
        audit_route(base)
        print("TXDATA reads matching RX byte", stats["matches_rx"], "/ 65536")
    stats["points"] = len(seen)
    return stats, unexpected


def main(record=None) -> None:
    groups = sys.argv[1:] or list(parts)
    total = Counter()
    details = []
    rows = [
        "# Kết quả kiểm tra bổ sung",
        "",
        "Mỗi điểm là một tổ hợp kích thích duy nhất. Số lần sai được tính theo từng phép so sánh. Một khung có thể sai ở nhiều phép đo.",
        "",
        "| Nhóm | Tổ hợp | Phép kiểm | Sai | U01 | U02 | U03 | Khác | Vi phạm assertion |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]

    def row(label, s):
        return (
            "| "
            + label
            + " | "
            + " | ".join(
                str(s[k])
                for k in ["points", "checks", "errors", "U01", "U02", "U03", "other", "sva"]
            )
            + " |"
        )

    for group in groups:
        stats, other = audit(group, record)
        details += other
        total.update(stats)
        rows.append(row(f"[{group}]({group}_0.log)", stats))
        print(rows[-1])
    rows.append(row("**Tổng**", total))
    print(rows[-1])
    if details:
        print("\n".join(details[:8]))
    if not sys.argv[1:]:
        rows += [
            "",
            "Liên kết mỗi dòng mở phần 0. Các phần còn lại nằm cùng thư mục, có tên theo mẫu `nhóm_số.log`. [Cách chạy](../../README.md).",
            "",
            "Chỉ xếp U01 khi giá trị kỳ vọng đúng theo lệnh ghi và đọc TXDATA trả về byte RX đã kích thích thay vì byte TX. Chỉ xếp U02 nếu đúng toàn bộ N bit bị đảo. U03 yêu cầu hai stop và IRQ lên sớm đúng một bit trừ 40 ns. Với [restart](restart.md), kiểm thêm cạnh start kế tiếp rơi trong stop thứ hai trên VCD. Kiểm tra riêng các trường hợp còn lại.",
        ]
        rows += [
            "",
            f"Số lần đọc TXDATA trả byte RX trong ma trận readback là {total['matches_rx']}/65536. [Kiểm tra chéo bằng VCD](routing.md).",
        ]
        (base / "summary.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
        (base / "review.txt").write_text(
            "\n".join(details) if details else "Không có sai khác chưa phân loại.\n",
            encoding="utf-8",
        )
    if details or total["sva"]:
        sys.exit(1)


if __name__ == "__main__":
    main()
