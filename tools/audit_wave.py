"""Independent audit of the 24 x 256 sweep using only public signals in bytes_s1.vcd."""

from bisect import bisect_right
from collections import Counter

from audit_common import ROOT as root
from uart_vcd import Wave


def main() -> None:
    wave = root / "logs" / "bytes_s1.vcd"
    trace = Wave(wave)
    events, sample, bus = trace.events, trace.sample, trace.bus

    falls = [t for t, v in events["tx"] if v == "0"]
    rises = [t for t, v in events["irq"] if v == "1"]
    counts = Counter()
    seen = set()
    cfg = data = baud = None
    pending = False
    for time, valid in events["penable"]:
        if valid != "1":
            continue
        # Access starts at negedge, sample 1 ps before the rising edge.
        t = time + 19999
        assert sample("psel", t) and sample("pready", t) and not sample("pslverr", t)
        address = bus("paddr", 12, t)
        if sample("pwrite", t):
            value = bus("pwdata", 32, t)
            if address == 8:
                cfg = value
            elif address == 20:
                baud = value
            elif address == 0:
                data = value
            elif address == 12 and value & 1:
                assert not pending and baud == 0x900D
                pending = True
                assert (cfg, data) not in seen
                seen.add((cfg, data))
                width = 5 + (cfg & 3)
                mask = (1 << width) - 1
                stops = 1 + ((cfg >> 2) & 1)
                parity = (cfg >> 3) & 1
                period = 8680000  # 217 clocks at 40 ns, in ps
                start = falls[bisect_right(falls, t)]
                end = rises[bisect_right(rises, start)]
                assert start - t <= 2 * period
                actual = sum(
                    sample("tx", start + (3 + 2 * k) * period // 2) << k for k in range(width)
                )
                counts["inverted"] += (actual ^ (data & mask)) == mask
                delta = end - start - period * (1 + width + parity + stops)
                counts[f"stop{stops}"] += 1
                counts[f"on_time{stops}"] += 0 <= delta <= 160000
                counts[f"early{stops}"] += 0 <= delta + period <= 160000
        elif address == 4:
            assert pending
            pending = False
            # Use the known peer byte for the APB check. TX and RX starts need not align.
            counts["rx_ok"] += bus("prdata", 32, t) == ((255 - data) & mask)

    assert not pending and len(seen) == 24 * 256
    lines = [
        f"Source = {wave.name}, units = ps",
        f"Distinct CFG and TXDATA combinations = {len(seen)}",
        f"TX payload inverted = {counts['inverted']}",
        f"RXDATA matches peer stimulus = {counts['rx_ok']}",
    ]
    for stop in (1, 2):
        lines.append(
            f"{stop} stop bit(s), frames = {counts[f'stop{stop}']}, IRQ on time = {counts[f'on_time{stop}']}, IRQ one bit early = {counts[f'early{stop}']}"
        )
    report = "\n".join(lines) + "\n"
    (root / "logs" / "wave_audit.txt").write_text(report)
    print(report, end="")


if __name__ == "__main__":
    main()
