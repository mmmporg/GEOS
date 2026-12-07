; GEOS address layout, shared by the boot assembly files.
; The kernel window maps physical address P at KERNEL_VIRT_BASE + P, so the
; virtual alias of any boot symbol is its physical value plus this base.

%define KERNEL_VIRT_BASE 0xFFFFFFFF80000000