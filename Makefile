NASM ?= nasm
LD   ?= ld
BUILD := build

ASM_SOURCES := $(wildcard boot/asm/*.asm)
ASM_OBJECTS := $(patsubst boot/asm/%.asm,$(BUILD)/%.o,$(ASM_SOURCES))

.PHONY: all iso check clean

all: $(BUILD)/geos.elf

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/%.o: boot/asm/%.asm | $(BUILD)
	$(NASM) -f elf64 -g -F dwarf $< -o $@

$(BUILD)/geos.elf: $(ASM_OBJECTS) boot/linker.ld | $(BUILD)
	$(LD) -n -T boot/linker.ld -o $@ $(ASM_OBJECTS)

iso: $(BUILD)/geos.elf
	sh tools/build_iso.sh

check: all
	sh tests/unit_test.sh all

clean:
	rm -rf $(BUILD)/*.o $(BUILD)/*.elf $(BUILD)/*.iso $(BUILD)/iso $(BUILD)/*.log