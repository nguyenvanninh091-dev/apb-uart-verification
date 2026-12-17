"""Independent log and public-port checks for the APB experiments."""

import re
from collections import Counter
from itertools import product

from audit_common import DEEP_LOGS as base
from audit_common import read_run

titles = [
    "Bus dùng chung",
    "Tác dụng phụ E1/E2",
    "Ghép BAUD",
    "Khóa khi phát",
    "Bảo toàn RX",
    "Biên E3/E4",
    "Đọc gần cuối RX",
    "Sau reset mềm",
    "Cặp lệnh liền nhau",
    "Thời điểm cập nhật",
]
addresses = [0, 4, 8, 12, 16, 20, 24, 44]


def points(i):
    if i == 0:
        return set(product(range(10), range(17))) | {(10, n) for n in range(32)}
    if i == 1:
        return {
            (a, o)
            for a in range(4096)
            for o in range(17)
            if a not in addresses[:7] or (a in (4, 16) and o > 0)
        }
    if i == 6:
        return set(product(range(16), [-5, -4, -3, -2, -1, 1, 2, 3, 4]))
    if i == 9:
        return {(n, k) for n in range(2) for k in range(16 if n == 0 else 8)}
    m, n = {2: (64, 64), 3: (16, 16), 4: (16, 4), 5: (123, 6), 7: (12, 16), 8: (136, 136)}[i]
    return set(product(range(m), range(n)))


def classify(i, line):
    if i == 8:
        m = re.search(
            r"pair x=(\d+) y=(\d+) prdata addr=00 access_ns=\d+ expected=(\w+) actual=00000000$",
            line,
        )
        if m:
            x, y = int(m[1]), int(m[2])
            expected = 0x69 if 1 <= x <= 16 and (x - 1) & 1 else 0x96
            if (x == 0 or y == 0) and m[3] == f"{expected:08x}":
                return "U01"
    if i in (0, 1, 3):
        signature = (
            "expected=000000a5 actual=0000005a" if i == 3 else "expected=00000093 actual=0000006c"
        )
        if "rule=TX_DATA " in line and line.endswith(signature):
            return "U02"
    return "other"


def transfers(path):
    # Questa expands vectors into single bits. Sample the bus at access +20 ns -1 ps.
    mask = {
        "psel": 1,
        "penable": 1,
        "pwrite": 1,
        "pstrb": 15,
        "paddr": 4095,
        "pwdata": 0xFFFFFFFF,
        "prdata": 0xFFFFFFFF,
        "pready": 1,
        "pslverr": 1,
    }
    ports, values, known = {}, dict.fromkeys(mask, 0), dict.fromkeys(mask, 0)
    due = None
    with path.open("rb") as stream:
        for line in stream:
            if line.startswith(b"$var"):
                _, _, width, key, name, *suffix = line.split()
                name = name.decode()
                if name in mask:
                    assert width == b"1"
                    bit = 1 << int(suffix[0][1:-1]) if suffix[0].startswith(b"[") else 1
                    ports[key] = name, bit
            elif line.startswith(b"#"):
                now = int(line[1:])
                if due is not None and now >= due:
                    for name in mask:
                        if name == "prdata" and (values["pwrite"] or not values["psel"]):
                            continue
                        assert known[name] == mask[name], (path, due, name)
                    assert values["pready"] == values["penable"] == 1
                    assert values["pwrite"] or not values["pstrb"]
                    yield due, values.copy()
                    due = None
            elif line[:1] in (b"0", b"1", b"x", b"z"):
                key = line[1:].strip()
                if key not in ports:
                    continue
                name, bit = ports[key]
                if line[0] in (48, 49):
                    known[name] |= bit
                    if line[0] == 49:
                        values[name] |= bit
                    else:
                        values[name] &= ~bit
                else:
                    known[name] &= ~bit
                if name == "penable" and line[0] == 49:
                    assert due is None
                    due = now + 20000
    assert due is None


def audit_wave(i, expected_count):
    seen = set()
    hits = Counter()
    selected = 0
    follow = []
    for t, v in transfers(base / f"apb_{i}.vcd"):
        a, w, s, e = (v[k] for k in ("paddr", "pwrite", "pstrb", "pslverr"))
        op = s + 1 if w else 0
        if not v["psel"]:
            assert i == 0 and not e
            seen.add((a, op))
            hits["foreign"] += 1
            continue
        selected += 1
        hits["error"] += e
        if i == 1:
            if follow:
                addr, data = follow.pop()
                assert (a, w, e, v["prdata"]) == (addr, 0, 0, data), (i, t, v)
            elif a not in addresses[:7] or (w and a in (4, 16)):
                assert e and (w or v["prdata"] == 0), (i, t, v)
                assert (a, op) not in seen
                seen.add((a, op))
                follow = [(24, 4), (20, 0x201B), (8, 0x1B), (16, 0xC7)]
        if i == 8:
            # Per pair: reset, CFG, IER, TXDATA, first, second, five readbacks.
            slot = (selected - 1) % 11
            if slot == 4:
                first = addresses.index(a) * 17 + op
                first_time = t
            if slot == 5:
                key = first, addresses.index(a) * 17 + op
                assert key not in seen and t - first_time == 80000
                seen.add(key)
            if slot in (4, 5) and a == 0 and not w:
                hits["tx_reads"] += 1
                hits["tx_zero"] += v["prdata"] == 0
    assert selected == expected_count and not follow, (i, selected, expected_count)
    if i == 0:
        assert (
            seen == set(product(addresses[:7] + [5, 32, 4092], range(17)))
            and hits["foreign"] == 170
        )
    if i in (1, 8):
        assert seen == points(i)
    return hits


def main(record=None) -> None:
    rows = [
        "# Kiểm tra bổ sung cho APB4",
        "",
        "Các lượt dùng seed 1. [SystemVerilog](../../tb/tests/apb_test.sv) · [Đối chiếu](../../tools/apb_audit.py)",
        "",
        "| Phần | Log | VCD | Kết quả | Tổ hợp | APB chọn UART | Phép kiểm | Sai | U01 | U02 | Khác |",
        "|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    total = Counter()
    review = []
    keys = ("points", "apb", "checks", "errors", "U01", "U02", "other")
    for i, title in enumerate(titles):
        name = f"apb_{i}"
        log, run = read_run(base / f"{name}.log", "apb")
        assert run.assertion_errors == 0, name
        stats = Counter(checks=run.checks, errors=run.errors, apb=run.apb)
        coords = []
        for ln, line in enumerate(log.splitlines(), 1):
            if "POINT apb " in line:
                p, x, y = map(int, line.split("POINT apb ")[1].split())
                assert p == i
                coords.append((x, y))
            if "MISMATCH " in line:
                bucket = classify(i, line)
                stats[bucket] += 1
                if record:
                    record(base / f"{name}.log", ln, line, bucket)
                if bucket == "other":
                    review.append(f"{name}:{ln} {line}")
        assert set(coords) == points(i) and len(set(coords)) == len(coords), name
        assert stats["errors"] == stats["U01"] + stats["U02"] + stats["other"], name
        stats["points"] = len(coords)
        hits = audit_wave(i, stats["apb"])
        stats.update(hits)
        total.update(stats)
        row = f"| {i} | [{title}]({name}.log) | [Sóng]({name}.vcd) | {run.verdict} | "
        rows.append(row + " | ".join(str(stats[k]) for k in keys) + " |")
        print(rows[-1], flush=True)
    rows.append("| | **Tổng** | | | " + " | ".join(str(total[k]) for k in keys) + " |")
    print(rows[-1])
    rows.extend(
        [
            "",
            "Đếm riêng các giao dịch có PSEL của UART bằng 1. Cả 10 VCD được lấy mẫu trước sườn chốt 1 ps. "
            f"Có {total['error']} phản hồi PSLVERR trong các giao dịch được chọn. Scoreboard so từng phản hồi với kỳ vọng.",
            "",
            f"- Phần 0 có thêm {total['foreign']} giao dịch trên bus không chọn UART. PSLVERR của UART giữ bằng 0.",
            "- Phần 1 đối chiếu trực tiếp 69.545 lần từ chối E1/E2. Sau mỗi lần, bốn lần đọc STAT, CFG, BAUD và IER lần lượt trả 0xC7, 0x1B, 0x201B và 0x04.",
            f"- Phần 8 ghi nhận đủ 18.496 cặp lệnh trên VCD. Hai sườn chốt cách nhau 80 ns trong mỗi cặp. Có {total['tx_zero']}/{total['tx_reads']} lần đọc TXDATA trả 0.",
            "",
            "U01 chỉ gồm đọc TXDATA sai sau reset khi chưa nhận byte. U02 chỉ gồm byte TX đảo đúng cả 8 bit. "
            "Giữ nguyên kết luận của Questa. [Các sai khác cần xem riêng](apb_review.txt).",
            "",
        ]
    )
    (base / "apb.md").write_text("\n".join(rows), encoding="utf-8")
    (base / "apb_review.txt").write_text(
        "\n".join(review) if review else "Không có sai khác chưa phân loại.\n", encoding="utf-8"
    )
    if review:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
