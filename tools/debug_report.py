"""Index audited failures by issue, test, seed, shard and check. No DUT verdicts here."""

import re
import sys
from collections import Counter
from functools import cache

import apb_audit
import deep_audit
import edge_audit
import state_audit
import summary
from audit_common import FAILURE, ROOT

LOGS = ROOT / "logs"
TESTS = ROOT / "tb" / "tests"
ISSUES = {
    "U01": "Đọc TXDATA trả byte RX",
    "U02": "TX đảo các bit dữ liệu",
    "U03": "TX kết thúc sớm ở cấu hình hai stop",
}
RULES = {
    "U01": {"TXDATA_READ"},
    "U02": {"TX_DATA"},
    "U03": {"TX_RESTART", "TX_DONE", "TX_BAUD", "STOP_STAT", "STOP_IRQ", "STAT_READ"},
}


@cache
def test_source(test, part):
    """Link back to the task selected by the test dispatcher, even as lines move."""
    if test == "apb":
        files, selector = ["apb_test"], part
    elif test.startswith("g") and test[1:].isdigit():
        if int(test[1:]) >= 15:
            files, selector = ["cross_test"], f'"{test}"'
        else:
            files, selector = ["edge_test"], str(int(test[1:]))
    elif test == "state":
        return task_link("state_test", "step")
    else:
        files, selector = ["uart_test", "stress_test", "deep_test"], f'"{test}"'
    for file in files:
        src = (TESTS / f"{file}.sv").read_text()
        case = re.search(rf"^\s*{re.escape(selector)}:\s*(\w+)\(", src, re.M)
        if case:
            return task_link(file, case[1])
    raise ValueError(f"No dispatch entry for {test} part={part}")


def task_link(file, name):
    lines = (TESTS / f"{file}.sv").read_text().splitlines()
    line = next(i for i, s in enumerate(lines, 1) if f"task {name}(" in s)
    return f"[{name}()](../tb/tests/{file}.sv#L{line})"


def replay(path, test, seed, part, detail):
    if part:
        return f"bash scripts/deep.sh {test} {part} {part}"
    if path.parent.name == "edges":
        return f"bash scripts/edges.sh {test}"
    if test == "state":
        step = int(re.search(r"\bstep=(\d+)", detail)[1])
        return f"bash scripts/state.sh {seed} {step + 1}"
    return f"bash run.sh +TEST={test} +SEED={seed}"


class FailureIndex:
    def __init__(self):
        self.counts = Counter()
        self.first = {}

    def record(self, path, lineno, line, label):
        # Each suite calls this only after applying its own evidence checks.
        match = FAILURE.fullmatch(line)
        if not match:
            raise ValueError(f"{path}: {line}")
        if label in RULES and match[3] not in RULES[label]:
            raise ValueError(f"{path}: {label} contradicts the measured rule: {line}")
        key = label, path, match[3]
        self.counts[key] += 1
        if key not in self.first:
            self.first[key] = (*match.groups()[:5], lineno)

    def write(self):
        rows = [
            "# Tra lỗi theo mã test",
            "",
            "Mỗi dòng gộp các lần sai của một phép kiểm trong cùng lượt chạy. Bấm tên task để mở mã nguồn, hoặc mở log và tìm giá trị `seq` ghi trong bảng. Một khung có thể làm nhiều phép kiểm cùng sai.",
            "",
            "Các mã U01–U03 do bộ đối chiếu gán sau khi kiểm dữ liệu. Lượt phát lại riêng không cộng vào hồi quy. [Cách chạy](../README.md).",
            "",
            "| Mã lỗi | Số lần sai | Mã test có sai khác |",
            "|---|---:|---|",
        ]
        for label, title in ISSUES.items():
            keys = [k for k in self.counts if k[0] == label]
            names = sorted({self.first[k][0].split()[0].removeprefix("test=") for k in keys})
            total = sum(self.counts[k] for k in keys)
            rows.append(f"| [{label}](#{label.lower()}) · {title} | {total} | {', '.join(names)} |")
        ordered = sorted(self.counts, key=lambda key: key[1].stem != "repro_s1")
        for label, title in ISSUES.items():
            rows.extend(
                [
                    "",
                    f"## {label}",
                    "",
                    title,
                    "",
                    "| Mã test | Task | Phép kiểm | Số lần sai | Lần sai đầu | Log | Lệnh tái hiện |",
                    "|---|---|---|---:|---|---|---|",
                ]
            )
            for key in ordered:
                issue, path, rule = key
                if issue != label:
                    continue
                count = self.counts[key]
                run_id, seq, _, when, detail, lineno = self.first[key]
                fields = dict(re.findall(r"(\w+)=(\w+)", run_id))
                test, seed, part = fields["test"], fields["seed"], fields.get("part")
                cmd = replay(path, test, seed, part, detail)
                log = path.relative_to(LOGS).as_posix()
                rows.append(
                    f"| `{run_id}` | {test_source(test, part)} | {issue} · {rule} | {count} | `seq={seq}` · {when} ns | [{path.stem} L{lineno}]({log}#L{lineno}) | `{cmd}` |"
                )
        (LOGS / "debug.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
        print(f"logs/debug.md: {sum(self.counts.values())} mismatches in {len(self.counts)} groups")


def main():
    if len(sys.argv) != 1:
        raise SystemExit("Usage: python3 -B tools/debug_report.py")
    index = FailureIndex()
    failed = False
    for suite in (summary, deep_audit, apb_audit, edge_audit, state_audit):
        try:
            suite.main(index.record)
        except SystemExit as exc:
            print(f"{suite.__name__}: {exc}", file=sys.stderr)
            failed = True
    if failed:
        for key, fields in index.first.items():
            if key[0] not in ISSUES:
                print(
                    f"REVIEW {key[1]} seq={fields[1]} rule={fields[2]} {fields[4]}", file=sys.stderr
                )
        raise SystemExit("Audit incomplete. The prior index has not been updated.")
    index.write()


if __name__ == "__main__":
    main()
