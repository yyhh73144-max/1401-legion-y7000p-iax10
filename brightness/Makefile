CLANG  ?= clang
PYTHON ?= /usr/bin/python3
ARCH   ?= x86_64

.PHONY: all test clean

all: blob_v3.bin test_patch

blob_v3.o: blob_v3.S
	$(CLANG) -arch $(ARCH) -c $< -o $@

blob_v3_ret.o: blob_v3.S
	$(CLANG) -arch $(ARCH) -DTEST_RET -c $< -o $@

test_harness.o: test_harness.S
	$(CLANG) -arch $(ARCH) -c $< -o $@

test_patch.o: test_patch.c
	$(CLANG) -arch $(ARCH) -O2 -Wall -Wextra -Werror -c $< -o $@

test_patch: test_patch.o test_harness.o blob_v3_ret.o
	$(CLANG) -arch $(ARCH) $^ -o $@

blob_v3.bin: blob_v3.o blob_v3_ret.o build_blob.py
	$(PYTHON) build_blob.py blob_v3.o blob_v3_ret.o $@

test: all
	@echo "=== 1. Executing compiled x86_64 instructions (p=0..120, -1, 10 modes, 5 ctls) ==="
	./test_patch
	@echo "=== 2. Running patcher, blob cross-check, and dry-run checks ==="
	$(PYTHON) test_integration.py
	@echo "=== 3. Checking shell scripts syntax and --dry-run ==="
	bash -n install-brightness.sh rollback-brightness.sh
	./install-brightness.sh --dry-run
	./rollback-brightness.sh --dry-run

clean:
	rm -f blob_v3.o blob_v3_ret.o blob_v3.bin test_harness.o test_patch.o test_patch
