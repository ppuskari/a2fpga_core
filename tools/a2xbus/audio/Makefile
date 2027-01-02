CFLAGS ?= -O2 -Wall -Wextra
SRC = engine.c vendor/ayumi.c vendor/ssi263.c vendor/ssi263_synth.c
engine: $(SRC) $(wildcard vendor/*.h)
	$(CC) $(CFLAGS) -std=c11 -Ivendor $(SRC) -o $@ -lm
.PHONY: test demo
test: engine
	python3 test.py
	python3 test_phasor_slot.py
demo: engine
	python3 demo.py
