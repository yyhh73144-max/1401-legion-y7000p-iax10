CC      := clang
CFLAGS  := -std=c11 -Wall -Wextra -Werror -O2
TARGET  := test_toggle_logic

.PHONY: all test clean

all: $(TARGET)

$(TARGET): test_toggle_logic.c
	$(CC) $(CFLAGS) -o $@ $<

test: $(TARGET)
	./$(TARGET)

clean:
	rm -f $(TARGET)
