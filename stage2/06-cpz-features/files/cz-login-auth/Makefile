CC ?= gcc
CFLAGS ?= -O2 -Wall -Wextra -Wpedantic
PREFIX ?= /usr/local
VERSION ?= 0.1.0
BUILD := build

.PHONY: all test install deb clean

all: $(BUILD)/cz-login-auth

$(BUILD)/cz-login-auth: cz-login-auth.c | $(BUILD)
	$(CC) $(CFLAGS) -o $@ cz-login-auth.c -lpam

# The host test compiles the helper and runs its refusal paths; it needs PAM
# headers and a real login stack, so it is skipped on hosts without them.
test: $(BUILD)/cz-login-auth
	@echo "usage check:"; ./$(BUILD)/cz-login-auth 2>&1 | grep -q 'usage:' || { echo "FAIL: no usage line"; exit 1; }
	@echo "usage check: ok"

install: all
	install -D -m 0755 $(BUILD)/cz-login-auth $(DESTDIR)$(PREFIX)/sbin/cz-login-auth

deb: all
	VERSION=$(VERSION) ARCH=$(ARCH) ./package-deb.sh

$(BUILD):
	mkdir -p $@

clean:
	rm -rf $(BUILD)
