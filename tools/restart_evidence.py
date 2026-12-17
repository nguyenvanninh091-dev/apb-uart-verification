"""Reconstruct start-to-start times from the public ports in restart_0.vcd."""

from bisect import bisect_right

from uart_vcd import Wave


def audit_restart(folder):
    wave = Wave(folder / "restart_0.vcd")
    bus, sample = wave.bus, wave.sample
    falls = [t for t, v in wave.events["tx"] if v == "0"]
    rises = [t for t, v in wave.events["irq"] if v == "1"]
    rows = [
        "# U03 · Hai lần phát liên tiếp",
        "",
        "Nguồn [restart_0.vcd](restart_0.vcd). Các mốc thời gian tính bằng ns. "
        "Lấy mẫu APB trước sườn chốt 1 ps. Cạnh xuống TX đầu tiên sau mỗi lệnh CTRL=1 là start. "
        "Cột cuối bằng start thứ hai trừ start thứ nhất rồi trừ thời lượng yêu cầu. Giá trị âm là phát sớm.",
        "",
        "| BAUD (hex) | Dạng | Start 1 | IRQ | Đọc STAT=01 | Ghi CTRL=01 | Start 2 | Yêu cầu | Chênh lệch |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    result = {}
    first = stat = cfg = code = None
    for access, level in wave.events["penable"]:
        if level != "1":
            continue
        t = access + 19999
        edge = (t + 1) // 1000
        assert sample("psel", t) and sample("pready", t) and not sample("pslverr", t)
        addr = bus("paddr", 12, t)
        if not sample("pwrite", t):
            assert addr == 16 and bus("prdata", 32, t) == 1
            stat = edge
            continue
        data = bus("pwdata", 32, t)
        if addr == 8:
            cfg = data
        elif addr == 20:
            code = data
        elif addr == 12:
            assert data == 1 and sample("tx", t) == 1
            start = falls[bisect_right(falls, t)] // 1000
            if first is None:
                first = start
                continue
            irq = rises[bisect_right(rises, first * 1000)] // 1000
            assert stat is not None and code is not None and cfg is not None
            assert first < irq <= stat < edge <= start
            bits = 5 + (cfg & 3)
            stops = 1 + ((cfg >> 2) & 1)
            parity = ("E" if cfg & 16 else "O") if cfg & 8 else "N"
            fmt = f"{bits}{parity}{stops}"
            bit = 40 * (16 * (code & 4095) + (code >> 12))
            span = (1 + bits + int(parity != "N") + stops) * bit
            delta = start - first - span
            rows.append(
                f"| {code:04X} | {fmt} | {first} | {irq} | {stat} | {edge} | {start} | {span} | {delta} |"
            )
            key = (cfg & 7) + 8 * "NOE".index(parity), bit
            assert key not in result
            result[key] = (first, irq, start, span, delta)
            first = None
    assert len(result) == 168 and first is None
    (folder / "restart.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
    return result
