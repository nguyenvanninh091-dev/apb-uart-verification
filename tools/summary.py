"""Audit each verdict and classify observed failures. Never change the simulator's verdict."""

import re
from collections import Counter

from audit_common import ROOT as root
from audit_common import early_finish, read_run

suite = re.search(r"^suite=\((.*)\)", (root / "run.sh").read_text(), re.M)[1].split()
cases = [(t, 1) for t in suite] + [(t, s) for s in (17, 4356) for t in ("random", "malformed")]


def classify(line):
    pair = re.search(r"expected=([0-9a-f]{8}) actual=([0-9a-f]{8})", line)
    if not pair:
        return "?"
    expected, actual = (int(v, 16) for v in pair.groups())
    if (
        "rule=TXDATA_READ " in line
        and "prdata addr=00 " in line
        and actual == 0
        and 0 < expected <= 255
    ):
        return "U01"
    fmt = re.search(r" f=(\d+) ", line)
    if "rule=TX_DATA " in line:
        width = re.search(r" bits=([5-8]) ", line)
        if not width:
            return "?"
        bits = int(width[1])
        if bits != (5 + int(fmt[1]) % 4 if fmt else 8):
            return "?"
        if expected ^ actual == (1 << bits) - 1:
            return "U02"
    f = int(fmt[1]) if fmt else (7 if "case=8N2 " in line else -1)
    if not (0 <= f < 24 and (f // 4) % 2):
        return "?"
    if ("rule=STOP_STAT " in line or "rule=STOP_IRQ " in line) and (expected, actual) == (0, 1):
        return "U03"
    rate = re.search(r" baud=(\d+) ", line)
    baud = int(rate[1]) if rate else 115200
    if (expected, actual) == (1, 0) and early_finish(line, f, baud):
        return "U03"
    return "?"


def main(record=None) -> None:
    rows = [
        "# Kết quả hồi quy",
        "",
        "Các cột U01–U03 đếm phép so sánh sai có cùng triệu chứng. Cột Khác giữ riêng mọi sai khác chưa phân loại.",
        "",
        "| Test | Seed | Kết quả | APB | RX | TX | Phép kiểm | Sai | U01 | U02 | U03 | Khác |",
        "|---|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    totals = [0] * 9
    failed = 0
    review = []
    for name, seed in cases:
        file = root / "logs" / f"{name}_s{seed}.log"
        log, run = read_run(file, name, seed)
        assert run.assertion_errors == 0, file
        failed += run.verdict == "FAIL"
        counts = Counter()
        for lineno, line in enumerate(log.splitlines(), 1):
            if not line.startswith("# MISMATCH "):
                continue
            label = classify(line)
            counts[label] += 1
            if label == "?":
                review.append(f"{file.name} {line}")
            if record:
                record(file, lineno, line, label)
        assert sum(counts.values()) == run.errors, file
        nums = [run.apb, run.rx, run.tx, run.checks, run.errors]
        nums += [counts[k] for k in ("U01", "U02", "U03", "?")]
        totals = [a + b for a, b in zip(totals, nums, strict=True)]
        rows.append(
            f"| [{name}]({file.name}) | {seed} | {run.verdict} | "
            + " | ".join(map(str, nums))
            + " |"
        )
    rows.append(f"| **Tổng** | | {failed} FAIL | " + " | ".join(map(str, totals)) + " |")
    rows += [
        "",
        "APB đếm giao dịch tại pha truy cập. RX đếm khung do driver gửi. TX đếm cửa sổ quan sát, gồm 96 cửa sổ phải giữ mức nghỉ ở boundaries. Xem TX_WINDOWS trong log để tách số khung có start. Xung nhiễu và khung bị reset giữa chừng được kiểm riêng.",
    ]
    (root / "logs" / "summary.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
    print(rows[-3])
    metrics = [
        "# Độ phủ hợp nhất",
        "",
        "Tỷ lệ được tính bằng tổng điểm đã đạt chia cho tổng điểm của các instance trong từng báo cáo Questa.",
        "Số liệu câu lệnh và nhánh chỉ đo mã testbench. Không có dữ liệu về độ phủ RTL của DUT.",
        "",
        "| Phạm vi | Đã đạt | Tổng | Tỷ lệ |",
        "|---|---:|---:|---:|",
    ]
    for label, filename, token in [
        ("Chức năng", "regression.txt", "Directives"),
        ("Assertion", "assertions.txt", "Assertions"),
        ("Câu lệnh testbench", "tb_code.txt", "Statements"),
        ("Nhánh testbench", "tb_code.txt", "Branches"),
    ]:
        report = (root / "coverage" / filename).read_text()
        pairs = re.findall(rf"^ +{token} +(\d+) +(\d+) +\d+ +[0-9.]+%", report, re.M)
        assert pairs, filename
        bins = sum(int(p[0]) for p in pairs)
        hits = sum(int(p[1]) for p in pairs)
        metrics.append(f"| [{label}]({filename}) | {hits} | {bins} | {100 * hits / bins:.2f}% |")
        print(metrics[-1])
    metrics.extend(
        [
            "",
            "Xem [các nhánh và câu lệnh chưa đạt](tb_missing.txt). Điểm phủ tình huống có thể đạt ngay cả khi phép so sánh sai.",
        ]
    )
    (root / "coverage" / "summary.md").write_text("\n".join(metrics) + "\n", encoding="utf-8")
    if review:
        print(*review[:10], sep="\n")
        raise SystemExit("Additional mismatches need review.")


if __name__ == "__main__":
    main()
