CXX ?= g++
CXXFLAGS ?= -O2 -std=c++17 -Wall -Wextra -Wpedantic
PREFIX ?= /usr/local
VERSION ?= 0.1.0
BUILD := build
# Host builds pick up the system headers; the pi-gen chroot has libjpeg62-turbo-dev
# installed by stage2/06 before this runs. Tests override JPEG_INC/JPEG_LIB.
JPEG_INC ?=
JPEG_LIB ?= -ljpeg

.PHONY: all test install deb clean

all: $(BUILD)/cz-photos

$(BUILD)/cz-photos: cz-photos.cpp cz-photos-core.hpp ../cz-minicam/cz-minicam-core.hpp | $(BUILD)
	$(CXX) $(CXXFLAGS) $(JPEG_INC) -o $@ cz-photos.cpp $(JPEG_LIB)

$(BUILD)/cz-photos-host: tests/cz-photos-host.cpp cz-photos-core.hpp | $(BUILD)
	$(CXX) $(CXXFLAGS) $(JPEG_INC) -o $@ tests/cz-photos-host.cpp $(JPEG_LIB)

test: $(BUILD)/cz-photos-host
	./$(BUILD)/cz-photos-host

install: all
	install -D -m 0755 $(BUILD)/cz-photos $(DESTDIR)$(PREFIX)/bin/cz-photos

deb: all
	VERSION=$(VERSION) ARCH=$(ARCH) ./package-deb.sh

$(BUILD):
	mkdir -p $@

clean:
	rm -rf $(BUILD)
