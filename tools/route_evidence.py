"""Decode RX and APB independently of the testbench log."""

from audit_common import DEEP_LOGS
from uart_vcd import Wave


def audit_route(folder):
    wave = Wave(folder / "readback_0.vcd")
    sample, bus = wave.sample, wave.bus
    bit = 10**12 / 115200
    frames = []
    end = 0
    for start, level in wave.events["rx"]:
        if level != "0" or start < end:
            continue
        assert sample("rx", start + bit / 2) == 0 and sample("rx", start + 9.5 * bit) == 1
        byte = sum(sample("rx", start + (1.5 + k) * bit) << k for k in range(8))
        end = start + 10 * bit
        frames.append((end, byte))
    assert [v for t, v in frames] == [0x49, 0x37], frames
    rows = [
        "# U01 · Đối chiếu trực tiếp trên 16 cổng",
        "",
        "Nguồn [readback_0.vcd](readback_0.vcd). Giải mã RX ở tâm bit 8N1, 115200 baud. "
        "Lấy mẫu APB trước sườn lên 1 ps, chỉ khi PSEL, PENABLE và PREADY cùng bằng 1. "
        "Mọi truy cập đều có PSLVERR bằng 0. Không có lệnh phát TX.",
        "",
        "| Sườn lên (ns) | Truy cập | Byte RX gần nhất | Dữ liệu APB | IRQ | RTS_n |",
        "|---:|---|---:|---:|---:|---:|",
    ]
    names = {0: "TXDATA", 4: "RXDATA", 16: "STAT"}
    writes, reads, control = [], [], []
    for edge, level in wave.events["pclk"]:
        t = edge - 1
        if level != "1" or not sample("psel", t) or not sample("penable", t):
            continue
        assert sample("pready", t) and not sample("pslverr", t)
        addr = bus("paddr", 12, t)
        wr = sample("pwrite", t)
        data = bus("pwdata" if wr else "prdata", 32, t)
        if wr:
            assert bus("pstrb", 4, t) == 15
            writes.append((addr, data))
        if addr not in names:
            continue
        last = next((v for done, v in reversed(frames) if done < t), None)
        rx = "—" if last is None else f"0x{last:02X}"
        irq, rts = sample("irq", t), sample("rts_n", t)
        if not wr and addr == 0:
            reads.append((data, last or 0))
        if not wr and addr == 16:
            control.append((data, irq, rts))
        if not wr and addr == 4:
            assert data == last
        op = "Ghi" if wr else "Đọc"
        rows.append(
            f"| {edge // 1000} | {op} {names[addr]} | {rx} | 0x{data:02X} | {irq} | {rts} |"
        )
    assert writes == [(24, 0), (8, 3), (20, 0x900D), (24, 2), (0, 0x96)], writes
    assert len(reads) == 5 and control == [(1, 0, 0), (3, 1, 1), (1, 0, 0), (3, 1, 1), (1, 0, 0)], (
        control
    )
    rows.extend(
        [
            "",
            f"Trong 5 lần đọc TXDATA, {sum(d == 0x96 for d, _ in reads)} lần trả đúng 0x96. "
            f"Có {sum(d == v for d, v in reads)} lần trùng byte RX gần nhất, tính 0 trước khung đầu. "
            "Sau khi đọc TXDATA, STAT vẫn giữ rx_done nếu còn byte chưa đọc. "
            "Sau khi đọc RXDATA, rx_done và IRQ hạ.",
            "",
        ]
    )
    (folder / "routing.md").write_text("\n".join(rows), encoding="utf-8")


if __name__ == "__main__":
    audit_route(DEEP_LOGS)
