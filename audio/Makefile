# Makefile — 1401-legion-audio
# Targets: help, check, build, test, fw-check, dry-run-speaker

SHELL := /bin/bash
PYTHON3 ?= /usr/bin/python3
CC ?= /usr/bin/clang
EFI ?=
CONFIG ?=

.PHONY: help check build test fw-check dry-run-speaker

.DEFAULT_GOAL := help

help:
	@echo "Targets:"
	@echo "  make check            Run read-only audio health check (scripts/check-audio.sh)"
	@echo "  make build            Compile tools/vhda_msgbuf and dmic/ prototype (if present)"
	@echo "  make test             Run syntax checks, speaker integrity checks, and dmic unit tests"
	@echo "  make fw-check         Verify local-firmware/ against dmic/firmware-manifest.json"
	@echo "  make dry-run-speaker  Preview speaker EFI patch without modifying OCBOOT"
	@echo "                        (optional: EFI=/path/to/mount or CONFIG=/path/to/config.plist)"

check:
	@bash -n scripts/*.sh
	@./scripts/check-audio.sh

build: tools/vhda_msgbuf
	@if [ -f dmic/Makefile ]; then \
		$(MAKE) -C dmic all; \
	else \
		echo "[skip] dmic/Makefile not present yet"; \
	fi

tools/vhda_msgbuf: tools/vhda_msgbuf.c
	$(CC) -O2 -Wall -Wextra -framework IOKit -o $@ $<

test:
	@bash -n scripts/*.sh
	@echo "[ok] bash -n scripts/*.sh"
	@if [ -f speaker/VoodooHDA_BL.kext/Contents/Info.plist ]; then \
		plutil -lint speaker/VoodooHDA_BL.kext/Contents/Info.plist; \
	else \
		echo "[skip] speaker/VoodooHDA_BL.kext not present yet"; \
	fi
	@if [ -f speaker/SHA256SUMS ]; then \
		shasum -a 256 -c speaker/SHA256SUMS; \
	else \
		echo "[skip] speaker/SHA256SUMS not present yet"; \
	fi
	@if [ -f speaker/config-patch.py ]; then \
		$(PYTHON3) -m py_compile speaker/config-patch.py && echo "[ok] py_compile speaker/config-patch.py"; \
	fi
	@if ls dmic/tools/*.py >/dev/null 2>&1; then \
		$(PYTHON3) -m py_compile dmic/tools/*.py && echo "[ok] py_compile dmic/tools/*.py"; \
	fi
	@if [ -f dmic/Makefile ]; then \
		$(MAKE) -C dmic test; \
	else \
		echo "[skip] dmic/Makefile not present yet"; \
	fi

fw-check:
	@./scripts/extract-dmic-fw.sh --check

dry-run-speaker:
	@args="--dry-run"; \
	if [ -n "$(EFI)" ]; then args="$$args --efi \"$(EFI)\""; fi; \
	if [ -n "$(CONFIG)" ]; then args="$$args --config \"$(CONFIG)\""; fi; \
	eval ./scripts/install-speaker-efi.sh $$args
