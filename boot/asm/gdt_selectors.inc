; GEOS segment selectors.
; Single source for every assembly file, never written as a bare number elsewhere.
; The layout of the descriptor table is fixed: index 0 null, 1 kernel code,
; 2 kernel data, 3 user data, 4 user code, 5 and 6 the 16 byte TSS.
; USER_DS must come before USER_CS, sysret and iretq both rely on that order.

%define KERNEL_CS 0x08
%define KERNEL_DS 0x10
%define USER_DS   0x18
%define USER_CS   0x20
%define TSS_SEL   0x28
%define RPL_USER  3