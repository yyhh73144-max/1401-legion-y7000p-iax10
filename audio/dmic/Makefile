CC       := /usr/bin/clang
CFLAGS   := -std=c11 -O2 -Wall -Wextra -Werror -Wpedantic -Wshadow -Wconversion -Iinclude
LDFLAGS  := -pthread

BUILD_DIR := build

CORE_SRCS := \
	src/dmic_types.c \
	src/dmic_ipc4.c \
	src/dmic_fw_manifest.c \
	src/dmic_topology.c \
	src/dmic_dma.c \
	src/dmic_ringbuf.c \
	src/dmic_pcm.c \
	src/dmic_macos_adapter.c

CORE_OBJS := $(patsubst src/%.c,$(BUILD_DIR)/%.o,$(CORE_SRCS))
LIB_A     := $(BUILD_DIR)/libdmic_core.a
PROBE_BIN := $(BUILD_DIR)/dmic_probe
TEST_BIN  := $(BUILD_DIR)/test_dmic

.PHONY: all test clean probe

all: $(LIB_A) $(PROBE_BIN)

$(BUILD_DIR):
	@mkdir -p $(BUILD_DIR)

$(BUILD_DIR)/%.o: src/%.c | $(BUILD_DIR)
	$(CC) $(CFLAGS) -c $< -o $@

$(LIB_A): $(CORE_OBJS)
	ar rcs $@ $^

$(PROBE_BIN): src/dmic_probe.c $(LIB_A)
	$(CC) $(CFLAGS) src/dmic_probe.c $(LIB_A) $(LDFLAGS) -o $@

$(TEST_BIN): tests/test_dmic.c $(LIB_A)
	$(CC) $(CFLAGS) tests/test_dmic.c $(LIB_A) $(LDFLAGS) -o $@

probe: $(PROBE_BIN)
	./$(PROBE_BIN) --dir ../local-firmware

test: all $(TEST_BIN)
	./$(TEST_BIN)
	@if [ -d ../local-firmware/Fw ]; then \
		echo ""; \
		./$(PROBE_BIN) --dir ../local-firmware; \
	else \
		echo "[SKIP] dmic_probe ../local-firmware (directory not extracted)"; \
	fi

clean:
	rm -rf $(BUILD_DIR)
