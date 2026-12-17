"""Audit independent edge cases, the public APB/UART signals and SVA reports."""

import re
from bisect import bisect_right
from collections import Counter
from itertools import pairwise, product

from audit_common import BIT_CLOCKS, MANDATORY_BAUD, ROOT, frame_bits, read_run
from summary import classify
from uart_vcd import Wave, accesses

BASE = ROOT / "logs" / "edges"
CLOCK = 40_000  # ps
OFFSETS = (-81, -41, -1, 1, 41, 81)
DIVIDERS = (1, 2, 3, 4094, 4095)
LABELS = (
    "Tắt parity",
    "APB tại A+3",
    "Reset giữa giao dịch",
    "Hai stop thấp",
    "Tràn liên tiếp",
    "Đổi nguồn IRQ",
    "Đổi baud",
    "Bộ chia mở rộng",
    "Cạnh CTS",
    "Nhiễu trước start",
    "Chuỗi dài",
    "Reset liên tiếp",
    "Ghi RFU khi bận",
    "IRQ và RTS từng clock",
    "Đọc khi RX đang bận",
    "Nhiễu sát 0,4 bit",
    "Giữ byte qua đổi CFG",
    "Khóa ghi khi hai chiều bận",
    "Hai khung đổi tốc độ",
    "Giữ RX thấp liên tục",
)


def coordinates():
    """Define expected dimensions independently from simulator output."""
    yield product(range(8), range(7), range(2))
    yield product(range(8), range(-1, 16), [0])
    yield product(range(4), range(2), [0])
    yield product([f for f in range(24) if f & 4], range(7), [0])
    yield product(range(4), range(4), range(3, 6))
    yield product(range(2), range(-1, 2), [0])
    yield ((a, b, 0) for a, b in product(range(7), repeat=2) if a != b)
    yield [*product(DIVIDERS, range(16), [0]), (1, 0, 1), (4095, 15, 1)]
    yield product(OFFSETS, [0], [0])
    yield product(range(7), [10, 25, 39], range(2, 5))
    yield product(range(2), range(1000), [0])
    yield product(range(3, 7), range(2), [0])
    yield product(range(16), [0], [0])
    yield product(range(8), range(4), [0])
    yield (
        (f, s, k)
        for f in range(24)
        for s in range(6 + f % 4)
        for k in range(0, 4, 2 if f < 8 else 1)
    )
    yield product(range(7), range(40), range(8))
    yield (
        (f, j, k) for f, j in product(range(24), repeat=2) for k in range(0, 4, 2 if f < 8 else 1)
    )
    yield product(range(16), range(8), range(4))
    yield product(range(24), range(7), range(4))
    yield product(range(24), range(7), range(2))


def edges(w, pin, level):
    return [t for t, v in w.events[pin] if t and v == level]


def check_pins(w, bus):
    # Measure every transition from a settled mask up to eight cycles after
    # read-to-clear. This detects extra edges even between posedge samples.
    reads = [t for t, addr, wr, _, _ in bus if addr == 4 and not wr]
    assert len(reads) == 32
    for i, at in enumerate(reads):
        mask, faults = divmod(i, 4)
        idle = mask & 1
        full = bool(idle or mask & 2 or (mask & 4 and faults))
        start = at - 100_000_000
        end = at + 8 * CLOCK
        rts = [(t, v) for t, v in w.events["rts_n"] if start <= t <= end]
        assert len(rts) == 2 and rts[0][1] == "1" and rts[1] == (at, "0"), (i, rts)
        irq = [(t, v) for t, v in w.events["irq"] if start <= t <= end]
        assert w.sample("irq", start) == idle and w.sample("irq", end) == idle
        if idle == full:
            assert not irq, (i, irq)
        else:
            assert len(irq) == 2 and [v for _, v in irq] == ["1", "0"], (i, irq)
            assert rts[0][0] <= irq[0][0] <= rts[0][0] + 2 * CLOCK, (i, irq)
            assert at <= irq[1][0] <= at + 2 * CLOCK, (i, irq)


def audit_wave(group, log, run, keys):
    path = BASE / f"g{group:02}.vcd"
    assert path.stat().st_size > 0
    w = Wave(path)
    bus = list(accesses(w))
    assert len(bus) == run.apb, (group, len(bus), run.apb)
    starts = [
        t
        for t, a, wr, s, d in bus
        if a == 12 and wr and s & 1 and d & 1 and not (s & 2 and d & 256)
    ]
    if group == 1:
        cfg = 0
        seen = []
        for t, a, wr, s, d in bus:
            if wr and a == 8 and s & 1:
                cfg = d & 127
            if t in starts:
                seen.append(cfg)
        assert seen == [f | polarity << 4 for f, _, polarity in keys]
    if group == 2:
        actual = []
        for (t, a, wr, s, d), (t2, addr, write, strobe, _) in pairwise(bus):
            if wr and a == 12 and s & 2 and d & 256 and t2 - t == 3 * CLOCK:
                actual.append((addr // 4, strobe if write else -1, 0))
        assert actual == keys
    if group == 3:
        phases = [w.sample("penable", t) for t in edges(w, "presetn", "0") if w.sample("psel", t)]
        assert phases == [0, 1] * 4
    if group == 4:
        setups = [t for t, a, wr, _, _ in bus if a == 24 and wr]
        falling = iter(edges(w, "rx", "0"))
        for t, (fmt, b, _) in zip(setups[1::2], keys, strict=True):
            start = next(x for x in falling if x > t)
            bit = 1e12 / MANDATORY_BAUD[b]
            for k in (1.5, 0.5):
                assert w.sample("rx", start + round(bit * (frame_bits(fmt) - k))) == 0
    if group == 5:
        assert run.rx == sum(n + 1 for _, _, n in keys)
        values = [w.bus("prdata", 32, t - 1) for t, a, wr, _, _ in bus if a == 4 and not wr]
        assert values == [0x96, 0x65] * len(keys)
    if group == 6:
        samples = re.findall(
            r"HANDOFF dir=(\d+) k=(-?\d+) anchor=(\d+) access=(\d+) low_cycles=(\d+)", log
        )
        assert len(samples) == 6
        for entry, key in zip(samples, keys, strict=True):
            direction, k, anchor, access, low = map(int, entry)
            assert (direction, k, 0) == key and access - anchor == 40 * k
            assert any(
                t == access * 1000 and (a, wr) == ((4, 0) if direction else (12, 1))
                for t, a, wr, _, _ in bus
            )
            assert (
                sum(1 - w.sample("irq", anchor * 1000 + j * CLOCK + 1000) for j in range(-4, 7))
                == low
            )
    if group == 7:
        codes = (0x128B, 0x8145, 0xC0A2, 0x6051, 0xB028, 0x201B, 0x900D)
        programmed = [d for _, a, wr, _, d in bus if a == 20 and wr]
        assert programmed == [codes[i] for a, b, _ in keys for i in (a, b)]
        assert len(starts) == 84
    if group == 8:
        recorded = re.findall(r"DIV code=([0-9a-f]+) start=(\d+) width=(\d+) edges=(\d+)", log)
        for row, (integer, frac, _) in zip(recorded, keys, strict=True):
            code, t, width, n = row
            assert int(code, 16) == integer + (frac << 12)
            assert int(width) == (16 * integer + frac) * 40
            assert (int(t) * 1000, "0") in w.events["tx"]
            assert int(n) == 7
            origin = int(t) * 1000
            bit_ps = int(width) * 1000
            data_edges = [
                at - origin
                for at, _ in w.events["tx"]
                if 1.5 * bit_ps <= at - origin < 8.5 * bit_ps
            ]
            assert len(data_edges) == 7
            assert all(abs(b - a - bit_ps) <= CLOCK for a, b in pairwise(data_edges))
    if group == 9:
        permits = edges(w, "cts_n", "0")
        assert [t - a for t, a in zip(permits, starts, strict=True)] == [
            off * 1000 for off in OFFSETS
        ]
    if group == 10:
        # A short pulse, then the four falling edges of an 8N1 0x69 frame.
        falling = edges(w, "rx", "0")
        rising = edges(w, "rx", "1")
        assert len(falling) == len(rising) == 5 * len(keys)
        for j, (b, length, gap) in enumerate(keys):
            width = BIT_CLOCKS[MANDATORY_BAUD[b]] * 40
            start, stop = falling[5 * j], rising[5 * j]
            assert stop - start == width * length // 100 * 1000
            assert falling[5 * j + 1] - stop == width * gap // 4 * 1000
    if group == 11:
        assert len(starts) == 1000
        first = edges(w, "rx", "0")[0]
        period = round(1e12 / 115200)
        falling = set(edges(w, "rx", "0"))
        assert all(first + 10 * i * period in falling for i in range(1000))
    if group == 12:
        resets = [t for t, a, wr, s, d in bus if wr and a == 12 and s & 2 and d & 256]
        assert [b - a for a, b in zip(resets[::2], resets[1::2], strict=True)] == [
            k * CLOCK for k, _, _ in keys
        ]
    if group == 13:
        live = [
            (a, s, w.sample("pslverr", t - 1)) for t, a, wr, s, d in bus if wr and d >> 16 == 65535
        ]
        expected = [
            (a, s, bool(s & mask))
            for s in range(16)
            for a, mask in ((8, 1), (20, 3), (12, 0), (24, 0))
        ]
        assert live == expected
    if group == 14:
        check_pins(w, bus)
    if group >= 15:
        check_cross(group, w, bus, keys)


def check_cross(group, w, bus, keys):
    if group == 15:
        rx_reads = [(i, t) for i, (t, a, wr, _, _) in enumerate(bus) if not wr and a == 4]
        assert len(rx_reads) == 2 * len(keys), group
        for idx, key in enumerate(keys):
            f, _, _ = key
            m = (1 << (5 + f % 4)) - 1
            (i0, t0), (_, t1) = rx_reads[2 * idx], rx_reads[2 * idx + 1]
            assert w.bus("prdata", 32, t0 - 1) == (0x96 & m), key
            assert w.bus("prdata", 32, t1 - 1) == (0x65 & m), key
            assert i0 > 0 and bus[i0 - 1][1] == 16 and not bus[i0 - 1][2], key
            assert (w.bus("prdata", 32, bus[i0 - 1][0] - 1) & 0x88) == 0x88, key
    elif group == 16:
        baud_writes = [t for t, a, wr, _, _ in bus if wr and a == 20]
        assert len(baud_writes) == 7 and len(keys) == 2240, group
        rx_f, rx_r, rts_r = edges(w, "rx", "0"), edges(w, "rx", "1"), edges(w, "rts_n", "1")
        for b in range(7):
            i0 = bisect_right(rx_f, baud_writes[b])
            i1 = bisect_right(rx_f, baud_writes[b + 1]) if b < 6 else len(rx_f)
            assert i1 - i0 > 320, b
            baud = MANDATORY_BAUD[b]
            # Largest integer ns strictly below both 0.4-bit limits.
            below_programmed = (2 * CLOCK * BIT_CLOCKS[baud] - 1) // 5000
            base = min(399_999_999 // baud, below_programmed)
            for j in range(320):
                key = keys[b * 320 + j]
                _, phase, k = key
                ft = rx_f[i0 + j]
                rt = rx_r[bisect_right(rx_r, ft)]
                assert rt - ft == (base - k) * 1000 and ft % CLOCK == phase * 1000 + 250, key
            r0 = bisect_right(rts_r, baud_writes[b])
            r1 = bisect_right(rts_r, baud_writes[b + 1]) if b < 6 else len(rts_r)
            assert r1 - r0 == 1 and rts_r[r0] > rx_f[i0 + 320], b
    elif group == 17:
        cfg_writes = [d for _, a, wr, _, d in bus if wr and a == 8]
        rx_reads = [w.bus("prdata", 32, t - 1) for t, a, wr, _, _ in bus if not wr and a == 4]
        assert len(cfg_writes) == 2 * len(keys) and len(rx_reads) == 2 * len(keys), group

        def cfg(x):
            return (x % 8) | (24 if x >= 16 else 8 if x >= 8 else 0)

        for i, key in enumerate(keys):
            f, j, _ = key
            assert cfg_writes[2 * i] == cfg(f) and cfg_writes[2 * i + 1] == cfg(j), key
            mf, mj = (1 << (5 + f % 4)) - 1, (1 << (5 + j % 4)) - 1
            assert rx_reads[2 * i] == (0xFD & mf) and rx_reads[2 * i + 1] == (0xDA & mj), key
    elif group == 18:
        writes = [(t, a, s, d) for t, a, wr, s, d in bus if wr]
        starts = [i for i, (_, a, _, d) in enumerate(writes) if a == 0 and d == 0x35]
        assert len(starts) == len(keys) and not edges(w, "tx", "0"), group
        for idx, key in enumerate(keys):
            lanes, mask, _ = key
            seq = writes[starts[idx] : starts[idx] + 5]
            assert [(a, d) for _, a, _, d in seq] == [
                (0, 0x35),
                (12, 1),
                (8, 127),
                (20, 0),
                (24, 7 - mask),
            ], key
            for j, (t, _, s, _) in enumerate(seq):
                err = (lanes & 1) if j < 3 else (lanes & 3) if j == 3 else 0
                assert (
                    s == lanes
                    and w.sample("cts_n", t - 1) == 1
                    and bool(w.sample("pslverr", t - 1)) == bool(err)
                ), key
    elif group == 19:
        ier = [t for t, a, wr, _, _ in bus if wr and a == 24]
        assert len(ier) == 2 * len(keys), group
        rx_f = edges(w, "rx", "0")
        for idx, key in enumerate(keys):
            f, b, k = key
            t0 = rx_f[bisect_right(rx_f, ier[2 * idx + 1])]
            baud = MANDATORY_BAUD[b]
            t1 = t0 + frame_bits(f) * round(1e12 / (baud * (1.02 if k & 1 else 0.98)))
            j = bisect_right(rx_f, t1) - 1
            assert j >= 0 and rx_f[j] == t1, key
            bt2 = round(1e12 / (baud * (1.02 if k & 2 else 0.98)))
            assert w.sample("rx", t1 + (frame_bits(f) - 1) * bt2 + bt2 // 2) == 0, key
    elif group == 20:
        ier = [t for t, a, wr, _, _ in bus if wr and a == 24]
        rx_reads = [t for t, a, wr, _, _ in bus if not wr and a == 4]
        assert len(ier) == 2 * len(keys) and len(rx_reads) == 2 * len(keys), group
        rx_f, rx_r = edges(w, "rx", "0"), edges(w, "rx", "1")
        for idx, key in enumerate(keys):
            f, b, k = key
            ft = rx_f[bisect_right(rx_f, ier[2 * idx + 1])]
            rt = rx_r[bisect_right(rx_r, ft)]
            assert rt - ft == 3 * frame_bits(f) * BIT_CLOCKS[MANDATORY_BAUD[b]] * CLOCK, key
            t_rd = rx_reads[2 * idx]
            assert ft < t_rd < rt if k == 1 else t_rd > rt, key
    else:
        raise ValueError(group)


def main(record=None):
    total = Counter()
    review = []
    rows = [
        "# Kết quả G01–G20",
        "",
        "Mỗi nhóm chạy riêng với seed 1. Cột điểm đếm các tổ hợp đã đối chiếu với [danh sách dự kiến](../../tools/edge_audit.py). Các cột U01–U03 đếm phép so sánh sai. Kết luận giữ nguyên theo scoreboard.",
        "",
        "| Nhóm | Sóng | Kết quả | Điểm | APB | RX | TX | Phép kiểm | Sai | U01 | U02 | U03 | Khác |",
        "|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    cols = ("points", "apb", "rx", "tx", "checks", "errors", "U01", "U02", "U03", "?")
    for i, (title, expected) in enumerate(zip(LABELS, coordinates(), strict=True), 1):
        name = f"g{i:02}"
        log, run = read_run(BASE / f"{name}.log", name)
        assert run.assertion_errors == 0, name
        keys = [
            tuple(map(int, m))
            for m in re.findall(rf"^# POINT {name} (-?\d+) (-?\d+) (-?\d+)$", log, re.M)
        ]
        assert keys == list(expected) and len(keys) == len(set(keys)), (name, len(keys))
        audit_wave(i, log, run, keys)
        stats = Counter(
            points=len(keys),
            apb=run.apb,
            rx=run.rx,
            tx=run.tx,
            checks=run.checks,
            errors=run.errors,
        )
        for lineno, line in enumerate(log.splitlines(), 1):
            if "MISMATCH " not in line:
                continue
            label = classify(line)
            stats[label] += 1
            if record:
                record(BASE / f"{name}.log", lineno, line, label)
            if label == "?":
                review.append(f"{name} {line}")
        assert sum(stats[k] for k in cols[-4:]) == run.errors
        total.update(stats)
        total[run.verdict] += 1
        rows.append(
            f"| [{name.upper()} · {title}]({name}.log) | [VCD]({name}.vcd) | {run.verdict} | "
            + " | ".join(str(stats[k]) for k in cols)
            + " |"
        )
        print(rows[-1])
    rows.append(
        f"| **Tổng** | | {total['FAIL']} FAIL | " + " | ".join(str(total[k]) for k in cols) + " |"
    )
    print(rows[-1])
    directive = (ROOT / "coverage/edges.txt").read_text()
    assertions = (ROOT / "coverage/edges_assertions.txt").read_text()
    assert re.search(rf"TOTAL DIRECTIVE COVERAGE: 100.00%\s+COVERS: {len(LABELS)}\b", directive)
    assert re.search(r"Assertions\s+7\s+7\s+0\s+100.00%", assertions)
    rows += [
        "",
        f"[{len(LABELS)} cover property](../../coverage/edges.txt) và [7 assertion](../../coverage/edges_assertions.txt) được đo riêng với bộ chính. [Các sai khác cần xem lại](review.txt).",
        "",
        "RX và TX đếm khung đi qua driver RX và monitor TX. G08 đo cạnh dữ liệu trực tiếp trên TX. G03 hủy giao dịch bằng reset trước sườn chốt, nên không tính các giao dịch dở vào cột APB.",
        "",
        "G02 đặt SETUP tại A+2 và ACCESS tại A+3. G06 lấy mốc nhận từ RTS đã hiệu chuẩn và mốc phát từ cuối stop dự kiến. G08 nằm ngoài bảng tốc độ bắt buộc.",
    ]
    (BASE / "review.txt").write_text(
        "\n".join(review or ["Không có sai khác chưa phân loại."]) + "\n", encoding="utf-8"
    )
    (BASE / "summary.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
    if review:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
