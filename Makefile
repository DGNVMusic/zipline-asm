NASM      ?= nasm
LD        ?= ld
NASMFLAGS := -f elf64 -g -F dwarf -I include/ -I tests/unit/ -w+all -w+error
LDFLAGS   := -static -nostdlib -z noexecstack

INCLUDES  := $(wildcard include/*.inc tests/unit/*.inc)
OBJ       := $(patsubst %.asm,build/%.o,$(sort $(wildcard src/*.asm src/*/*.asm)))
TEST_OBJ  := $(patsubst %.asm,build/%.o,$(sort $(wildcard tests/unit/*.asm)))

.PHONY: all test unit purity integration clean

all: build/zipline

build/zipline: $(OBJ)
	$(LD) $(LDFLAGS) -o $@ $^

build/unit-tests: $(TEST_OBJ) $(filter-out build/src/start.o,$(OBJ))
	$(LD) $(LDFLAGS) -o $@ $^

build/%.o: %.asm $(INCLUDES)
	@mkdir -p $(@D)
	$(NASM) $(NASMFLAGS) -o $@ $<

test: unit purity integration

unit: build/unit-tests
	build/unit-tests

purity: build/zipline build/unit-tests
	sh tests/check_purity.sh build/zipline build/unit-tests

integration: build/zipline
	python3 -I tests/integration/test_server.py build/zipline

clean:
	rm -rf build
