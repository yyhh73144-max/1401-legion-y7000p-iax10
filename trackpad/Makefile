.PHONY: check test dry-run-polling build-voodooi2chid

CONFIG_SNAPSHOT ?= diagnostics/current-oc-config.plist
DIFF_OUT ?= polling/dry-run-diff.txt

dry-run-polling:
	@if [ ! -f "$(CONFIG_SNAPSHOT)" ]; then \
		echo "error: snapshot not found: $(CONFIG_SNAPSHOT)" >&2; \
		exit 1; \
	fi
	python3 polling/patch_polling.py --dry-run --mode polling --config "$(CONFIG_SNAPSHOT)" --diff-out "$(DIFF_OUT)"

build-voodooi2chid:
	./polling/build_voodooi2chid.sh

check:
	bash -n polling/install-polling.sh
	bash -n polling/rollback-polling.sh
	bash -n polling/check-trackpad.sh
	bash -n polling/build_voodooi2chid.sh
	python3 -m py_compile polling/patch_polling.py polling/find_ocboot.py
	./polling/check-trackpad.sh >/dev/null
	@echo "check: OK"

test:
	@set -euo pipefail; \
	TMPD="$$(mktemp -d "$${TMPDIR:-/tmp}/trackpad-polling-test.XXXXXX")"; \
	trap 'rm -rf "$$TMPD"' EXIT; \
	mkdir -p "$$TMPD/efi/EFI/OC" "$$TMPD/backups"; \
	cp "$(CONFIG_SNAPSHOT)" "$$TMPD/efi/EFI/OC/config.plist"; \
	ORIG_SHA="$$(shasum -a 256 "$$TMPD/efi/EFI/OC/config.plist" | awk '{print $$1}')"; \
	./polling/install-polling.sh --dry-run --efi "$$TMPD/efi" --backup-dir "$$TMPD/backups" --quiet; \
	AFTER_DRY_SHA="$$(shasum -a 256 "$$TMPD/efi/EFI/OC/config.plist" | awk '{print $$1}')"; \
	test "$$ORIG_SHA" = "$$AFTER_DRY_SHA"; \
	./polling/install-polling.sh --efi "$$TMPD/efi" --backup-dir "$$TMPD/backups" --quiet; \
	PATCHED_SHA="$$(shasum -a 256 "$$TMPD/efi/EFI/OC/config.plist" | awk '{print $$1}')"; \
	test "$$ORIG_SHA" != "$$PATCHED_SHA"; \
	./polling/install-polling.sh --efi "$$TMPD/efi" --backup-dir "$$TMPD/backups" --quiet; \
	PATCHED2_SHA="$$(shasum -a 256 "$$TMPD/efi/EFI/OC/config.plist" | awk '{print $$1}')"; \
	test "$$PATCHED_SHA" = "$$PATCHED2_SHA"; \
	./polling/rollback-polling.sh --dry-run --efi "$$TMPD/efi" --backup-dir "$$TMPD/backups" --quiet; \
	test "$$PATCHED_SHA" = "$$(shasum -a 256 "$$TMPD/efi/EFI/OC/config.plist" | awk '{print $$1}')"; \
	./polling/rollback-polling.sh --efi "$$TMPD/efi" --backup-dir "$$TMPD/backups" --quiet; \
	RESTORED_SHA="$$(shasum -a 256 "$$TMPD/efi/EFI/OC/config.plist" | awk '{print $$1}')"; \
	test "$$ORIG_SHA" = "$$RESTORED_SHA"; \
	python3 polling/patch_polling.py --mode apic --config "$$TMPD/efi/EFI/OC/config.plist" --output "$$TMPD/apic.plist" --quiet; \
	test "$$ORIG_SHA" = "$$(shasum -a 256 "$$TMPD/apic.plist" | awk '{print $$1}')"; \
	python3 polling/patch_polling.py --mode polling --disable-apic-ssdt --config "$(CONFIG_SNAPSHOT)" --output "$$TMPD/no-apic-ssdt.plist" --quiet; \
	python3 -c 'import plistlib,sys; c=plistlib.load(open(sys.argv[1],"rb")); e=[x for x in c["ACPI"]["Add"] if x.get("Path")=="SSDT-TPD0-APIC.aml"][0]; assert e["Enabled"] is False' "$$TMPD/no-apic-ssdt.plist"; \
	! python3 polling/patch_polling.py --mode apic --disable-apic-ssdt --config "$(CONFIG_SNAPSHOT)" --dry-run --quiet 2>/dev/null; \
	echo "test: OK"
