"""Read the public APB and UART signals in a Questa VCD, in ps."""

from bisect import bisect_right
from collections import defaultdict


class Wave:
    def __init__(self, wave):
        ports = {}
        self.events = defaultdict(list)
        now = 0
        with wave.open() as stream:
            for raw in stream:
                s = raw.strip()
                if s.startswith("$var"):
                    _, _, size, key, name, *suffix = s.split()
                    if size == "1" and suffix[0].startswith("["):
                        name += suffix[0]
                    ports[key] = name
                elif s.startswith("#"):
                    now = int(s[1:])
                elif s and s[0] in "01xz" and s[1:] in ports:
                    self.events[ports[s[1:]]].append((now, s[0]))
                elif s.startswith("b"):
                    bits, key = s.split()
                    self.events[ports[key]].append((now, bits[1:]))

    def sample(self, name, at):
        seq = self.events[name]
        i = bisect_right(seq, (at, "~")) - 1
        assert i >= 0, (name, at)
        return int(seq[i][1], 2)

    def bus(self, name, width, at):
        if name in self.events:
            return self.sample(name, at)
        return sum(self.sample(f"{name}[{i}]", at) << i for i in range(width))


def accesses(w):
    for t, level in w.events["penable"]:
        if level != "1":
            continue
        at = t + 20_000  # APB access edge is half a 40 ns cycle after PENABLE
        sample = at - 1
        if w.sample("psel", sample) and w.sample("presetn", sample):
            yield (
                at,
                w.bus("paddr", 12, sample),
                w.sample("pwrite", sample),
                w.bus("pstrb", 4, sample),
                w.bus("pwdata", 32, sample),
            )
