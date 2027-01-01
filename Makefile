# GEOS build entry point.
# The kernel and the engine are freestanding code for x86_64-elf, they are never
# built or linked with host tools: CROSS carries the cross toolchain prefix.
# Passing CROSS= falls back to host tools, allowed only on an x86_64 Linux host
# for a quick smoke build, never for a release image.

CROSS ?= x86_64-elf-

NASM    := nasm
LD      := $(CROSS)ld
CC      := $(CROSS)gcc
CXX     := $(CROSS)g++
OBJCOPY := $(CROSS)objcopy

BUILD := build

# header search paths, abi/ is the only directory shared by kernel and engine
INCLUDES := -Iabi -Ikernel/include -Ikernel/arch/x86_64/include \
            -Ikernel/arch/x86_64/syscall/include \
            -Ikernel/arch/x86_64/interrupts/include \
            -Ikernel/sched/include -Ikernel/exec/include -Ikernel/mm/include -Ikernel/drivers/io/include \
            -Ikernel/drivers/audio/hda/include -Ikernel/drivers/gpu/include -Ifastpath/include \
            -Ilib/geosrt/include

# kernel flags are fixed by EP-10, no implicit host library, no red zone, no PIC
# A variant tree is reused from one run to the next, so a header change has to
# rebuild everything that included it, not only the file that was touched. The
# compiler writes the list next to the object and the bottom of the file reads
# it back. Without this the reuse would be a stale build waiting to happen.
DEPFLAGS := -MMD -MP

CFLAGS   := -O2 -std=c11 -ffreestanding -fno-stack-protector -fno-pic -fno-pie \
            -mno-red-zone -mcmodel=kernel -Wa,--noexecstack \
            -Wall -Wextra -Werror $(DEPFLAGS) $(INCLUDES)
CFLAGS   += $(if $(ELF_DEMO),-DELF_DEMO)
CFLAGS   += $(if $(EXEC_DEMO),-DEXEC_DEMO)
CFLAGS   += $(if $(SYSCALL_UNIT_DEMO),-DSYSCALL_UNIT_DEMO)
CFLAGS   += $(if $(SYSREAD_DEMO),-DSYSREAD_DEMO)
CFLAGS   += $(if $(PCI_DEMO),-DPCI_DEMO)
CFLAGS   += $(if $(PS2_DEMO),-DPS2_DEMO)
CFLAGS   += $(if $(NVME_DEMO),-DNVME_DEMO)
CFLAGS   += $(if $(HDA_DEMO),-DHDA_DEMO)
CFLAGS   += $(if $(THREAD3_DEMO),-DTHREAD3_DEMO)
CFLAGS   += $(if $(SCHEDACT_DEMO),-DSCHEDACT_DEMO)
CFLAGS   += $(if $(LIFECYCLE_DEMO),-DLIFECYCLE_DEMO)
CFLAGS   += $(if $(SYSUNIT_DEMO),-DSYSUNIT_DEMO)
CFLAGS   += $(if $(FB_DEMO),-DFB_DEMO)
CFLAGS   += $(if $(CONSOLE_DEMO),-DCONSOLE_DEMO)
CFLAGS   += $(if $(CONSOLE_PANIC_DEMO),-DCONSOLE_PANIC_DEMO)
# the real boot sequence with the screen on and no demo behind it: the image to write to a
# USB stick, where the console is the only channel there is
CFLAGS   += $(if $(BOOT_SCREEN),-DBOOT_SCREEN)
CFLAGS   += $(if $(MB2_DEMO),-DMB2_DEMO)
CFLAGS   += $(if $(ACPI_INIT_DEMO),-DACPI_INIT_DEMO)
CXXFLAGS := -O2 -std=c++20 -ffreestanding -fno-exceptions -fno-rtti \
            -fno-threadsafe-statics -fno-stack-protector -fno-pic -fno-pie \
            -mno-red-zone -mcmodel=kernel -Wa,--noexecstack \
            -Wall -Wextra -Werror $(DEPFLAGS) $(INCLUDES)
ASFLAGS  := -f elf64 -g -F dwarf
# test only switch: builds an image that reaches Ring 3 instead of kernel_main,
# since the transition never returns. Never set for a real image.
ASFLAGS  += $(if $(RING3_DEMO),-DRING3_DEMO)
# test only switch: builds an image whose user stub issues a real SYSCALL and is
# returned by SYSRET, the gate cannot be reached otherwise before F-045/F-025
ASFLAGS  += $(if $(SYSCALL_DEMO),-DSYSCALL_DEMO)
# test only switch: hands the CPU between two fabricated contexts and back
ASFLAGS  += $(if $(SWITCH_DEMO),-DSWITCH_DEMO)
# test only switch: flips CR3.PCD through the accessors and restores it
ASFLAGS  += $(if $(CR3_DEMO),-DCR3_DEMO)
# test only switch: moves a hot translation and flushes it
ASFLAGS  += $(if $(TLB_DEMO),-DTLB_DEMO)
# test only switch: opens the UART twice before the boot path opens it again
ASFLAGS  += $(if $(SERIAL_DEMO),-DSERIAL_DEMO)
# test only switch: writes a known line through serial_write, then an empty string
ASFLAGS  += $(if $(WRITE_DEMO),-DWRITE_DEMO)
# test only switch: prints a fixed set of numbers through the two formatters
ASFLAGS  += $(if $(FMT_DEMO),-DFMT_DEMO)
# test only switch: fills the trace ring, overflows it and dumps it twice
ASFLAGS  += $(if $(DUMP_DEMO),-DDUMP_DEMO)
# test only switch: initialises CPU 0 and reads GS, the MSRs and the block back
ASFLAGS  += $(if $(LOCAL_DEMO),-DLOCAL_DEMO)
# test only switch: reads the block address out of GS, twice, plus the raw field
ASFLAGS  += $(if $(CURRENT_DEMO),-DCURRENT_DEMO)
# test only switch: rebuilds the GDT in C, reloads every selector, reads it back
ASFLAGS  += $(if $(GDT_DEMO),-DGDT_DEMO)
# test only switch: the TSS of CPU 0 built in C, its descriptor written, ltr run
ASFLAGS  += $(if $(TSS_DEMO),-DTSS_DEMO)
# test only switch: two segments given a ring 0 stack, read back
ASFLAGS  += $(if $(RSP0_DEMO),-DRSP0_DEMO)
# test only switch: three IST slots installed on CPU 0, read back
ASFLAGS  += $(if $(IST_DEMO),-DIST_DEMO)
# test only switch: an out of range IST index, the assertion has to stop it
ASFLAGS  += $(if $(IST_BAD_DEMO),-DIST_BAD_DEMO)
# test only switch: 256 gates installed, read back, then vector 0x30 taken
ASFLAGS  += $(if $(IDT_DEMO),-DIDT_DEMO)
# test only switches: one gate replaced at runtime, and one at DPL 3
ASFLAGS  += $(if $(SETGATE_DEMO),-DSETGATE_DEMO)
ASFLAGS  += $(if $(SETGATE_BAD_DEMO),-DSETGATE_BAD_DEMO)
# test only switch: the vector registry, its refusals, and the table loop
ASFLAGS  += $(if $(ISRREG_DEMO),-DISRREG_DEMO)
# test only switches: the full frame path, and an unclaimed vector
ASFLAGS  += $(if $(ISR_DEMO),-DISR_DEMO)
ASFLAGS  += $(if $(ISR_UNCLAIMED_DEMO),-DISR_UNCLAIMED_DEMO)
# test only switch: a page fault with no handler, into the panic dump
ASFLAGS  += $(if $(PANIC_DEMO),-DPANIC_DEMO)
# test only switch: bring the local APIC up and record its state
ASFLAGS  += $(if $(LAPIC_DEMO),-DLAPIC_DEMO)
# test only switch: acknowledge a real timer interrupt
ASFLAGS  += $(if $(EOI_DEMO),-DEOI_DEMO)
# test only switch: one shot TSC deadline, measured
ASFLAGS  += $(if $(DEADLINE_DEMO),-DDEADLINE_DEMO)
ASFLAGS  += $(if $(IPI_DEMO),-DIPI_DEMO)
ASFLAGS  += $(if $(IOAPIC_DEMO),-DIOAPIC_DEMO)
ASFLAGS  += $(if $(ROUTE_DEMO),-DROUTE_DEMO)
ASFLAGS  += $(if $(ACPI_DEMO),-DACPI_DEMO)
ASFLAGS  += $(if $(MADT_DEMO),-DMADT_DEMO)
ASFLAGS  += $(if $(FATAL_DEMO),-DFATAL_DEMO)
ASFLAGS  += $(if $(FATAL_NULL_DEMO),-DFATAL_NULL_DEMO)
ASFLAGS  += $(if $(LOG_DEMO),-DLOG_DEMO)
ASFLAGS  += $(if $(PMM_DEMO),-DPMM_DEMO)
ASFLAGS  += $(if $(ALLOC_DEMO),-DALLOC_DEMO)
ASFLAGS  += $(if $(CONTIG_DEMO),-DCONTIG_DEMO)
ASFLAGS  += $(if $(FREE_DEMO),-DFREE_DEMO)
ASFLAGS  += $(if $(FREE_BAD_DEMO),-DFREE_BAD_DEMO)
ASFLAGS  += $(if $(RESERVE_DEMO),-DRESERVE_DEMO)
ASFLAGS  += $(if $(VMM_DEMO),-DVMM_DEMO)
ASFLAGS  += $(if $(SPACE_DEMO),-DSPACE_DEMO)
ASFLAGS  += $(if $(DESTROY_DEMO),-DDESTROY_DEMO)
ASFLAGS  += $(if $(ASID_DEMO),-DASID_DEMO)
ASFLAGS  += $(if $(MAP_DEMO),-DMAP_DEMO)
ASFLAGS  += $(if $(HUGE_DEMO),-DHUGE_DEMO)
ASFLAGS  += $(if $(MMIO_DEMO),-DMMIO_DEMO)
ASFLAGS  += $(if $(MAPRANGE_DEMO),-DMAPRANGE_DEMO)
ASFLAGS  += $(if $(UNMAP_DEMO),-DUNMAP_DEMO)
ASFLAGS  += $(if $(VSPACE_DEMO),-DVSPACE_DEMO)
# test only switch: drops the translations of a run after rewriting a leaf behind the
# processor's back, and checks what the next read sees
ASFLAGS  += $(if $(INVAL_DEMO),-DINVAL_DEMO)
# test only switch: copies across the user boundary, refuses what is not a user range,
# and survives the page fault the copy cannot rule out
ASFLAGS  += $(if $(UACCESS_DEMO),-DUACCESS_DEMO)
# test only switch: first fit says what it hands out, then runs the arena dry
ASFLAGS  += $(if $(HEAP_DEMO),-DHEAP_DEMO)
# test only switch: free neighbours, read the merge out of the headers, and reallocate
ASFLAGS  += $(if $(KFREE_DEMO),-DKFREE_DEMO)
# test only switches: the runqueue bitmap and its order, the idle thread and the pick
# order, and a ring that fills, refuses and wraps
ASFLAGS  += $(if $(RUNQUEUE_DEMO),-DRUNQUEUE_DEMO)
ASFLAGS  += $(if $(SCHED_DEMO),-DSCHED_DEMO)
ASFLAGS  += $(if $(RINGQ_DEMO),-DRINGQ_DEMO)
ASFLAGS  += $(if $(SCHED_SWITCH_DEMO),-DSCHED_SWITCH_DEMO)
ASFLAGS  += $(if $(ELF_DEMO),-DELF_DEMO)
ASFLAGS  += $(if $(EXEC_DEMO),-DEXEC_DEMO)
ASFLAGS  += $(if $(SYSCALL_UNIT_DEMO),-DSYSCALL_UNIT_DEMO)
ASFLAGS  += $(if $(SYSREAD_DEMO),-DSYSREAD_DEMO)
ASFLAGS  += $(if $(PCI_DEMO),-DPCI_DEMO)
ASFLAGS  += $(if $(PS2_DEMO),-DPS2_DEMO)
ASFLAGS  += $(if $(NVME_DEMO),-DNVME_DEMO)
ASFLAGS  += $(if $(HDA_DEMO),-DHDA_DEMO)
ASFLAGS  += $(if $(THREAD3_DEMO),-DTHREAD3_DEMO)
ASFLAGS  += $(if $(SCHEDACT_DEMO),-DSCHEDACT_DEMO)
ASFLAGS  += $(if $(LIFECYCLE_DEMO),-DLIFECYCLE_DEMO)
ASFLAGS  += $(if $(SYSUNIT_DEMO),-DSYSUNIT_DEMO)
ASFLAGS  += $(if $(FB_DEMO),-DFB_DEMO)
ASFLAGS  += $(if $(CONSOLE_DEMO),-DCONSOLE_DEMO)
ASFLAGS  += $(if $(CONSOLE_PANIC_DEMO),-DCONSOLE_PANIC_DEMO)
ASFLAGS  += $(if $(BOOT_SCREEN),-DBOOT_SCREEN)
ASFLAGS  += $(if $(MB2_DEMO),-DMB2_DEMO)
ASFLAGS  += $(if $(ACPI_INIT_DEMO),-DACPI_INIT_DEMO)
LDFLAGS  := -n -T boot/linker.ld

# recursive wildcard, module trees are read as they are, no list to maintain
rwildcard = $(foreach d,$(wildcard $(1:=/*)),$(call rwildcard,$d,$2) $(filter $(subst *,%,$2),$d))

ASM_SOURCES := $(wildcard boot/asm/*.asm)
C_SOURCES   := $(call rwildcard,kernel,*.c)
CXX_SOURCES := $(call rwildcard,userland lib,*.cpp)

ASM_OBJECTS := $(patsubst %.asm,$(BUILD)/%.o,$(ASM_SOURCES))
C_OBJECTS   := $(patsubst %.c,$(BUILD)/%.o,$(C_SOURCES))
CXX_OBJECTS := $(patsubst %.cpp,$(BUILD)/%.o,$(CXX_SOURCES))
OBJECTS     := $(ASM_OBJECTS) $(C_OBJECTS) $(CXX_OBJECTS)

.PHONY: all iso check clean

all: $(BUILD)/geos.elf

# fail loudly instead of silently building with host tools when the cross
# toolchain is absent, a host libc leak in a kernel image is not debuggable
ifeq ($(shell command -v $(LD) >/dev/null 2>&1 && echo found),)
$(error $(LD) not found: install an x86_64-elf toolchain, or pass CROSS= to build with host tools)
endif

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/%.o: %.asm | $(BUILD)
	@mkdir -p $(dir $@)
	$(NASM) $(ASFLAGS) $< -o $@

$(BUILD)/%.o: %.c | $(BUILD)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD)/%.o: %.cpp | $(BUILD)
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@

$(BUILD)/geos.elf: $(OBJECTS) boot/linker.ld | $(BUILD)
	$(LD) $(LDFLAGS) -o $@ $(OBJECTS)

iso: $(BUILD)/geos.elf
	BUILD="$(abspath $(BUILD))" sh tools/build_iso.sh

check: all
	sh tests/unit_test.sh all

clean:
	rm -rf $(BUILD)/*.o $(BUILD)/*.elf $(BUILD)/*.iso $(BUILD)/iso $(BUILD)/*.log
	find $(BUILD) -mindepth 1 -type d -not -name iso -exec rm -rf {} + 2>/dev/null || true

# the dependency files, produced by DEPFLAGS, are themselves make fragments
-include $(C_OBJECTS:.o=.d) $(CXX_OBJECTS:.o=.d)