# Makefile for building the MediaCodec daemon inside Termux.
#
#   make -C daemon          # build build/termux-va
#   make -C daemon install  # install to $PREFIX/libexec/lfa-codec/termux-va
#
# The canonical release build is the NDK cross build from termux-va
# (scripts/build-ndk.sh, NDK 29.0.14206865).  This Makefile is the on-device
# path: Termux's clang already targets bionic, but its default API level is
# too low for the MediaCodec NDK calls used here, so the target triple pins
# API 29 explicitly.
#
# -lmediandk provides both AMediaCodec_* and AMediaFormat_* symbols.

CC             ?= clang
ANDROID_TARGET ?= aarch64-linux-android29
CFLAGS         ?= -O2 -Wall -Wextra -std=c11
PREFIX         ?= /data/data/com.termux/files/usr
BINDIR         ?= $(PREFIX)/libexec/lfa-codec

ROOT    := ..
BUILD   := $(ROOT)/build
TARGET  := $(BUILD)/termux-va

.PHONY: all install clean

all: $(TARGET)

$(TARGET): termux-va.c $(ROOT)/common/tva_protocol.h
	mkdir -p $(BUILD)
	$(CC) -target $(ANDROID_TARGET) $(CFLAGS) -I$(ROOT)/common -o $@ termux-va.c -lmediandk -llog -landroid

install: $(TARGET)
	install -Dm700 $(TARGET) $(BINDIR)/termux-va

clean:
	rm -rf $(BUILD)
