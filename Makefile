VLC_APP  ?= /Applications/VLC.app
VLC_TAG  ?= 3.0.24
VLC_SRC  ?= build/vlc
ARCHS    ?= arm64 x86_64
PLUGIN   := build/plugins/libvrview_plugin.dylib

SRC := src/vrview.m src/vr_mode.c src/opengl/vout_helper.c \
       src/opengl/converter_sw.c src/opengl/fragment_shaders.c
COMPAT := $(VLC_SRC)/compat/strverscmp.c
CFLAGS := -O2 -std=gnu11 -Wall -Wextra -Wno-unused-parameter -Wno-sign-compare \
          -Wno-deprecated-declarations -Wno-missing-field-initializers \
          -mmacosx-version-min=10.13 $(addprefix -arch ,$(ARCHS)) \
          -D__PLUGIN__ -DMODULE_STRING='"vrview"' -DHAVE_CONFIG_H -DNDEBUG \
          -DGL_SILENCE_DEPRECATION -D_FILE_OFFSET_BITS=64 \
          -Isrc -Isrc/opengl -I$(VLC_SRC)/include

all: $(PLUGIN)

# VLC.app has no plugin headers, they come from the source of the same version
$(VLC_SRC)/include/vlc_plugin.h:
	git clone -q --depth 1 -b $(VLC_TAG) https://code.videolan.org/videolan/vlc.git $(VLC_SRC)

$(PLUGIN): $(SRC) $(wildcard src/*.h src/opengl/*.h) Makefile | $(VLC_SRC)/include/vlc_plugin.h
	mkdir -p $(@D)
	clang $(CFLAGS) -fvisibility=hidden -dynamiclib -o $@ $(SRC) $(COMPAT) \
	    -install_name @rpath/$(@F) \
	    $(VLC_APP)/Contents/MacOS/lib/libvlccore.dylib \
	    -framework Cocoa -framework OpenGL
	codesign -f -s - $@

test: $(PLUGIN)
	clang -Wall -Wextra -Isrc -o build/test_mode test/test_mode.c src/vr_mode.c
	build/test_mode

install: $(PLUGIN)
	scripts/install.sh

uninstall:
	scripts/install.sh --uninstall

clean:
	rm -rf build/plugins build/test_mode

.PHONY: all test install uninstall clean
