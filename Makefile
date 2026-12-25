NASM      ?= nasm
LD        ?= ld
NASMFLAGS := -f elf64 -g -F dwarf -I include/ -I tests/unit/ -w+all -w+error
LDFLAGS   := -static -nostdlib -z noexecstack

INCLUDES  := $(wildcard include/*.inc tests/unit/*.inc)
OBJ       := $(patsubst %.asm,build/%.o,$(sort $(wildcard src/*.asm src/*/*.asm)))
TEST_OBJ  := $(patsubst %.asm,build/%.o,$(sort $(wildcard tests/unit/*.asm)))
LIB_OBJ   := $(filter-out build/src/start.o,$(OBJ))
# The TypeScript original, whose node_modules the differential test borrows.
UPSTREAM  ?= ../zipline
# A python that can import playwright, for the browser tests.
PYTHON    ?= python3

.PHONY: all test unit purity integration differential database media fuzz browser clean

all: build/zipline

build/zipline: $(OBJ)
	$(LD) $(LDFLAGS) -o $@ $^

build/unit-tests: $(TEST_OBJ) $(LIB_OBJ)
	$(LD) $(LDFLAGS) -o $@ $^

build/cryptool build/dbtool build/nettool build/mediatool: build/%: build/tests/tool/%.o $(LIB_OBJ)
	$(LD) $(LDFLAGS) -o $@ $^

build/src/web/i18n.o: $(wildcard assets/locales/*/*.json)
build/src/web/theme.o: $(wildcard assets/themes/*.json)
build/src/web/template.o: $(wildcard src/web/templates/*.html)
build/src/web/static.o: $(wildcard src/web/static/* assets/public/*)
build/src/start.o: assets/openapi.json
build/src/db/migrations.o: $(wildcard assets/drizzle/*/migration.sql assets/sql/*.sql)

build/%.o: %.asm $(INCLUDES)
	@mkdir -p $(@D)
	$(NASM) $(NASMFLAGS) -o $@ $<

test: unit purity integration media fuzz differential database browser

unit: build/unit-tests
	build/unit-tests

purity: build/zipline build/unit-tests build/cryptool build/dbtool build/nettool build/mediatool
	sh tests/check_purity.sh $^

integration: build/zipline build/nettool
	python3 -I tests/integration/test_server.py build/zipline
	python3 -I tests/integration/test_net.py build/nettool

# Images made and judged by other programs (Pillow, exiftool, libwebp, libjxl, ffmpeg).
media: build/mediatool
	UPSTREAM=$(if $(wildcard $(UPSTREAM)/node_modules/tsx),$(abspath $(UPSTREAM))) \
	    $(PYTHON) -I tests/media/test_strip.py build/mediatool
	$(PYTHON) -I tests/media/test_png.py build/mediatool
	$(PYTHON) -I tests/media/test_tiff.py build/mediatool
	$(PYTHON) -I tests/media/test_gif.py build/mediatool
	$(PYTHON) -I tests/media/test_jpeg.py build/mediatool
	$(PYTHON) -I tests/media/test_webp.py build/mediatool
	$(PYTHON) -I tests/media/test_jxl.py build/mediatool
	$(PYTHON) -I tests/media/test_avif.py build/mediatool

# Damaged input for every parser and decoder: none may crash. FUZZ inputs.
FUZZ ?= 3000
fuzz: build/mediatool
	$(PYTHON) -I tests/media/fuzz.py build/mediatool $(FUZZ)

differential: build/zipline build/cryptool build/dbtool
	@if command -v node >/dev/null; then \
	    node tests/differential/json.cjs build/dbtool; \
	else \
	    echo "JSON differential tests SKIPPED: need node"; \
	fi
	@if command -v node >/dev/null && [ -d $(UPSTREAM)/node_modules/argon2 ]; then \
	    node tests/differential/crypto.cjs build/cryptool $(abspath $(UPSTREAM)); \
	else \
	    echo "differential tests SKIPPED: need node and $(UPSTREAM)/node_modules"; \
	fi
	@if command -v node >/dev/null && [ -d $(UPSTREAM)/node_modules/@simplewebauthn/server ]; then \
	    node tests/differential/mfa.cjs build/cryptool $(abspath $(UPSTREAM)); \
	else \
	    echo "two-factor differential tests SKIPPED: need node and $(UPSTREAM)/node_modules"; \
	fi
	@if command -v node >/dev/null && [ -d $(UPSTREAM)/node_modules/shiki ]; then \
	    node tests/differential/render.cjs build/cryptool $(abspath $(UPSTREAM)); \
	else \
	    echo "renderer differential tests SKIPPED: need node and $(UPSTREAM)/node_modules"; \
	fi
	python3 -I tests/differential/tlscrypto.py build/cryptool
	python3 -I tests/differential/app.py build/zipline $(abspath $(UPSTREAM))

database: build/zipline build/dbtool
	python3 -I tests/database/test_database.py build/zipline build/dbtool $(abspath $(UPSTREAM))
	python3 -I tests/database/test_app.py build/zipline
	python3 -I tests/database/test_pages.py build/zipline
	python3 -I tests/database/test_remote.py build/zipline
	python3 -I tests/database/test_media.py build/zipline

browser: build/zipline
	$(PYTHON) -I tests/browser/test_browser.py build/zipline

clean:
	rm -rf build
