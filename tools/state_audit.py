"""Verify the seeded UART histories using scoreboard logs and public VCD signals."""

import re
import sys
from collections import Counter

from audit_common import (
    BIT_CLOCKS,
    MANDATORY_BAUD,
    ROOT,
    early_finish,
    frame_bits,
    read_run,
)
from uart_vcd import Wave, accesses

BASE = ROOT / "logs" / "state"
STATE_SCRIPT = ROOT / "scripts/state.sh"
SEEDS = [
    int(n) for n in re.search(r"^seeds=\(([^)]*)\)", STATE_SCRIPT.read_text(), re.M)[1].split()
]
BINS = (
    "Đọc TXDATA khác 0",
    "Ghi TXDATA từng phần",
    "TX vào trạng thái chờ CTS",
    "Nhả CTS cho byte đang chờ",
    "Start khi TX bị tắt",
    "TX và RX cùng hoạt động",
    "Khung tới khi RX bị tắt",
    "Nhận lỗi parity",
    "Nhận lỗi stop",
    "Overrun",
    "Đọc RXDATA xóa lỗi",
    "Ghi CFG khi còn byte RX",
    "Đổi IER khi còn byte RX",
    "E1",
    "E2",
    "E3",
    "E4 khi TX bận",
    "E4 khi RX bận",
    "E5",
    "Reset mềm khi chờ CTS",
    "Reset cứng khi còn byte RX",
    "Đọc RXDATA giữa khung",
    "Đổi IER giữa khung",
    "Reset hủy khung",
)
COLS = ("steps", "apb", "rx", "tx", "checks", "errors", "U01", "U02", "U03", "other")


def fields(line):
    return dict(re.findall(r"(\w+)=([^\s]+)", line))


def trace(log):
    for lineno, line in enumerate(log.splitlines(), 1):
        if line.startswith(("# STEP ", "# STATE ", "# BUS ", "# PROBE ", "# MISMATCH ")):
            yield lineno, line


def check_command(w, cmd, expected):
    """Check command, timestamp and response one ps before the commit edge."""
    at, a, wr, strobe, data = cmd
    assert (at, a, wr, strobe, data) == (
        int(expected["at"]) * 1000,
        int(expected["addr"], 16),
        int(expected["wr"]),
        int(expected["lanes"], 16),
        int(expected["data"], 16),
    ), (cmd, expected)
    assert w.sample("pready", at - 1) == 1
    assert w.sample("pslverr", at - 1) == (int(expected["e"]) != 0), expected
    if wr:
        assert expected["prdata"] == "-"
        return None
    assert strobe == 0
    got = w.bus("prdata", 32, at - 1)
    assert got == int(expected["prdata"], 16)
    return got if got != int(expected["want"], 16) else None


def classify(line, w, reads, probes):
    """Require a physical signature in addition to the scoreboard message."""
    f = fields(line)
    expected, actual = (int(f[k], 16) for k in ("expected", "actual"))
    if "prdata addr=" in line:
        access = int(f["access_ns"])
        info, got = reads.pop(access)
        assert (int(info["want"], 16), got) == (expected, actual)
        if int(info["addr"], 16) == 0 and got == int(info["rx"], 16):
            return "U01"
        if (
            int(info["addr"], 16) == 16
            and access in probes
            and actual == (expected | 1)
            and int(f["f"]) & 4
        ):
            return "U03"
    if f["rule"] == "TX_DATA":
        fmt, baud = int(f["f"]), int(f["baud"])
        start = int(f["start_ns"]) * 1000
        width = BIT_CLOCKS[baud] * 40000
        bits = 5 + fmt % 4
        decoded = sum(
            w.sample("tx", start + width * (i + 1) + width // 2) << i for i in range(bits)
        )
        if decoded == actual and expected ^ actual == (1 << bits) - 1:
            return "U02"
    timing = f["rule"] in {"TX_DONE", "TX_BAUD"}
    if timing and (expected, actual) == (1, 0) and early_finish(line, int(f["f"]), int(f["baud"])):
        return "U03"
    return "other"


def pin_audit(wave, commands, seed):
    """Cross-check observable pin relationships, independent of inferred internal timing."""
    w, clock = wave, 40_000
    counts = Counter()
    errs, rst_ev = [], w.events["presetn"]
    rst_rise = {t for t, lv in rst_ev if lv == "1" and t > 0}
    t0 = min(rst_rise)
    for sig in ("irq", "rts_n"):
        prev_t = None
        for t, _ in w.events[sig]:
            if t <= t0 or w.sample("presetn", t) == 0 or t in rst_rise:
                continue
            if t % clock != clock // 2 or t == prev_t:
                counts["offclock"] += 1
                errs.append(
                    (seed, t, f"{sig}_offclock" if t % clock != clock // 2 else f"{sig}_multi_edge")
                )
            prev_t = t
            counts["pin_edges"] += 1
    for i, (t, a, wr, s, d) in enumerate(commands):
        if w.sample("pslverr", t - 1):
            continue
        if not wr and a == 16:
            counts["stat_samples"] += 1
            exp = int(bool(w.bus("prdata", 32, t - 1) & 0x22))
            got = w.sample("rts_n", t - 1)
            if got != exp:
                counts["rts_mismatch"] += 1
                errs.append((seed, t, f"rts_mismatch:{got}!={exp}"))
        elif not wr and a == 4:
            if w.sample("rts_n", t - 1) == 1 and w.sample("rts_n", t) == 0:
                counts["clear_at_access"] += 1
        elif wr and a == 24 and (s & 1) and i + 1 < len(commands):
            nt, na, nwr, _, _ = commands[i + 1]
            if nwr or na != 16 or not 3 * clock <= nt - t <= 6 * clock:
                continue
            if w.sample("pslverr", nt - 1) or any(t <= tr <= nt and lv == "0" for tr, lv in rst_ev):
                continue
            counts["ier_samples"] += 1
            st = w.bus("prdata", 32, nt - 1)
            exp = int(bool((d & st & 3) or ((d & 4) and (st & 0xC4))))
            got = w.sample("irq", nt - 1)
            if got != exp:
                counts["ier_suspect"] += 1
                errs.append((seed, nt, f"ier_suspect:{got}!={exp}"))
    return counts, errs


def audit(seed, steps, folder, hits, ops, review, *, record=None):
    path = folder / f"state_s{seed}.log"
    log, run = read_run(path, "state", seed)
    assert run.assertion_errors == 0
    wave = Wave(path.with_suffix(".vcd"))
    bus = list(accesses(wave))
    commands = iter(bus)
    probes = set()
    reads = {}
    stats = Counter(
        steps=steps, apb=run.apb, rx=run.rx, tx=run.tx, checks=run.checks, errors=run.errors
    )
    completed = 0
    current = None
    differences = []
    last_at = None
    command_count = 0
    history = []
    for lineno, line in trace(log):
        history.append(line)
        f = fields(line)
        if line.startswith("# MISMATCH "):
            differences.append((lineno, line))
            continue
        assert int(f["step"]) == completed, (path, line)
        if line.startswith("# STEP "):
            assert current is None and int(f["seed"]) == seed
            current = f
            fmt = int(f["f"])
            assert 0 <= fmt < 24 and int(f["baud"]) in MANDATORY_BAUD
            assert -2 <= int(f["skew"]) <= 2 and 0 <= int(f["stop"]) <= 1 + ((fmt // 4) % 2)
            assert not int(f["parity"]) or fmt >= 8
            ops[f["op"]] += 1
            in_step = 0
        elif line.startswith("# BUS "):
            assert current is not None
            cmd = next(commands)
            actual = check_command(wave, cmd, f)
            last_at = cmd[0]
            if actual is not None:
                reads[int(f["at"])] = (f, actual)
            command_count += 1
            in_step += 1
        elif line.startswith("# PROBE "):
            start, at = int(f["start"]), int(f["at"])
            width = BIT_CLOCKS[int(current["baud"])] * 40
            end = start + frame_bits(int(current["f"])) * width
            assert end - width < at < end and last_at == at * 1000
            assert wave.sample("tx", start * 1000 - 1) == 1 and wave.sample("tx", start * 1000) == 0
            probes.add(at)
        else:
            assert current is not None and in_step
            status, mask, bitmap = (int(f[k], 16) for k in ("stat", "ier", "hit"))
            irq = bool((mask & status & 3) or (mask & 4 and status & 0xC4))
            assert wave.sample("irq", last_at - 1) == irq
            assert wave.sample("rts_n", last_at - 1) == bool(status & 0x22)
            assert wave.sample("cts_n", last_at - 1) == 1 - int(f["cts"])
            assert not status & 8 and status >> 4 & 3 == int(f["cfg"], 16) >> 5 & 3
            hits.update(i for i in range(len(BINS)) if bitmap >> i & 1)
            completed += 1
            current = None
    assert current is None and completed == steps and command_count == run.apb, path
    assert next(commands, None) is None, path
    for lineno, line in differences:
        label = classify(line, wave, reads, probes)
        stats[label] += 1
        if record:
            record(path, lineno, line, label)
        if label == "other":
            review.append(f"{path.name}: {line}")
    assert not reads and len(differences) == run.errors, path
    stats["probes"] = len(probes)
    pin_stats, suspects = pin_audit(wave, bus, seed)
    stats.update(pin_stats)
    review.extend(f"{path.name} t_ps={t} {reason}" for _, t, reason in suspects)
    return stats, run.verdict, history


def main(record=None):
    hits, ops, total = Counter(), Counter(), Counter()
    review = []
    if len(sys.argv) > 1:
        seed, steps = map(int, sys.argv[1:])
        stats, verdict, lines = audit(seed, steps, BASE / "replay", hits, ops, review)
        print("Replay", seed, verdict, steps, "steps", stats["checks"], "checks")
        reference = BASE / f"state_s{seed}.log"
        if seed in SEEDS and reference.exists() and steps <= 512:
            original = [line for _, line in trace(reference.read_text())]
            assert original[: len(lines)] == lines, "Replay diverged from stored history"
            print("Matched the original stimulus, APB responses, errors and model states")
        if review:
            print(*review[:10], sep="\n")
            raise SystemExit(1)
        return

    rows = [
        "# Kiểm tra chuỗi giao dịch có trạng thái",
        "",
        "Mỗi seed chạy 512 bước. Thứ tự lệnh phụ thuộc trạng thái dự đoán. Cột TX đếm khung quan sát trọn vẹn, RX đếm khung đối tác phát trọn vẹn, kể cả khi bộ thu bị tắt. Các lượt reset giữa khung được đếm riêng trong bảng điểm phủ.",
        "",
        "| Seed | VCD | Kết quả | Bước | APB | RX | TX | Phép kiểm | Sai | U01 | U02 | U03 | Khác |",
        "|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    assert len(SEEDS) == len(set(SEEDS)) == 128
    for seed in SEEDS:
        stats, verdict, _ = audit(seed, 512, BASE, hits, ops, review, record=record)
        total.update(stats)
        total[verdict] += 1
        rows.append(
            f"| [{seed}](state_s{seed}.log) | [VCD](state_s{seed}.vcd) | {verdict} | "
            + " | ".join(str(stats[k]) for k in COLS)
            + " |"
        )
        print(rows[-1])
    rows.append(
        f"| **Tổng** | | {total['FAIL']} FAIL | " + " | ".join(str(total[k]) for k in COLS) + " |"
    )
    print(rows[-1])
    directives = (ROOT / "coverage/state.txt").read_text()
    prop = {
        int(i): int(count)
        for i, count in re.findall(
            r"gen_history\[(\d+)\]/exercised[^\n]*\n\s*(\d+)\s+Covered", directives
        )
    }
    assert prop == dict(hits) and len(hits) == len(BINS), (prop, hits)
    assert re.search(
        r"Assertions\s+7\s+7\s+0\s+100.00%", (ROOT / "coverage/state_assertions.txt").read_text()
    )
    rows += [
        "",
        f"Đã xác nhận {total['probes']} lần đọc STAT trong stop cuối bằng VCD. [Báo cáo SVA](../../coverage/state.txt) và [assertion](../../coverage/state_assertions.txt) được đo riêng. [Sai khác chưa phân loại](review.txt).",
        "",
        f"Đối chiếu trực tiếp trên VCD ở {total['stat_samples']} lần đọc STAT và {total['ier_samples']} lần đọc STAT ngay sau khi ghi IER từ 3 đến 6 clock. Có {total['clear_at_access']} cạnh xuống RTS_N đúng lúc chốt đọc RXDATA. Đã xét {total['pin_edges']} cạnh IRQ và RTS_N ngoài reset.",
        "",
        f"Cần xem lại {total['rts_mismatch']} mẫu RTS_N, {total['ier_suspect']} mẫu IRQ và {total['offclock']} cạnh ngoài sườn clock hoặc trùng thời điểm. Đây là kiểm tra chéo tín hiệu, không tự tính thêm lỗi DUT.",
        "",
        "## Số bước chạm từng điểm phủ",
        "",
        "| ID | Trạng thái hoặc sự kiện | Số bước |",
        "|---|---|---:|",
    ]
    rows.extend(f"| H{i:02} | {title} | {hits[i]} |" for i, title in enumerate(BINS))
    rows += ["", "## Phân bố thao tác", "", "| Thao tác | Số bước |", "|---|---:|"]
    rows.extend(f"| {name} | {n} |" for name, n in sorted(ops.items()))
    assert len(ops) == 14 and sum(ops.values()) == total["steps"]
    (BASE / "summary.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
    (BASE / "review.txt").write_text(
        "\n".join(review or ["Không có sai khác chưa phân loại."]) + "\n", encoding="utf-8"
    )
    if review:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
