.PHONY: test full audit
TEST ?= all
SEED ?= 1
SUITES := regression edges state deep

test:
	bash run.sh +TEST=$(TEST) +SEED=$(SEED)

full:
	@rc=0; \
	for suite in $(SUITES); do \
		bash "scripts/$$suite.sh" all; s=$$?; \
		if [ $$s -ge 2 ]; then echo "Dừng ở $$suite (mã $$s)"; exit $$s; fi; \
		if [ $$s -eq 1 ]; then echo "$$suite trả mã 1, tiếp tục để đối chiếu"; rc=1; fi; \
	done; \
	$(MAKE) audit || exit 2; \
	exit $$rc

audit:
	python3 -B tools/audit_wave.py
	python3 -B tools/debug_report.py
