# GEOS — Référentiel des structures, constantes, variables et fonctions

**Version 1.0 — 2 décembre 2026**
Dérivé de `docs/class_diagram_geos_v2_en.mmd` et `docs/sequence_diagram_geos_v2_en.mmd`, eux-mêmes issus du cahier des charges v2.0.
Langue du code : anglais (EC-01). Langue du document : français. Identifiants `F-xxx` = ordre de création recommandé (PD-02), pas seulement un numéro.

---

## 0. Conventions

| Règle | Détail |
| :--- | :--- |
| Types de base | `uint8_t/16_t/32_t/64_t`, `int32_t`, `int64_t` uniquement (`<stdint.h>` freestanding fourni par `lib/geosrt`). Pas de `int`, `long`, `unsigned` nus. |
| Types dérivés | `phys_addr_t` = `uint64_t`, `virt_addr_t` = `uint64_t`, `asid_t` = `uint16_t`, `cpu_id_t` = `uint8_t`, `pid_t`/`tid_t` = `uint32_t`, `geos_status_t` = `int32_t`. |
| Structures matérielles | `__attribute__((packed))` + `GEOS_STATIC_ASSERT(sizeof(...) == N)`. Accès toujours via pointeur `volatile` pour les registres. |
| Structures internes | Alignement explicite (`aligned(N)`), champs chauds en tête, jamais de `packed` sur une structure interne (coût d'accès). |
| Retour d'erreur | Tout ce qui peut échouer retourne `geos_status_t` ; la valeur produite passe par un paramètre `out_*` (EC-13). |
| Propriété | Chaque structure a **un seul propriétaire** documenté ; tout partage passe par un anneau ou un verrou, jamais par un pointeur nu. |
| Contexte | Colonne « Contexte » des fonctions : `B` boot (Ring 0, avant MMU complète), `K` noyau, `I` handler d'interruption (IRQ-safe), `U` Ring 3, `A` assembleur. |
| Préemption | Toute fonction `K` est préemptible sauf mention `NP` (non préemptible, spinlock tenu ou `preempt_count != 0`). |

---

## 1. Types fondamentaux (à créer en premier)

| Nom | Fichier | Définition | Rôle |
| :--- | :--- | :--- | :--- |
| `geos_status_t` | `abi/status.h` | `int32_t` | Code de retour universel, valeurs §3.2. |
| `geos_bool_t` | `abi/status.h` | `uint8_t` (`GEO_FALSE=0`, `GEO_TRUE=1`) | Booléen ABI-stable, jamais `_Bool` en traversée de frontière. |
| `phys_addr_t` | `abi/types.h` | `uint64_t` | Adresse physique. |
| `virt_addr_t` | `abi/types.h` | `uint64_t` | Adresse virtuelle canonique. |
| `page_entry_t` | `kernel/mm/include/pmm.h` | `uint64_t` | Entrée de table de pagination, bits §3.3. |
| `page_flags_t` | `kernel/mm/include/vmm.h` | `uint32_t` | Drapeaux logiciels traduits en `page_entry_t`. |
| `context_t` | `kernel/sched/include/scheduler.h` | struct | Contexte callee-saved d'un thread, §2.4. |
| `irq_handler_t` | `kernel/arch/x86_64/interrupts/include/isr.h` | `void (*)(interrupt_frame_t*)` | Signature unique des handlers. |
| `syscall_fn_t` | `kernel/arch/x86_64/syscall/include/syscall_gateway.h` | `geos_status_t (*)(syscall_frame_t*, uint64_t*)` | Signature unique des appels système. |

---

## 2. Structures et types composés

### 2.1 Descripteurs CPU (arch)

**`gdt_entry_t`** — `boot/asm/gdt_selectors.inc` + `kernel/arch/x86_64/include/gdt_tss.h` — 8 octets, packed.

| Champ | Type | Offset | Description |
| :--- | :--- | :--- | :--- |
| `limit_low` | `uint16_t` | 0 | Limite bits 15:0. |
| `base_low` | `uint16_t` | 2 | Base bits 15:0 (0 en 64 bits). |
| `base_mid` | `uint8_t` | 4 | Base bits 23:16. |
| `access` | `uint8_t` | 5 | `P|DPL|S|Type` : `0x9A` KCode, `0x92` KData, `0xFA` UCode, `0xF2` UData, `0x89` TSS. |
| `granularity` | `uint8_t` | 6 | `G|D/B|L|AVL|Limit19:16` : `0x20` code 64 bits, `0x00` donnée. |
| `base_high` | `uint8_t` | 7 | Base bits 31:24. |

**`tss_descriptor_t`** — 16 octets, packed : `limit_low`, `base_low`, `base_mid`, `access=0x89`, `granularity`, `base_high`, `base_upper` (`uint32_t`), `reserved`. Occupé par les slots GDT `0x28` **et** `0x30`.

**`tss64_t`** — 104 octets, packed. Un par CPU (ADR-03).

| Champ | Type | Offset | Description |
| :--- | :--- | :--- | :--- |
| `reserved0` | `uint32_t` | 0 | Réservé. |
| `rsp0` | `uint64_t` | 4 | Pile noyau pour les entrées Ring 3 → Ring 0 (**réécrite à chaque commutation**, PC-13). |
| `rsp1`, `rsp2` | `uint64_t` | 12, 20 | Piles par niveau de privilège, inutilisées. |
| `reserved1` | `uint64_t` | 28 | Réservé. |
| `ist[7]` | `uint64_t` | 36…92 | `IST1`=`#DF`, `IST2`=`NMI`, `IST3`=`#MC`, reste 0. |
| `reserved2` | `uint64_t` | 92 | Réservé. |
| `reserved3` | `uint16_t` | 100 | Réservé. |
| `iopb_offset` | `uint16_t` | 102 | `sizeof(tss64_t)` = 104 : aucun bitmap I/O, `in`/`out` interdits en Ring 3. |

**`gdtr_t` / `idtr_t`** — 10 octets, packed : `limit` (`uint16_t`), `base` (`uint64_t`). Chargés par `lgdt`/`lidt`.

**`idt_entry_t`** — 16 octets, packed.

| Champ | Type | Offset | Description |
| :--- | :--- | :--- | :--- |
| `offset_low` | `uint16_t` | 0 | Handler bits 15:0. |
| `selector` | `uint16_t` | 2 | `KERNEL_CS` (0x08) toujours. |
| `ist` | `uint8_t` | 4 | Bits 2:0 = index IST (0 = désactivé). |
| `type_attr` | `uint8_t` | 5 | `0x8E` porte d'interruption DPL 0 ; `0xEF` piège DPL 3 (uniquement `int3`/`int 0x80` si besoin). |
| `offset_mid` | `uint16_t` | 6 | Handler bits 31:16. |
| `offset_high` | `uint32_t` | 8 | Handler bits 63:32. |
| `reserved` | `uint32_t` | 12 | Zéro. |

**`interrupt_frame_t`** — 176 octets, construit par les stubs (`F-024`). Ordre mémoire croissant.

| Champ | Type | Offset | Description |
| :--- | :--- | :--- | :--- |
| `r15`…`rax` | `uint64_t[15]` | 0…112 | Registres généraux poussés par `SAVE_ALL` (ordre exact figé dans `isr_stubs.asm`). |
| `vector` | `uint64_t` | 120 | Numéro de vecteur poussé par le stub. |
| `error_code` | `uint64_t` | 128 | Code d'erreur CPU, 0 si le vecteur n'en fournit pas. |
| `rip`, `cs`, `rflags`, `rsp`, `ss` | `uint64_t` | 136…168 | Cadre poussé par le CPU. |

**`syscall_frame_t`** — 72 octets, rempli par `syscall_entry_asm`.

| Champ | Type | Description |
| :--- | :--- | :--- |
| `number` | `uint64_t` | `RAX` = numéro d'appel. |
| `arg0`…`arg5` | `uint64_t` | `RDI`, `RSI`, `RDX`, `R10`, `R8`, `R9` (ABI System V, `RCX` non utilisé car écrasé par `SYSCALL`). |
| `user_rip` | `uint64_t` | `RCX` sauvegardé. |
| `user_rflags` | `uint64_t` | `R11` sauvegardé. |
| `user_rsp` | `uint64_t` | Pile utilisateur sauvée dans `cpu_local.user_rsp_scratch`. |

**`cpu_local_t`** — 64 octets exactement, `aligned(64)`. Un par CPU, adressé via `GS` (ET-03).

| Champ | Type | Offset | Description |
| :--- | :--- | :--- | :--- |
| `kernel_rsp` | `uint64_t` | 0 | Pile noyau du thread courant. **Écrit à chaque `switch_to`, lu à chaque `syscall`.** |
| `user_rsp_scratch` | `uint64_t` | 8 | `RSP` utilisateur saisi à l'entrée du syscall. |
| `self_ptr` | `uint64_t` | 16 | Adresse de cette structure (retour après `swapgs`). |
| `current` | `uint64_t` | 24 | Pointeur `thread_t` courant. |
| `tss` | `uint64_t` | 32 | Pointeur `tss64_t` de ce CPU. |
| `idle_thread` | `uint64_t` | 40 | Thread idle, jamais détruit. |
| `cpu_index` | `uint32_t` | 48 | Index 0..`MAX_CPUS-1`. |
| `lapic_id` | `uint32_t` | 52 | Identifiant APIC (peut différer de `cpu_index`). |
| `preempt_count` | `uint32_t` | 56 | `>0` ⇒ préemption interdite. |
| `flags` | `uint32_t` | 60 | `CPU_FLAG_*` §3.4. |

Offsets dupliqués en assembleur dans `boot/asm/cpu_offsets.inc` (AR-07) : `CPU_KERNEL_RSP`, `CPU_USER_RSP`, `CPU_SELF`, `CPU_CURRENT`, `CPU_TSS`, `CPU_PREEMPT`.

### 2.2 Mémoire

| Nom | Fichier | Taille / align | Champs | Rôle et invariants |
| :--- | :--- | :--- | :--- | :--- |
| `pmm_state_t` | `kernel/mm/include/pmm.h` | — | `bitmap` (`uint64_t*`), `frame_count`, `free_count`, `lock`, `first_usable`, `last_usable` | État unique du PMM. Bit à 1 = frame occupée. Accès uniquement sous `lock`. |
| `memory_region_t` | `kernel/mm/include/multiboot2.h` | 24 | `base` `u64`, `length` `u64`, `type` `u32` (+pad) | Une entrée de la carte mémoire multiboot2. `type=1` = RAM utilisable. |
| `mb2_info_t` | idem | — | `total_size`, `reserved`, `tags[]` | Vue normalisée de l'info multiboot2 (déjà relogée en mémoire noyau). |
| `mb2_tag_t` | idem | 8 | `type` `u32`, `size` `u32` | En-tête commun, `size` aligné sur 8. |
| `mb2_tag_mmap_t` | idem | — | en-tête + `entry_size`, `entry_version`, `entries[]` | Carte mémoire. |
| `mb2_tag_module_t` | idem | — | `mod_start`, `mod_end`, `string` | Module chargé par GRUB (le pack `.gap` peut arriver ici). |
| `address_space_t` | `kernel/mm/include/vmm.h` | 32 | `root_phys` (`phys_addr_t`), `asid` `u16`, `refcount` `u32`, `vma_list` (`vma_t*`), `lock` | Un par processus. `root_phys` aligné 4 Kio. `refcount` = threads + mappings partagés. |
| `vma_t` | idem | 40 | `start`, `end` (`virt_addr_t`), `flags` `u32`, `next` (`vma_t*`) | Région virtuelle contiguë de même droit. Liste triée, non chevauchante. |
| `heap_block_t` | `kernel/mm/include/heap.h` | 24 | `size` `u64`, `free` `u8`, `pad[7]`, `next` `u64` | Allocateur noyau à liste chaînée, premier bloc aligné 16. |
| `map_request_t` | `kernel/mm/include/vmm.h` | 32 | `virt`, `phys`, `pages`, `flags` | Paramètre de `vmm_map_range`, évite le mapping page par page. |

### 2.3 Exécution et ordonnancement

| Nom | Fichier | Taille / align | Champs | Rôle et invariants |
| :--- | :--- | :--- | :--- | :--- |
| `elf64_header_t` | `kernel/exec/include/elf_loader.h` | 64 | `e_ident[16]`, `e_type`, `e_machine`, `e_version`, `e_entry`, `e_phoff`, `e_shoff`, `e_flags`, `e_ehsize`, `e_phentsize`, `e_phnum`, … | Validé : `EI_CLASS=2`, `e_machine=0x3E`, `e_type=2`. |
| `elf64_phdr_t` | idem | 56 | `p_type`, `p_flags`, `p_offset`, `p_vaddr`, `p_paddr`, `p_filesz`, `p_memsz`, `p_align` | `p_type=1` (`PT_LOAD`) seuls traités. |
| `elf64_note_t` | idem | 12+n | `namesz`, `descsz`, `type`, `name[]`, puis descripteur | Note `.geos.abi`, nom `"GEOS"`. |
| `geos_abi_note_t` | `abi/abi_version.h` | 16 | `magic` `u32` = `0x47454F53`, `abi_version` `u32`, `pointer_size` `u32`, `reserved` `u32` | Refus explicite `GEO_E_ABI` si désaccord (ADR-07). |
| `process_t` | `kernel/exec/include/process.h` | 64 | `pid` `u32`, `state` `u32`, `space` (`address_space_t*`), `threads` (`thread_t*`), `thread_count` `u32`, `exit_code` `i32`, `refcount` `u32`, `lock` | Un seul processus en v1 (le moteur), structure prête pour v2. |
| `thread_t` | `kernel/exec/include/thread.h` | 128, `aligned(64)` | `tid` `u32`, `state` `u32`, `priority` `u8`, `pad[3]`, `quantum` `u32`, `cpu` (`cpu_id_t`), `process` (`process_t*`), `kernel_stack_base` `u64`, `kernel_rsp_saved` `u64`, `user_rsp` `u64`, `fpu_area` `u64` (512 o, aligné 64), `context` (`context_t` @48), `next` (`thread_t*`), `wait_queue` (`wait_queue_t*`) | Champs chauds (`state`, `priority`, `context`) dans les 96 premiers octets (EP-08). `fpu_area` toujours aligné 64 (ET-08). |
| `context_t` | `kernel/sched/include/scheduler.h` | 64, `aligned(16)` | `r15`, `r14`, `r13`, `r12`, `rbp`, `rbx`, `rsp`, `rip` | Exactement ce que `switch_to` sauve/restaure. |
| `runqueue_t` | `kernel/sched/include/runqueue.h` | 528, `aligned(64)` | `bitmap` `u64` (64 priorités), `head[64]` (`thread_t*`), `count` `u32`, `lock` | Une par CPU. `bitmap` non nul ⇒ `bsr` donne la priorité la plus haute en O(1). |
| `ring_queue_t` | `kernel/sched/include/ring_queue.h` | 64, `aligned(64)` | `buffer` `void*`, `capacity` `u32`, `mask` `u32`, `head` `u32` (aligned 64), `tail` `u32`, `elem_size` `u16`, `flags` `u16` | SPSC sans verrou. `capacity` puissance de 2, `head`/`tail` sur lignes de cache séparées (faux partage interdit). |
| `wait_queue_t` | `kernel/sched/include/scheduler.h` | 32 | `head` (`thread_t*`), `count` `u32`, `lock` | Threads bloqués sur un événement. |

### 2.4 Pilotes

| Nom | Fichier | Taille | Champs | Rôle et invariants |
| :--- | :--- | :--- | :--- | :--- |
| `pci_device_t` | `kernel/drivers/io/include/pci.h` | 96 | `bus`, `dev`, `func` (`u8`), `vendor`, `device` (`u16`), `class_code`, `subclass`, `prog_if` (`u8`), `bar[6]` (`pci_bar_t`), `caps` `u32`, `irq_line` `u8` | Une entrée par fonction PCIe découverte. |
| `pci_bar_t` | idem | 24 | `base` `u64`, `size` `u64`, `is_mmio` `u8`, `is_64` `u8`, `index` `u8` | `size` déterminé par écriture de tous les bits à 1 puis lecture. |
| `acpi_rsdp_t` | `kernel/drivers/io/include/acpi.h` | 36 | `signature[8]`, `checksum`, `oem_id[6]`, `revision`, `rsdt_addr` `u32`, `length` `u32`, `xsdt_addr` `u64`, `ext_checksum` | Vérifier les deux sommes de contrôle avant tout usage. |
| `acpi_madt_t` | idem | 44+n | `header`, `lapic_addr` `u32`, `flags` `u32`, `entries[]` | Source unique des LAPIC/IOAPIC/overrides. |
| `madt_lapic_t` | idem | 8 | `type`=`0`, `length`, `acpi_id` `u8`, `apic_id` `u8`, `flags` `u32` | `flags bit0` = activable. |
| `madt_ioapic_t` | idem | 12 | `type`=`1`, `length`, `id` `u8`, `reserved`, `address` `u32`, `gsi_base` `u32` | Base MMIO de l'IOAPIC. |
| `madt_iso_t` | idem | 10 | `type`=`2`, `length`, `bus`, `source` `u8`, `gsi` `u32`, `flags` `u16` | Override IRQ → GSI, à appliquer dans `ioapic_route`. |
| `nvme_controller_t` | `kernel/drivers/io/include/nvme.h` | 256, `aligned(64)` | `bar` (`volatile uint8_t*`), `cap` `u64`, `dstrd` `u8`, `queues` (`nvme_queue_t*`), `queue_count` `u32`, `next_cid` `u16`, `lock` | Un contrôleur v1. Toutes les écritures de porte-cloche hors verrou si une file par cœur. |
| `nvme_queue_t` | idem | 64 | `sq` (`nvme_sqe_t*`), `cq` (`nvme_cqe_t*`), `sq_phys`, `cq_phys`, `qid` `u16`, `depth` `u16`, `sq_tail` `u16`, `cq_head` `u16`, `phase` `u8` | `depth` = `min(CAP.MQES+1, 1024)`. `phase` bascule à chaque tour de file. |
| `nvme_sqe_t` | idem | 64, packed | `cdw0` (`opcode|fuse|psdt|cid`), `nsid`, `rsvd`, `mptr`, `prp1`, `prp2`, `cdw10..15` | `prp1` 4 Kio aligné ou offset inclus (PRP). |
| `nvme_cqe_t` | idem | 16, packed | `dw0`, `dw1`, `sq_head`, `sq_id`, `cid`, `status` (bit 0 = phase) | `status >> 1` = code ; `SC` non nul ⇒ erreur, remonter `GEO_E_IO`. |
| `nvme_prp_list_t` | idem | 4096 | `entries[512]` (`u64`) | Liste pour les transferts > 2 pages. |
| `hda_controller_t` | `kernel/drivers/audio/hda/include/hda.h` | 128 | `bar` `volatile u8*`, `codec_mask` `u16`, `corb` (`u32*`), `rirb` (`u64*`), `corb_wp`, `rirb_rp` `u16`, `lock` | CORB/RIRB alignés 128 octets (ET-08). |
| `hda_stream_t` | idem | 96, `aligned(128)` | `index` `u8`, `bar` `volatile u8*`, `bdle` (`hda_bdle_t*`), `bdle_phys` `u64`, `entries` `u16`, `position` `u32`, `running` `u8` | Un flux par canal. `bdle` 128 octets aligné, 256 entrées max. |
| `hda_bdle_t` | idem | 16, packed | `address` `u64` (128 o aligné), `length` `u32`, `ioc` `u32` (bit 0) | `length` multiple de la taille de trame. |
| `gpu_device_t` | `kernel/drivers/gpu/include/gpu.h` | 64 | `bar0` `volatile u8*`, `vram_base` (`virt_addr_t`), `vram_size` `u64`, `ring` (`gpu_ring_t*`), `irq_vector` `u8`, `lock` | BAR `UC`, aperture VRAM `WC` (ET-06). Annexe GPU obligatoire avant M5 (ADR-10). |
| `gpu_ring_t` | idem | 64, `aligned(64)` | `commands` (`gpu_command_t*`), `phys` `u64`, `capacity` `u32`, `head` `u32`, `tail` `u32`, `fence_seq` `u64`, `waiters` (`wait_queue_t*`) | Anneau producteur unique (noyau), consommation device. |
| `gpu_command_t` | idem | 32, packed | `opcode` `u8`, `flags` `u8`, `length` `u16`, `seq` `u32`, `payload[20]` | Taille fixe ⇒ indexation par décalage, aucun parsing. |
| `gpu_fence_t` | idem | 16 | `seq` `u64`, `completed` `u64` | Comparaison monotone, jamais de boucle sur le device sans borne. |
| `ps2_state_t` | `kernel/drivers/io/include/ps2.h` | 16 | `buffer[8]`, `head`, `tail`, `enabled` | Buffer circulaire rempli par IRQ 1/12. |
| `serial_port_t` | `kernel/drivers/io/include/serial.h` | 32 | `base` `u16`, `initialized` `u8`, `lock` | COM1 par défaut, 115200 8N1. |

### 2.5 Chemin partagé (fastpath)

| Nom | Fichier | Taille | Champs | Rôle et invariants |
| :--- | :--- | :--- | :--- | :--- |
| `fastpath_ring_t` | `fastpath/include/fastpath_audio.h` | 128, `aligned(64)` | `buffer` `void*`, `capacity` `u32`, `mask` `u32`, `producer` `u32` (aligned 64), `consumer` `u32`, `overflow_count` `u64`, `elem_size` `u16` | SPSC, une seule ligne de cache modifiée par côté. Aucune mémoire noyau, mappée dans les deux espaces (ADR-08). |
| `fastpath_audio_batch_t` | idem | 32 | `ring_head` `u32`, `ring_tail` `u32`, `frame_count` `u32`, `format` `u32`, `stream` `u8`, `pad[3]`, `flags` `u32` | Décrit un lot, pas des échantillons : le noyau relit l'anneau. |
| `fastpath_gpu_batch_t` | `fastpath/include/fastpath_gpu.h` | 32 | `cmd_head` `u32`, `cmd_tail` `u32`, `cmd_count` `u32`, `fence_seq` `u64`, `flags` `u32` | Un lot = une soumission = un syscall (EP-09). |
| `audio_format_t` | `fastpath/include/fastpath_audio.h` | 8 | `rate` `u32`, `channels` `u8`, `bits` `u8`, `pad[2]` | 48 kHz / 2 canaux / 16 bits en v1. |

### 2.6 Frontière ABI

| Nom | Fichier | Taille | Champs | Rôle |
| :--- | :--- | :--- | :--- | :--- |
| `geos_syscall_args_t` | `abi/syscall_abi.h` | 48 | `arg0`…`arg5` `uint64_t` | Entrée générique, jamais interprétée avant le dispatch. |
| `geos_syscall_result_t` | idem | 16 | `status` `geos_status_t`, `value` `uint64_t` | Sortie : statut + valeur. `status != GEO_OK` ⇒ `value` non défini. |
| `geos_read_async_args_t` | idem | 32 | `offset` `u64`, `length` `u32`, `dst_handle` `u32`, `flags` `u32`, `reserved` `u32` | Lecture dans un buffer déjà enregistré, jamais d'adresse brute. |
| `geos_gpu_submit_args_t` | idem | 24 | `cmd_head`, `cmd_tail`, `fence_seq` `u64` | Référence un lot déjà écrit dans l'anneau partagé. |
| `geos_audio_submit_args_t` | idem | 24 | `ring_head`, `ring_tail`, `stream` `u8`, `pad[7]` | Idem côté audio. |
| `geos_thread_args_t` | idem | 32 | `entry` `u64`, `stack_size` `u32`, `priority` `u8`, `cpu_affinity` `u8`, `pad[2]`, `name[16]` | Création de worker, espace partagé. |
| `geos_frame_stats_t` | idem | 32 | `frame_index` `u64`, `dt_tsc` `u64`, `gpu_wait_tsc` `u64`, `syscalls` `u32` | Renvoyé par `SYS_CLOCK`, alimente EP-02/EP-05. |
| `geos_pack_header_t` | `abi/asset_pack.h` | 64, `aligned(64)` | `magic` `u32` = `0x47415031`, `version` `u16`, `entry_count` `u32`, `index_offset` `u64`, `data_offset` `u64`, `data_size` `u64`, `flags` `u32`, `reserved[5]` | En-tête du pack `.gap`, mappé RO. |
| `geos_asset_entry_t` | idem | 40 | `id` `u32`, `offset` `u64`, `size` `u64`, `flags` `u32`, `alignment` `u32`, `name_offset` `u32`, `reserved` `u32` | Index trié par `id`, recherche binaire. |

### 2.7 Moteur (userland)

| Nom | Fichier | Champs | Rôle et invariants |
| :--- | :--- | :--- | :--- |
| `engine_config_t` | `userland/engine/include/game_engine_app.hpp` | `width`, `height` `u32`, `target_fps` `u32`, `worker_count` `u8`, `pack_path` `const char*`, `flags` `u32` | Figé au démarrage, jamais modifié ensuite. |
| `frame_stats_t` | idem | `frame_index` `u64`, `dt_ms` `f64`, `cpu_cycles` `u64`, `gpu_wait_cycles` `u64`, `jobs_executed` `u32` | Écrit par le thread principal seulement. |
| `job_t` | `userland/engine/include/task_job_graph.hpp` | `fn` (`job_fn_t`), `arg` `void*`, `state` `u8`, `priority` `u8`, `dep_count` `u16`, `deps[4]` `u16`, `next` `job_t*` | Un job = une tâche précise (EC-05). Aucune allocation à l'exécution. |
| `job_graph_t` | idem | `jobs` (`job_t*`), `capacity` `u32`, `count` `u32`, `ready_masks` `u64*`, `completed` `u32`, `mutex` | Graphe construit une fois, exécuté N fois sans modification. |
| `render_pass_t` | `userland/engine/include/render_graph_pipeline.hpp` | `id` `u16`, `pipeline` `u16`, `inputs[4]` `u16`, `outputs[2]` `u16`, `flags` `u32`, `cmd_offset` `u32` | `cmd_offset` pointe dans le lot GPU préassemblé. |
| `render_graph_t` | idem | `passes` (`render_pass_t*`), `count` `u32`, `frame_index` `u64`, `dirty` `u8` | Reconstruit seulement si `dirty`, sinon réutilisé tel quel. |
| `asset_handle_t` | `userland/engine/include/asset_stream_manager.hpp` | `entry` (`geos_asset_entry_t*`), `data` `const void*`, `size` `u64`, `state` `u8`, `refcount` `u16`, `pending_offset` `u64` | `state` = IDLE/LOADING/READY/FAILED. Mappé RO ⇒ jamais libéré pendant l'usage. |
| `pool_t` | `lib/geosrt/include/memory.h` | `block` `void*`, `block_size` `u32`, `chunk_size` `u32`, `free_list` `void*`, `used` `u32` | Free-list intrusive, aucune métadonnée hors du pool. |

---

## 3. Constantes, énumérations et tables

### 3.1 Segmentations et privilèges

| Constante | Valeur | Fichier | Note |
| :--- | :--- | :--- | :--- |
| `KERNEL_CS` | `0x08` | `boot/asm/gdt_selectors.inc` | Index 1, DPL 0, `access 0x9A`, `gran 0x20`. |
| `KERNEL_DS` | `0x10` | idem | Index 2, `access 0x92`. |
| `USER_DS` | `0x18` | idem | Index 3, DPL 3 — **doit précéder** `USER_CS`. |
| `USER_CS` | `0x20` | idem | Index 4, `access 0xFA`, `gran 0x20`. |
| `TSS_SEL` | `0x28` | idem | Descripteur 16 octets, index 5-6. |
| `RPL_USER` | `3` | idem | Sélecteurs Ring 3 effectifs : `0x1B` et `0x23`, jamais écrits en dur ailleurs. |
| `MAX_CPUS` | `32` | `kernel/include/kernel/kernel_main.h` | Dimensionne `cpu_local`, TSS, runqueues. |

### 3.2 Codes de statut (`abi/status.h`)

`GEO_OK=0`, `GEO_E_INVAL=-1` (argument invalide), `GEO_E_NOMEM=-2`, `GEO_E_FAULT=-3` (pointeur utilisateur invalide), `GEO_E_IO=-4`, `GEO_E_TIMEOUT=-5`, `GEO_E_ABI=-6` (binaire incompatible), `GEO_E_BUSY=-7`, `GEO_E_PERM=-8`, `GEO_E_NODEV=-9`, `GEO_E_NOSYS=-10` (appel inconnu).

### 3.3 Pagination

| Constante | Valeur | Note |
| :--- | :--- | :--- |
| `PG_PRESENT` | `1 << 0` | |
| `PG_RW` | `1 << 1` | |
| `PG_USER` | `1 << 2` | `US` |
| `PG_PWT` | `1 << 3` | |
| `PG_PCD` | `1 << 4` | |
| `PG_ACCESSED` | `1 << 5` | |
| `PG_DIRTY` | `1 << 6` | |
| `PG_PAT` | `1 << 7` (PTE) / `1 << 12` (PDE/PDPTE) | Sélection `PA4` pour `WC`. |
| `PG_GLOBAL` | `1 << 8` | |
| `PG_NX` | `1ULL << 63` | |
| `PG_HUGE` | `1 << 7` (`PDE.PS`) | 2 Mio par PDE, 1 Gio par PDPTE. |
| `PG_ADDR_MASK` | `0x000FFFFFFFFFF000ULL` | 4 Kio. |
| `PAGE_SIZE` | `0x1000` | |
| `HUGE_2M` | `0x200000` | |
| `HUGE_1G` | `0x40000000` | |
| `KERNEL_BASE` | `0xFFFFFFFF80000000` | Image noyau (ADR-02). |
| `DIRECT_MAP_BASE` | `0xFFFF800000000000` | Map physique directe. |
| `PML4E_COUNT` | `512` | Index virtuel `(va >> 39) & 0x1FF`. |
| `USER_ADDR_MAX` | `0x00007FFFFFFFFFFF` | Plus haute adresse canonique utilisateur. |

**Drapeaux logiciels `page_flags_t`** : `VMM_READ=1<<0`, `VMM_WRITE=1<<1`, `VMM_EXEC=1<<2`, `VMM_USER=1<<3`, `VMM_GLOBAL=1<<4`, `VMM_MMIO=1<<5`, `VMM_WC=1<<6`, `VMM_HUGE=1<<7`. Traduction unique dans `vmm_flags_to_entry` (§4).

### 3.4 MSR, CR et CPU

| Nom | Adresse / bit | Fichier |
| :--- | :--- | :--- |
| `MSR_EFER` | `0xC0000080` | `kernel/arch/x86_64/include/cpu.h` |
| `MSR_STAR` | `0xC0000081` | idem |
| `MSR_LSTAR` | `0xC0000082` | idem |
| `MSR_FMASK` | `0xC0000084` | idem |
| `MSR_FS_BASE` | `0xC0000100` | idem |
| `MSR_GS_BASE` | `0xC0000101` | idem |
| `MSR_KERNEL_GS_BASE` | `0xC0000102` | idem |
| `MSR_TSC_AUX` | `0xC0000103` | idem |
| `MSR_APIC_BASE` | `0x0000001B` | idem |
| `MSR_PAT` | `0x00000277` | idem |
| `MSR_TSC_DEADLINE` | `0x000006E0` | idem |
| `MSR_TSC` | `0x00000010` | idem |
| `EFER_SCE/LME/LMA/NXE` | bits `0/8/10/11` | idem |
| `CR0_PE/MP/EM/TS/NE/WP` | bits `0/1/2/3/5/16` | idem |
| `CR4_PAE/PGE/OSFXSR/OSXMMEXCPT/UMIP/LA57/OSXSAVE/SMEP/SMAP/PCIDE` | bits `5/7/9/10/11/12/18/20/21/17` | idem |
| `STAR_VALUE` | `(0x10ULL << 48) \| (0x08ULL << 32)` | `syscall_gateway.c` |
| `FMASK_VALUE` | `0x200` (`IF`) \| `0x400` (`DF`) = `0x600` | idem |
| `PAT_WB/WT/UC_MINUS/UC/WC` | `0x06/0x04/0x07/0x00/0x01` | `cpu.h` |
| `CPU_FLAG_BSP` / `CPU_FLAG_ONLINE` / `CPU_FLAG_IDLE` | `1<<0` / `1<<1` / `1<<2` | `cpu_local.c` |

### 3.5 Vecteurs

| Nom | Valeur | Note |
| :--- | :--- | :--- |
| `VEC_DE`…`VEC_XM` | `0..19` | Exceptions CPU réservées (`#PF`=14, `#GP`=13, `#DF`=8). |
| `VEC_TIMER` | `0x40` | TSC-deadline LAPIC. |
| `VEC_NVME` | `0x41` | MSI-X file de complétion. |
| `VEC_GPU` | `0x42` | Fence. |
| `VEC_AUDIO` | `0x43` | IOC de flux. |
| `VEC_IPI_RESCHED` | `0x50` | Réveil d'un autre CPU (v2). |
| `VEC_IPI_TLB` | `0x51` | Invalidation distante (v2). |
| `VEC_SPURIOUS` | `0xFF` | SVR. |
| `VEC_COUNT` | `256` | Taille IDT. |

### 3.6 Appels système (`abi/syscall_numbers.h`)

| Numéro | Nom | Arguments | Retour |
| :--- | :--- | :--- | :--- |
| `0` | `SYS_NULL` | — | `dt_tsc` (mesure EP-02). |
| `1` | `SYS_YIELD` | — | `GEO_OK`. |
| `2` | `SYS_EXIT` | `code` | ne retourne pas. |
| `3` | `SYS_READ_ASYNC` | `geos_read_async_args_t*` | identifiant de requête. |
| `4` | `SYS_GPU_SUBMIT` | `geos_gpu_submit_args_t*` | `fence_seq`. |
| `5` | `SYS_AUDIO_SUBMIT` | `geos_audio_submit_args_t*` | `GEO_OK`. |
| `6` | `SYS_THREAD_CREATE` | `geos_thread_args_t*` | `tid`. |
| `7` | `SYS_THREAD_EXIT` | — | ne retourne pas. |
| `8` | `SYS_MAP_PACK` | `path_offset` | adresse de mapping RO. |
| `9` | `SYS_CLOCK` | `geos_frame_stats_t*` | `GEO_OK`. |
| `MAX_SYSCALL` | `16` | Table dimensionnée, entrées libres refusées par `GEO_E_NOSYS`. |

### 3.7 Pilotes

| Constante | Valeur | Fichier |
| :--- | :--- | :--- |
| `NVME_CAP/MQES/DSTRD` | `0x00` / bits `15:0` / bits `35:32` | `nvme.h` |
| `NVME_CC/CSTS/AQA/ASQ/ACQ` | `0x14` / `0x1C` / `0x24` / `0x28` / `0x30` | idem |
| `NVME_CC_EN/IOSQES/IOCQES` | bit 0 / `6` / `4` | idem |
| `NVME_CSTS_RDY` | bit 0 | idem |
| `NVME_DOORBELL_SQ(qid)` | `0x1000 + (2*qid)*(4 << DSTRD)` | idem |
| `NVME_QUEUE_DEPTH` | `min(CAP.MQES+1, 1024)` | idem |
| `HDA_GCAP/GCTL/STATESTS/INTCTL` | `0x00 / 0x08 / 0x0E / 0x20` | `hda.h` |
| `HDA_CORBLBASE/CORBWP/CORBCTL` | `0x40 / 0x48 / 0x4C` | idem |
| `HDA_RIRBLBASE/RIRBWP/RIRBCTL` | `0x50 / 0x58 / 0x5C` | idem |
| `HDA_SD_BASE` | `0x80`, pas `0x20` | idem |
| `HDA_RESET_US` | `521` | Délai obligatoire post-`CRST` (ET-09). |
| `GPU_CMD_CAPACITY` | `1024` | `gpu.h` |
| `PCI_ECAM_ADDR(b,d,f,o)` | `MCFG + (b<<20) \| (d<<15) \| (f<<12) \| o` | `pci.h` |
| `PCI_CMD_MEM/BUSMASTER/INTX` | bits `1/2/10` | idem |

### 3.8 Ordonnancement, files et limites

| Constante | Valeur | Note |
| :--- | :--- | :--- |
| `PRIO_IDLE / PRIO_NORMAL / PRIO_ENGINE` | `0 / 96 / 127` | Le moteur est le plus prioritaire (ADR-04), jamais préempté sauf `SYS_YIELD`. |
| `QUANTUM_TICKS` | `4` | Fenêtre de préemption des threads normaux. |
| `MAX_PRIORITIES` | `128` | Deux `u64` de bitmap si nécessaire ; v1 = `u64` sur 64 niveaux, `PRIO_ENGINE=63`. |
| `THREAD_KSTACK_SIZE` | `16384` | 4 pages, aligné 16. |
| `IST_STACK_SIZE` | `8192` | Une par exception d'urgence. |
| `USER_STACK_SIZE` | `1048576` | 256 pages + 1 garde. |
| `RING_CAPACITY_AUDIO/GPU` | `256 / 1024` | Puissances de 2, `mask = capacity-1`. |
| `MAX_THREADS` | `64` | Workers moteur inclus. |
| `LOG_RING_SIZE` | `65536` | Buffer de trace pour `panic`. |

### 3.9 Budgets (référence, non contraignants à la compilation)

`SYSCALL_BUDGET_CYCLES=400`, `IRQ_LATENCY_TARGET_NS=2000`, `FRAME_JITTER_TARGET_NS=100000`, `HANDLER_MAX_NS=10000`. Utilisés par les compteurs de §5, jamais comme temporisation.

---

## 4. Fonctions auxiliaires (traduction, pas d'E/S)

| Nom | Fichier | Rôle |
| :--- | :--- | :--- |
| `vmm_flags_to_entry(flags)` | `kernel/mm/vmm.c` | Seul endroit qui traduit `page_flags_t` en bits `page_entry_t` (§3.3, ET-05). Retourne `0` pour `VMM_WRITE` sans `VMM_READ` (combinaison refusée). |
| `entry_to_flags(entry)` | idem | Sens inverse, pour `vmm_unmap` et le débogage. |
| `phys_to_virt(phys)` | `kernel/mm/vmm.c` | `DIRECT_MAP_BASE + phys`, une seule ligne, aucune vérification (usage interne). |
| `virt_to_phys(space, virt)` | idem | Parcours des 4 niveaux, retourne `GEO_E_FAULT` si non mappé. |
| `align_up(v, a)` / `align_down(v, a)` | `kernel/include/kernel/port.h` | Macros, `a` puissance de 2 obligatoire. |

---

## 5. Fonctions, procédures et macros — plan de création

Colonne **Contexte** : `A` assembleur, `B` boot, `K` noyau préemptible, `NP` noyau non préemptible, `I` handler, `U` Ring 3.
Colonne **Erreurs** : codes de `geos_status_t` possibles ; `—` = ne peut pas échouer.

### 5.1 Boot et assembleur (`boot/asm/`)

| ID | Fonction / signature | Fichier | Ctx | Rôle et contrat | Erreurs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-001 | `_start` | `boot.asm` | A/B | Point d'entrée GRUB. `cli`, `cld`, masque le PIC 8259 (`out 0xA1/0x21, 0xFF`), vérifie `0x36D76289` en `EAX` (**magic multiboot2**), installe une pile temporaire, passe `EBX` à la suite. Post : jamais de retour. | halt si magic invalide |
| F-002 | `enable_sse` | idem | A | `CR0.EM=0`, `CR0.MP=1`, `CR0.NE=1`, `CR4.OSFXSR=1`, `CR4.OSXMMEXCPT=1`. Pré : mode protégé. | — |
| F-003 | `build_page_tables` | `paging.asm` | A | Construit PML4/PDPT/PD statiques `aligned(4096)` : identité 0–1 Gio en pages 2 Mio, map directe, noyau higher-half. Aucune allocation (les tables sont en `.bss`). | — |
| F-004 | `enable_long_mode` | idem | A | `CR4.PAE=1`, `EFER.LME\|NXE=1`, `CR0.PG\|WP=1`, puis `lgdt` et far jump vers `KERNEL_CS` sur une adresse **canonique** (PC-03). | — |
| F-005 | `load_gdt` (`gdtr_t*`) | `gdt.asm` | A | `lgdt`, recharge `CS` par far jump puis `DS/ES/SS` à `KERNEL_DS`. | — |
| F-006 | `kernel_entry_asm` | `kernel_entry.asm` | A | Après Long Mode : `ESP` → pile noyau, `call kernel_main` avec `RDI`=`mb2_info`. Ne revient pas. | — |
| F-007 | `load_idt` (`idtr_t*`) | `isr_stubs.asm` ou `gdt.asm` | A | `lidt`. | — |
| F-008 | `load_tr` | idem | A | `ltr` avec `TSS_SEL`, active la TSS pour `RSP0`/IST. | — |
| F-009 | `enter_ring3_iretq(entry, user_rsp)` | `transition.asm` | A | Empile `SS=0x1B`, `RSP`, `RFLAGS=0x202`, `CS=0x23`, `RIP`; `swapgs`; `iretq`. Pré : `user_rsp` aligné 16, `entry` canonique. | #GP si sélecteur/DPL incorrect |
| F-010 | `syscall_entry_asm` | idem | A | `swapgs`, sauve `RSP` utilisateur, charge `kernel_rsp` depuis `[gs:0]`, pousse `R11`/`RCX`, appelle `syscall_dispatch`, restaure, `swapgs`, `o64 sysret` (**PC-02**). | — |
| F-011 | `switch_to(context_t* prev, context_t* next)` | `switch.asm` | A | Sauve `r15/r14/r13/r12/rbp/rbx/rsp/rip` dans `prev`, charge `next`. Met `RSP=SYS_ARG1` de `next` puis `ret`. Pré : préemption désactivée, pile noyau valide. | — |
| F-012 | `read_cr3` / `write_cr3` | `cpu.asm` | A | Accès `CR3` (avec `PCID` dans les bits 11:0). | — |
| F-013 | `flush_tlb(asid)` | idem | A | `invpcid` si `PCIDE`, sinon `mov cr3`. | — |

### 5.2 Noyau : démarrage et infrastructure (`kernel/`)

| ID | Fonction / signature | Fichier | Ctx | Rôle et contrat | Erreurs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-014 | `geos_status_t kernel_main(mb2_info_t*)` | `kernel_main.c` | B/K | Orchestre EF-01 en 8 étapes, dans l'ordre exact de la fiche §5. Chaque étape retourne un statut propagé ; toute erreur ⇒ `panic` avec étape en clair. | `GEO_E_NOMEM`, `GEO_E_ABI` |
| F-015 | `void serial_init(uint16_t base)` | `drivers/io/serial.c` | B | COM1 115200 8N1, FIFO activé. Idempotent. | — |
| F-016 | `void serial_write(const char*)` | idem | B/K/I | Écriture bloquante par polling de `LSR.5`. **IRQ-safe**, sans verrou (un seul CPU en v1). | — |
| F-017 | `void serial_write_hex(uint64_t)` / `serial_write_dec(uint64_t)` | idem | B/K | Formatage minimal pour la trace de boot et les dumps. | — |
| F-018 | `void serial_panic_dump(void)` | idem | K | Vide le ring de log `LOG_RING_SIZE` vers le port série. Appelé uniquement depuis `panic`. | — |
| F-019 | `void cpu_local_init(cpu_id_t)` | `arch/x86_64/cpu_local.c` | B | Remplit `cpu_local[0..63]` (champs de §2.1), `self_ptr`, `cpu_index`, `lapic_id`, `preempt_count=0`. Écrit `GS_BASE` et `KERNEL_GS_BASE` **identiques** au boot (pas de distinction tant que Ring 3 n'est pas atteint). | — |
| F-020 | `cpu_local_t* cpu_current(void)` | idem | K/I | `mov %gs:CPU_SELF` ; jamais `nullptr` après F-019. | — |
| F-021 | `void gdt_init(void)` | `arch/x86_64/gdt_tss.c` | B | Construit les 6 descripteurs de ET-02 **en dur**, `lgdt`, recharge `CS`/`DS/ES/SS`. Pré : `gdt_selectors.inc` est la seule source des valeurs (AR-07). | — |
| F-022 | `void tss_init(cpu_id_t)` | idem | B | Zéro la TSS du CPU, `iopb_offset = 104`, écrit le descripteur dans les slots `0x28`/`0x30`, `ltr`. | — |
| F-023 | `void tss_set_rsp0(cpu_id_t, uint64_t)` | idem | K/NP | Réécrit `tss.rsp0`. **Appelée à chaque `switch_to` (PC-13)**, jamais ailleurs. | — |
| F-024 | `void tss_set_ist(uint8_t idx, uint64_t top)` | idem | B | `IST1`=`#DF`, `IST2`=`NMI`, `IST3`=`#MC`. Un index hors 1..7 est refusé par `GEOS_ASSERT`. | — |
| F-025 | `void idt_init(void)` | `interrupts/idt.c` | B | 256 entrées, `type_attr 0x8E`, `IST1` sur vecteur 8, `IST2` sur 2, `IST3` sur 18, `lidt`. | — |
| F-026 | `void idt_set_gate(uint8_t vec, void* handler, uint8_t dpl, uint8_t ist)` | idem | B/K | Installe une porte. `dpl` doit valoir 0 pour tout vecteur matériel (PC-06) ; `GEOS_ASSERT` sinon. | — |
| F-027 | `void isr_register(uint8_t vec, irq_handler_t)` | `interrupts/isr_dispatch.c` | B | Table `g_irq_handlers[256]`, refuse l'écrasement d'un vecteur déjà pris (`GEO_E_BUSY`). | `GEO_E_BUSY` |
| F-028 | `void isr_dispatch(interrupt_frame_t*)` | idem | I | Appelle le handler enregistré, sinon trace + `EOI`. **N'active jamais les interruptions** pendant le handler (EP-08, PC-14). | — |
| F-029 | `void isr_panic(interrupt_frame_t*)` | idem | I | Dump registres, `CR2` pour `#PF`, ring de log, arrêt de tous les CPU par IPI/NMI. | — |
| F-030 | `void lapic_init(void)` | `interrupts/lapic.c` | B | `IA32_APIC_BASE.AE=1`, `SVR=0x1FF`, `TPR=0`, désactive LVT inutilisés. | — |
| F-031 | `void lapic_eoi(void)` | idem | I | Écriture `0` en `0x0B0`. Appelée **après** le handler, jamais avant. | — |
| F-032 | `void lapic_arm_deadline(uint64_t tsc)` | idem | K/NP | Écrit `IA32_TSC_DEADLINE` ; `0` désarme. Pré : `CR4.TSD=0`, TSC calibré (EF-13). | — |
| F-033 | `void lapic_send_ipi(cpu_id_t, uint8_t vec)` | idem | K | ICR `Fixed`, `Physical`, `assert`. Pré : cible `ONLINE`. Utilisé à partir de v2. | — |
| F-034 | `void ioapic_init(uint32_t mmio, uint32_t gsi_base)` | `interrupts/ioapic.c` | B | Table de redirection à `masked`, `IOREDTBL` 64 bits, `level`/`edge` par défaut. | — |
| F-035 | `void ioapic_route(uint8_t irq, uint8_t vec, cpu_id_t)` | idem | B/K | Applique les overrides `MADT` (`madt_iso_t`), écrit destination + vecteur, désactive le masque en dernier. | — |
| F-036 | `geos_status_t acpi_parse_rsdp(uint64_t rsdp_phys)` | `drivers/io/acpi.c` | B | Vérifie les deux `checksum`, choisit XSDT si `revision >= 2`. | `GEO_E_INVAL` |
| F-037 | `void acpi_madt_foreach(acpi_entry_cb_t, void*)` | idem | B | Itère les entrées MADT en filtrant les types 0/1/2. | — |
| F-038 | `void panic(const char* msg)` | `kernel_main.c` | K/I | `cli`, trace, dump série, `hlt` en boucle. **Ne retourne jamais** : signature `noreturn`. | — |
| F-039 | `void log_push(const char* msg)` | idem | K/I | Écrit dans le ring `LOG_RING_SIZE` sans verrou (écrivain unique par CPU, index atomique). | — |

### 5.3 Mémoire

| ID | Fonction / signature | Fichier | Ctx | Rôle et contrat | Erreurs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-040 | `geos_status_t pmm_init(mb2_info_t*)` | `mm/pmm.c` | B | Construit le bitmap depuis `mb2_tag_mmap_t`, réserve tout ce qui est hors type 1, réserve le noyau et les modules. Post : `free_count` exact. | `GEO_E_INVAL` |
| F-041 | `phys_addr_t pmm_alloc_frame(void)` | idem | K/NP | Première frame libre via `bsf` sur le bitmap. Retourne `0` si épuisé (`0` n'est jamais une frame valide). | — |
| F-042 | `phys_addr_t pmm_alloc_contiguous(uint32_t count)` | idem | K/NP | Scanne `count` bits consécutifs nuls. Utilisé pour les files NVMe et les BDL. | — |
| F-043 | `void pmm_free_frame(phys_addr_t)` | idem | K/NP | Remet le bit à 0 ; refuse une adresse non alignée ou déjà libre (`GEOS_ASSERT`). | — |
| F-044 | `void pmm_reserve(phys_addr_t base, uint64_t len)` | idem | B | Marque une plage occupée (noyau, modules, MMIO). | — |
| F-045 | `geos_status_t vmm_init(void)` | `mm/vmm.c` | B | Adopte les tables de boot, installe la map directe, mappe les BAR en `UC` (ET-06), passe `CR0.WP=1`, `SMEP`, `SMAP`, `UMIP`. | `GEO_E_NOMEM` |
| F-046 | `address_space_t* vmm_new_space(void)` | idem | K | Alloue un PML4 + copie les entrées noyau (map directe et image sont globales). Post : `asid` unique, `refcount=1`. | — |
| F-047 | `void vmm_destroy_space(address_space_t*)` | idem | K | Libère les tables non partagées, rend l'`asid`, `refcount--`. N'appelle jamais `pmm_free_frame` sur une frame `GLOBAL`. | — |
| F-048 | `asid_t vmm_alloc_asid(void)` | idem | K/NP | Compteur croissant modulo `MAX_ASID`, réutilisation après `invpcid` ciblé. | — |
| F-049 | `geos_status_t vmm_map(address_space_t*, virt_addr_t, phys_addr_t, page_flags_t)` | idem | K/NP | Mappe **une** page 4 Kio. Refuse une adresse non canonique, un chevauchement de VMA, une combinaison `W` sans `R`. | `GEO_E_INVAL`, `GEO_E_NOMEM` |
| F-050 | `geos_status_t vmm_map_huge(address_space_t*, virt, phys, page_flags_t, uint8_t level)` | idem | K/NP | `level=2` ⇒ 2 Mio, `level=3` ⇒ 1 Gio. Alignement physique **et** virtuel vérifié (ET-08). `VMM_USER` interdit sur une Huge Page en v1. | `GEO_E_INVAL` |
| F-051 | `geos_status_t vmm_map_mmio(virt, phys, uint64_t len, geo_bool_t wc)` | idem | B | Mappe des BAR : toujours `UC` sauf `wc=1` qui programme `PAT PA4=0x01` et pose `PG_PAT` (ET-06). Jamais `VMM_USER`. | `GEO_E_INVAL` |
| F-052 | `geos_status_t vmm_map_range(address_space_t*, map_request_t*)` | idem | K | Boucle de F-049 ou F-050 selon `pages`, refuse un `pages == 0`. | idem |
| F-053 | `geos_status_t vmm_unmap(address_space_t*, virt, uint64_t pages)` | idem | K/NP | Remet les PTE à 0, `invlpg` si l'espace est actif, met à jour la VMA. | `GEO_E_FAULT` |
| F-054 | `void vmm_switch(address_space_t*)` | idem | K/NP | `CR3 = root \| asid` avec `PCIDE`; conserve les entrées `GLOBAL`. Pré : préemption désactivée. | — |
| F-055 | `void vmm_invalidate(virt_addr_t, uint64_t pages)` | idem | K/NP | `invlpg` par page, ou `invpcid` par plage. | — |
| F-056 | `geos_status_t uaccess_copy_from(void* dst, const void* user_src, uint64_t len)` | `mm/uaccess.c` | K/NP | Vérifie `user_src+len <= USER_ADDR_MAX` et l'absence de wrap, puis `stac` / copie / `clac` (**PC-04**). Toute faute est convertie en `GEO_E_FAULT` via une table de reprise `#PF`. | `GEO_E_FAULT`, `GEO_E_INVAL` |
| F-057 | `geos_status_t uaccess_copy_to(void* user_dst, const void* src, uint64_t len)` | idem | K/NP | Symétrique, mêmes garanties. | idem |
| F-058 | `void* kmalloc(uint64_t size)` | `mm/heap.c` | K/NP | Premier bloc libre suffisant, `align_up(16)`. Retourne `nullptr` si aucun bloc. | — |
| F-059 | `void kfree(void* ptr)` | idem | K/NP | Marque libre, fusionne avec le suivant et le précédent si adjacents. `ptr == nullptr` est un no-op. | — |

### 5.4 Ordonnancement

| ID | Fonction / signature | Fichier | Ctx | Rôle et contrat | Erreurs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-060 | `void runqueue_init(runqueue_t*)` | `sched/runqueue.c` | B | `bitmap=0`, `count=0`, verrou libre. | — |
| F-061 | `void runqueue_push(runqueue_t*, thread_t*)` | idem | K/NP | Insertion en tête de la priorité, `bitmap \|= 1<<prio`. Pré : thread non déjà en file. | — |
| F-062 | `thread_t* runqueue_pop_highest(runqueue_t*)` | idem | K/NP | `bsr` sur `bitmap`, dépile la tête. Retourne `nullptr` si vide (l'appelant choisit l'idle). | — |
| F-063 | `geos_status_t scheduler_init(cpu_id_t)` | `sched/scheduler.c` | B | Crée le thread idle du CPU, `runqueue_init`, `preempt_count=0`. | `GEO_E_NOMEM` |
| F-064 | `void scheduler_enqueue(thread_t*)` | idem | K/NP | Place le thread dans la runqueue de son `cpu` (affinité), réveille l'autre CPU si nécessaire (v2). | — |
| F-065 | `thread_t* scheduler_pick_next(void)` | idem | K/NP | Prend le plus prioritaire ; à priorité égale, tourniquet. Retombe sur `idle_thread`. | — |
| F-066 | `void scheduler_tick(void)` | idem | I | Décrémente `quantum` ; si 0 et priorité < `PRIO_ENGINE`, pose le drapeau `NEED_RESCHED` dans `cpu_local.flags`. **Ne commute jamais dans le handler** (EP-08). | — |
| F-067 | `void scheduler_yield(void)` | idem | K/NP | Remet le thread courant en file avec un quantum neuf, commute immédiatement. | — |
| F-068 | `void scheduler_switch(thread_t* next)` | idem | K/NP | Met à jour `cpu_local.current`, `tss_set_rsp0(next->kernel_stack_base + THREAD_KSTACK_SIZE)`, `cpu_local.kernel_rsp`, puis `switch_to`. **Les cinq écritures sont indissociables (PC-13)**. | — |
| F-069 | `void preempt_disable(void)` / `preempt_enable(void)` | idem | K/NP | Incrémente/décrémente `preempt_count` ; `preempt_enable` commute si `NEED_RESCHED` et compteur à 0. | — |
| F-070 | `geos_status_t ring_queue_init(ring_queue_t*, void* buffer, uint32_t capacity, uint16_t elem_size)` | `sched/ring_queue.c` | B | Vérifie que `capacity` est une puissance de 2 (`GEO_E_INVAL` sinon), `mask = capacity-1`. | `GEO_E_INVAL` |
| F-071 | `geo_bool_t ring_queue_push(ring_queue_t*, const void* item)` | idem | K/I | Copie l'élément, avance `head` après écriture (barrière `release`). Retourne `GEO_FALSE` si plein — **jamais de blocage dans un handler**. | — |
| F-072 | `geo_bool_t ring_queue_pop(ring_queue_t*, void* out)` | idem | K | Symétrique, barrière `acquire`. | — |

### 5.5 Exécution et appels système

| ID | Fonction / signature | Fichier | Ctx | Rôle et contrat | Erreurs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-073 | `geos_status_t elf_validate(const elf64_header_t*, uint64_t size)` | `exec/elf_loader.c` | K | Vérifie magic `\x7FELF`, `EI_CLASS=2`, `e_machine=0x3E`, `e_type=2`, `e_phoff/e_phnum` dans les bornes. | `GEO_E_INVAL` |
| F-074 | `geos_status_t elf_read_abi_note(const elf64_header_t*, uint32_t* out_version)` | idem | K | Cherche la note `.geos.abi`, compare `geos_abi_note_t.magic` et `abi_version`. | `GEO_E_ABI` |
| F-075 | `geos_status_t elf_load(address_space_t*, const elf64_header_t*, uint64_t size, uint64_t* entry, uint64_t* user_rsp)` | idem | K | Pour chaque `PT_LOAD` : frames, copie `p_filesz`, zéro `p_memsz - p_filesz`, mappe avec les droits de ET-05 (**jamais `W|X`**). Pile allouée + garde non mappée, `user_rsp` aligné 16. | `GEO_E_INVAL`, `GEO_E_NOMEM` |
| F-076 | `process_t* process_create(uint64_t entry)` | `exec/process.c` | K | `vmm_new_space`, enregistre le processus, `pid` croissant. | — |
| F-077 | `void process_exit(int32_t code)` | idem | K | Marque terminé, réveille les waiters, détruit l'espace si `refcount==0`. | — |
| F-078 | `thread_t* thread_create(process_t*, uint64_t entry, uint64_t stack_top, uint8_t priority)` | `exec/thread.c` | K | Alloue `THREAD_KSTACK_SIZE` + `fpu_area` aligné 64, initialise `context.rip=entry`, `context.rsp=stack_top`, `state=READY`. | — |
| F-079 | `void thread_exit(void)` | idem | K/NP | `state=ZOMBIE`, `scheduler_yield` ; ne retourne jamais. | — |
| F-080 | `void thread_block(wait_queue_t*)` | idem | K/NP | `state=BLOCKED`, insère dans la file, commute. Pré : préemption désactivée. | — |
| F-081 | `void thread_wake(thread_t*)` | idem | K/NP | `state=READY`, `scheduler_enqueue`. Sur un thread non bloqué : `GEOS_ASSERT`. | — |
| F-082 | `void syscall_init(void)` | `syscall/syscall_gateway.c` | B | Écrit `STAR_VALUE`, `LSTAR = syscall_entry_asm`, `FMASK = 0x600`, `EFER.SCE=1`, `KERNEL_GS_BASE` = adresse de `cpu_local`. | — |
| F-083 | `geos_status_t syscall_register(uint8_t n, syscall_fn_t)` | `syscall/syscall_table.c` | B | Remplit `g_syscall_table[n]`, `GEOS_ASSERT` si `n >= MAX_SYSCALL` ou doublon. | `GEO_E_BUSY` |
| F-084 | `geos_status_t syscall_dispatch(syscall_frame_t*, uint64_t* out)` | `syscall_gateway.c` | K/NP | Vérifie `number < MAX_SYSCALL` et pointeur non nul, appelle le handler. `GEO_E_NOSYS` si libre. **Aucune allocation**. | `GEO_E_NOSYS`, `GEO_E_FAULT` |
| F-085 | `geos_status_t sys_null(syscall_frame_t*, uint64_t*)` | idem | K/NP | Retourne `rdtsc()` : sert de référence EP-02. | — |
| F-086 | `geos_status_t sys_yield(...)` | idem | K/NP | `scheduler_yield`. | — |
| F-087 | `geos_status_t sys_exit(...)` | idem | K/NP | `thread_exit`, ne retourne pas. | — |
| F-088 | `geos_status_t sys_read_async(...)` | idem | K/NP | Valide `geos_read_async_args_t` par `uaccess_copy_from`, enfile une requête NVMe. Post : identifiant unique renvoyé. | `GEO_E_INVAL`, `GEO_E_BUSY` |
| F-089 | `geos_status_t sys_gpu_submit(...)` | idem | K/NP | Lit le lot dans l'anneau partagé, appelle `gpu_submit`, renvoie `fence_seq`. | `GEO_E_INVAL` |
| F-090 | `geos_status_t sys_audio_submit(...)` | idem | K/NP | Idem côté HDA. | `GEO_E_INVAL` |
| F-091 | `geos_status_t sys_thread_create(...)` | idem | K/NP | `thread_create` dans l'espace du processus appelant. | `GEO_E_NOMEM` |
| F-092 | `geos_status_t sys_map_pack(...)` | idem | K/NP | Mappe le pack `.gap` en RO dans l'espace appelant, retourne l'adresse. | `GEO_E_NODEV` |
| F-093 | `geos_status_t sys_clock(...)` | idem | K/NP | Remplit `geos_frame_stats_t` (compteurs §6), copie vers l'utilisateur. | `GEO_E_FAULT` |

### 5.6 Pilotes

| ID | Fonction / signature | Fichier | Ctx | Rôle et contrat | Erreurs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-094 | `void pci_init(uint64_t mcfg_base)` | `drivers/io/pci.c` | B | Mémorise la base ECAM issue de la table MCFG de l'ACPI. | — |
| F-095 | `void pci_enumerate(pci_enum_cb_t, void*)` | idem | B | Parcourt bus 0..255, `vendor != 0xFFFF`, remplit `g_pci_devices`. | — |
| F-096 | `pci_device_t* pci_find_class(uint8_t class, uint8_t subclass)` | idem | K | Recherche linéaire sur la table (taille < 32). | — |
| F-097 | `geos_status_t pci_bar_read(pci_device_t*, uint8_t idx, pci_bar_t* out)` | idem | K | Écrit `0xFFFFFFFF` dans le BAR, relit, restaure, calcule `size`. Désactive `Memory Space` pendant l'opération. | `GEO_E_INVAL` |
| F-098 | `geos_status_t pci_enable_device(pci_device_t*)` | idem | K | `Command.Memory=1`, `Command.BusMaster=1` (ET-06, DMA). | — |
| F-099 | `geos_status_t pci_msi_enable(pci_device_t*, uint8_t vector)` | idem | K | Programme `Message Address = 0xFEE00000 \| (apic_id<<12)`, `Data = vector`, `DM=0`, `RH=0`. | `GEO_E_NODEV` |
| F-100 | `void ps2_init(void)` | `drivers/io/ps2.c` | B | Vide le buffer 8042, active IRQ 1 (clavier) via `ioapic_route`. | — |
| F-101 | `geo_bool_t ps2_poll(uint8_t* scancode)` | idem | K | Dépile le buffer circulaire, `GEO_FALSE` si vide. | — |
| F-102 | `geos_status_t nvme_init(pci_device_t*)` | `drivers/io/nvme.c` | K | `pci_enable_device`, `bar_read`, `nvme_reset`, `nvme_queue_init`, `nvme_enable`, enregistre `VEC_NVME`. | `GEO_E_NODEV`, `GEO_E_TIMEOUT` |
| F-103 | `geos_status_t nvme_reset(void)` | idem | K/NP | `CC.EN=0`, poll `CSTS.RDY==0` (ET-09), `INTMS=0xFFFFFFFF`. | `GEO_E_TIMEOUT` |
| F-104 | `geos_status_t nvme_enable(uint32_t qdepth)` | idem | K/NP | `AQA`, `ASQ`, `ACQ`, `CC = EN \| IOSQES=6 \| IOCQES=4 \| MPS`, poll `CSTS.RDY==1`. | `GEO_E_TIMEOUT` |
| F-105 | `geos_status_t nvme_queue_init(nvme_queue_t*, uint16_t qid, uint16_t depth)` | idem | K | Frames contiguës, alignement 4 Kio, `phase=1`, `sq_tail=cq_head=0`. | `GEO_E_NOMEM` |
| F-106 | `geos_status_t nvme_submit(nvme_sqe_t*)` | idem | K/NP | Remplit `next_cid`, copie dans la SQ, barrière, sonne la porte-cloche. Ne bloque jamais. | `GEO_E_BUSY` |
| F-107 | `geos_status_t nvme_poll_completion(nvme_cqe_t* out)` | idem | K/NP | Vérifie le bit de phase, avance `cq_head`, `status>>1 != 0` ⇒ `GEO_E_IO`. | `GEO_E_IO` |
| F-108 | `void nvme_irq(interrupt_frame_t*)` | idem | I | Vide les CQE disponibles, pousse chaque `cid` dans `g_nvme_completion_ring`, réveille le waiter. Sortie sous 10 µs (EP-04). | — |
| F-109 | `geos_status_t nvme_read_async(uint64_t lba, uint32_t blocks, void* buf)` | idem | K | Construit un `sqe` `opcode 0x02`, `PRP1/PRP2` ou liste si > 2 pages, retourne le `cid`. | `GEO_E_INVAL` |
| F-110 | `void hda_init(void)` | `drivers/audio/hda/hda_controller.c` | K | `reset`, `corb_init`, détecte les codecs via `STATESTS`. | — |
| F-111 | `geos_status_t hda_reset(void)` | idem | K/NP | `GCTL.CRST=0` puis poll `==0`; `=1` puis poll `==1`; attendre `521 µs` (**ET-09**), sans `sleep` bloquant : boucle TSC. | `GEO_E_TIMEOUT` |
| F-112 | `geos_status_t hda_corb_init(void)` | idem | K | CORB et RIRB de 256 entrées, alignés 128 octets, `CORBCTL.RUN`, `RIRBCTL.DMAEN`. | `GEO_E_NOMEM` |
| F-113 | `geos_status_t hda_codec_cmd(uint8_t codec, uint16_t verb, uint16_t payload, uint32_t* resp)` | idem | K/NP | Écrit CORB, sonne `CORBWP`, poll `RIRBWP` avec borne de temps. | `GEO_E_TIMEOUT` |
| F-114 | `geos_status_t hda_stream_config(hda_stream_t*, uint8_t stream, audio_format_t)` | `hda_stream.c` | K | Alloue le BDL (128 o aligné), remplit `SDnCTL` (format, tag), `SDnCBL`. | `GEO_E_INVAL` |
| F-115 | `geos_status_t hda_stream_write(hda_stream_t*, const void* pcm, uint32_t len)` | idem | K | Découpe en BDLE, `ioc` sur le dernier seulement, avance `SDnLVI`. Aucune copie si le buffer est déjà DMA-safe. | `GEO_E_BUSY` |
| F-116 | `void hda_stream_start(hda_stream_t*)` | idem | K/NP | `SDnCTL.RUN` après avoir écrit tous les BDLE. | — |
| F-117 | `void hda_irq(interrupt_frame_t*)` | idem | I | `SDnSTS` → BCIS, pousse l'index consommé dans l'anneau, réarme. | — |
| F-118 | `geos_status_t gpu_init(pci_device_t*)` | `drivers/gpu/gpu_device.c` | K | Lit les BAR, `vmm_map_mmio` `UC` pour BAR0 et `WC` pour l'aperture, `gpu_ring_init`. | `GEO_E_NODEV` |
| F-119 | `geos_status_t gpu_ring_init(gpu_ring_t*, uint32_t capacity)` | `gpu_ring.c` | K | Anneau physique contigu, `fence_seq=0`, `waiters` vide. | `GEO_E_NOMEM` |
| F-120 | `geos_status_t gpu_submit(gpu_ring_t*, uint32_t head, uint32_t tail)` | idem | K/NP | Valide les bornes dans l'anneau partagé, recopie **uniquement les descripteurs**, sonne la porte-cloche, retourne la séquence de fence. | `GEO_E_INVAL` |
| F-121 | `geos_status_t gpu_fence_wait(gpu_fence_t*, uint64_t seq)` | idem | K | Bloque le thread courant sur `wait_queue` avec borne de temps (`GEO_E_TIMEOUT`), jamais de polling actif. | `GEO_E_TIMEOUT` |
| F-122 | `void gpu_irq(interrupt_frame_t*)` | idem | I | Lit la fence accomplie, réveille les waiters ≤ `seq`. | — |
| F-123 | `geos_status_t gpu_present(gpu_ring_t*)` | idem | K | Enfile la commande de présentation (opcode dédié), retourne la fence. | `GEO_E_BUSY` |

### 5.7 Chemin partagé

| ID | Fonction / signature | Fichier | Ctx | Rôle et contrat | Erreurs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-124 | `geos_status_t fastpath_ring_init(fastpath_ring_t*, void* buf, uint32_t cap, uint16_t elem)` | `fastpath/fastpath_audio.c` | K | Puissance de 2, `producer`/`consumer` sur lignes distinctes. Aucun appel noyau (AR-06). | `GEO_E_INVAL` |
| F-125 | `geo_bool_t fastpath_ring_produce(fastpath_ring_t*, const void* item)` | idem | K/U | Avance `producer` après copie ; `GEO_FALSE` si plein, incrémente `overflow_count`. | — |
| F-126 | `geo_bool_t fastpath_ring_consume(fastpath_ring_t*, void* out)` | idem | K/U | Symétrique. | — |
| F-127 | `geos_status_t fastpath_audio_build_batch(fastpath_audio_batch_t*, const void* pcm, uint32_t frames, audio_format_t)` | idem | U | Écrit les trames dans l'anneau, remplit le lot. Aucune allocation, aucun appel système. | `GEO_E_INVAL` |
| F-128 | `geos_status_t fastpath_gpu_build_batch(fastpath_gpu_batch_t*, const gpu_command_t* cmds, uint32_t count)` | `fastpath/fastpath_gpu.c` | U | Copie les descripteurs dans l'anneau, fixe `cmd_head/tail`. | `GEO_E_INVAL` |
| F-129 | `geos_status_t fastpath_audio_adapter_submit(const fastpath_audio_batch_t*)` | `drivers/audio/hda/hda_hal.c` | K/NP | Adaptateur noyau : relit l'anneau, appelle `hda_stream_write`. Aucune logique dupliquée (PC-12). | `GEO_E_BUSY` |
| F-130 | `geos_status_t fastpath_gpu_adapter_submit(const fastpath_gpu_batch_t*)` | `drivers/gpu/gpu_hal.c` | K/NP | Adaptateur : appelle `gpu_submit`. | `GEO_E_BUSY` |

### 5.8 Moteur (Ring 3)

| ID | Fonction / signature | Fichier | Ctx | Rôle et contrat | Erreurs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-131 | `geos_status_t sc_call(uint8_t n, geos_syscall_args_t*, geos_syscall_result_t*)` | `userland/engine/src/engine_syscall.cpp` | U | Enveloppe inline `syscall`, aucune allocation, aucun objet temporaire. | codes ABI |
| F-132 | `geos_status_t sc_submit_gpu(const geos_gpu_submit_args_t*)` | idem | U | Un appel par frame (EP-09). | `GEO_E_BUSY` |
| F-133 | `geos_status_t sc_read_async(uint64_t off, uint32_t len)` | idem | U | Déclenche le streaming, ne bloque pas. | `GEO_E_FAULT` |
| F-134 | `geos_status_t app_init(engine_config_t*)` | `game_engine_app.cpp` | U | Ouvre le pack, mappe les assets, crée `worker_count` threads, construit les graphes. Post : boucle prête, aucune allocation ultérieure. | `GEO_E_NODEV` |
| F-135 | `geos_status_t app_run_frame(double dt)` | idem | U | `SYS_NULL` → update → jobs → stream → build render graph → submit → present. Retourne un statut, ne lève jamais. | codes ABI |
| F-136 | `void app_shutdown(void)` | idem | U | Libère les pools, ferme les threads, `munmap` logique. | — |
| F-137 | `geos_status_t job_graph_init(job_graph_t*, uint32_t capacity, job_t* storage)` | `task_job_graph.cpp` | U | Storage fourni par l'appelant : aucune allocation (EP-01). | `GEO_E_INVAL` |
| F-138 | `geos_status_t job_graph_add(job_graph_t*, job_fn_t, void* arg, uint8_t priority, const uint16_t* deps, uint16_t dep_count)` | idem | U | Refuse `dep_count > 4` et les cycles (`GEO_E_INVAL`). | `GEO_E_INVAL` |
| F-139 | `void job_graph_execute(job_graph_t*)` | idem | U | Exécute les jobs dont les dépendances sont satisfaites, unpile `ready_masks` par `ctz`. Aucune allocation. | — |
| F-140 | `void job_graph_wait(job_graph_t*)` | idem | U | Attend `completed == count` via `SYS_YIELD` (spin coopératif borné), jamais de `sleep` implicite. | — |
| F-141 | `geos_status_t render_graph_build(render_graph_t*, const render_pass_t* passes, uint32_t count)` | `render_graph_pipeline.cpp` | U | Valide l'acyclicité des passes, préassemble les commandes GPU. Reconstruit seulement si `dirty`. | `GEO_E_INVAL` |
| F-142 | `geos_status_t render_graph_submit(render_graph_t*, gpu_ring_t*)` | idem | U | Un seul `sc_submit_gpu` pour tout le graphe. | `GEO_E_BUSY` |
| F-143 | `geos_status_t render_graph_present(render_graph_t*)` | idem | U | Soumission de présentation, puis attente de fence bornée. Mesure `gpu_wait_cycles`. | `GEO_E_TIMEOUT` |
| F-144 | `geos_status_t asset_pack_open(asset_stream_manager_t*, const char* path)` | `asset_stream_manager.cpp` | U | Lit `geos_pack_header_t`, valide `magic == 0x47415031` et `version`. | `GEO_E_INVAL` |
| F-145 | `const geos_asset_entry_t* asset_find(uint32_t id)` | idem | U | Recherche binaire sur l'index trié, `nullptr` si absent. | — |
| F-146 | `geos_status_t asset_map_ro(asset_stream_manager_t*, uint32_t id, asset_handle_t* out)` | idem | U | Mappe en RO, incrémente `refcount`, état `READY`. Aucune copie. | `GEO_E_NODEV` |
| F-147 | `geos_status_t asset_request(asset_stream_manager_t*, uint32_t id)` | idem | U | `sc_read_async` pour un asset non mappable, état `LOADING`. | `GEO_E_BUSY` |
| F-148 | `void asset_poll(asset_stream_manager_t*)` | idem | U | Consomme les complétions, passe en `READY`, réveille les jobs dépendants. | — |
| F-149 | `void* geos_memcpy(void*, const void*, uint64_t)` / `geos_memset` / `geos_memcmp` | `lib/geosrt/src/memory.cpp` | K/U | Versions simples, `extern "C"` ; les versions accélérées SSE2 sont une optimisation ultérieure mesurée, pas un prérequis. | — |
| F-150 | `void* operator new(size_t)` / `operator delete(void*)` | `lib/geosrt/src/new_delete.cpp` | U | Redirige vers `geos_pool_alloc` du pool global ; `new` ne doit jamais être appelé après `app_init` (EP-01). | — |
| F-151 | `pool_t* pool_create(void* storage, uint32_t block_size, uint32_t chunk_size, uint32_t count)` | `lib/geosrt/src/memory.cpp` | U | Free-list intrusive dans le bloc fourni. `nullptr` si `count == 0`. | — |
| F-152 | `void* pool_alloc(pool_t*)` / `void pool_free(pool_t*, void*)` | idem | U | O(1). `pool_free` d'un pointeur étranger au pool : `GEOS_ASSERT`. | — |
| **F-153 †** | `void thread_enter_ring3(void)` | `boot/asm/transition.asm` | K | **Ajouté en développement, absent de v1.0.** Aucune version du cahier des charges ne le contient. `switch_to` (F-011) n'atterrit que sur un `ret`, donc un thread ne peut pas recevoir ses deux arguments dans des registres ; `thread_create` (F-078) dépose le point d'entrée Ring 3 puis la pile utilisateur au sommet de la pile noyau, et cette fonction les `pop` dans `RDI`/`RSI` avant de `jmp` vers F-009 (`jmp`, pas `call`, pour ne pas laisser d'adresse de retour sous la trame `iretq`). Sans elle, un thread créé avec une entrée dans la moitié utilisateur n'a aucun moyen d'être lancé. | — |
| **F-154 †** | `void scheduler_activate(thread_t *next)` | `kernel/sched/scheduler.c` | K | **Ajouté en développement, absent de v1.0.** Aucune version du cahier des charges ne le contient. F-068 (PC-13) spécifie cinq écritures pour `scheduler_switch` et n'y inclut pas CR3 ; F-054 `vmm_switch` existe et change d'espace, mais aucun §5 ne possède « charger l'espace du thread qu'on va élire ». Avec un seul processus (ce que `process_t` décrit en v1) cela ne casse rien ; dès que deux processus coexistent, le thread élu s'exécute dans l'espace du précédent — une erreur silencieuse. Cette unité prend le prochain thread, choisit `next->process->space` (ou `g_kernel_space` si le thread n'a pas d'espace, ou si le processus n'en a pas), et appelle F-054 juste avant `scheduler_switch`. Elle est appelée par les trois chemins qui quittent un thread : `scheduler_yield` (F-070), `thread_exit` (F-079), `thread_block` (F-080). Elle reste **hors** de F-068 pour que PC-13 garde exactement cinq écritures. | — |
| **F-155 †** | `geos_status_t process_destroy(process_t *process)` | `kernel/exec/process.c` | K | **Ajouté en développement, absent de v1.0.** F-077 détruisait le processus à la main : il mettait `thread_count` à zéro et rendait le descripteur au tas, en laissant chaque thread du processus avec `thread->process` pointant sur un bloc libéré. F-154 a rendu ce cas atteignable, puisque `scheduler_activate` lit `next->process->space` à chaque commutation : la première commutation vers un thread dont le processus était sorti aurait lu de la mémoire libérée et chargé un espace déjà démonté. Cette unité est le seul endroit qui libère un processus, avec trois refus — pointeur nul (`GEO_E_INVAL`), état ni `EXITED` ni `ZOMBIE` (`GEO_E_BUSY`), `refcount != 1` (`GEO_E_BUSY`) — et un ordre : détacher tous les threads (`thread->process = 0`, pour qu'ils tournent sur les tables du noyau et faute au lieu de déréférencer), vider la liste, retirer l'entrée du registre, oublier `g_engine_process`, libérer le descripteur, puis rendre la référence sur l'espace par F-047. `process_exit` (F-077) l'appelle en dernier et ne libère plus rien lui-même. | — |
| **F-156 †** | `GEOS_NORETURN void scheduler_start_first(thread_t *first)` | `kernel/sched/scheduler.c` | K | **Ajouté en développement, absent de v1.0.** Tout `switch_to` part d'un thread et arrive dans un autre ; le thread de boot n'a pas de descripteur, donc jusqu'ici le seul moyen de démarrer l'ordonnanceur était qu'un appelant prête sa propre trame à un descripteur à la main — ce que les démos faisaient, et ce que le noyau ne peut pas faire, une trame parquée dans un thread étant un thread qui peut reprendre dans du code déjà revenu. Cette unité décide que la trame de boot appartient au thread idle, désactive la préemption, active l'espace par F-154, et laisse `scheduler_switch` (F-068) faire les cinq écritures de PC-13 plutôt que de les répéter : F-068 reste le seul endroit où une commutation est rendue correcte. Conséquence assumée : quand la file est vide, la CPU reprend ici et se gare dans une boucle `cli; hlt` — le thread idle est exactement cela, et cela ne coûte pas une seconde pile. Elle ne retourne donc jamais à son appelant. Rien ne l'appelle encore en v1 : le processus moteur qu'elle démarre arrive avec F-134. | — |

> **†** marque une unité ajoutée en cours de développement : elle porte un numéro à la suite de F-152 pour que le §5 reste une séquence sans trou, mais elle ne figure dans aucune version du cahier des charges. Toute unité ajoutée plus tard suit la même convention (numéro suivant + `†` + la mention « ajouté en développement »), et `docs/changes.md` garde la raison du trou qu'elle comble.

---

## 6. Macros et constantes d'assemblage

### 6.1 Assembleur (`boot/asm/*.inc`)

| Macro | Fichier | Rôle |
| :--- | :--- | :--- |
| `%macro ISR_STUB_NOERR 1` | `isr_stubs.asm` | Pousse un `0` comme code d'erreur factice, pousse le vecteur, saute au commun. |
| `%macro ISR_STUB_ERR 1` | idem | Ne pousse pas de code d'erreur (le CPU l'a déjà fait), pousse le vecteur. |
| `%macro SAVE_ALL 0` | idem | Pousse `r15…rax` dans l'ordre exact de `interrupt_frame_t` (§2.1). |
| `%macro RESTORE_ALL 0` | idem | Inverse exact de `SAVE_ALL`. |
| `%macro WRITE_MSR 2` / `READ_MSR 1` | `cpu_macros.inc` | `wrmsr`/`rdmsr` avec `edx:eax`. |
| `%macro CPU_LOCAL_GET 1` | idem | Charge un champ de `cpu_local` depuis `GS`, offset issu de `cpu_offsets.inc`. |
| `CPU_KERNEL_RSP`, `CPU_USER_RSP`, `CPU_SELF`, `CPU_CURRENT`, `CPU_TSS`, `CPU_PREEMPT` | `cpu_offsets.inc` | Offsets `0,8,16,24,32,56` ; seule source autorisée (AR-07). |
| `GDTR_VALUE`, `IDTR_VALUE` | `gdt_selectors.inc` | Tailles et bases des tables statiques. |

### 6.2 C (`kernel/include/kernel/port.h`, `abi/*.h`)

| Macro | Rôle |
| :--- | :--- |
| `GEOS_STATIC_ASSERT(cond, msg)` | `_Static_assert`, échoue à la compilation (ET-04). |
| `GEOS_ASSERT(cond)` | En noyau : `panic` avec fichier/ligne. Compilé en `((void)0)` en Ring 3. |
| `GEOS_ARRAY_SIZE(a)` | `sizeof(a)/sizeof((a)[0])`. |
| `GEOS_ALIGN_UP(x, a)` / `GEOS_ALIGN_DOWN(x, a)` | `a` puissance de 2, `GEOS_STATIC_ASSERT` sur la puissance. |
| `GEOS_BIT(n)` | `1ULL << (n)`. |
| `GEOS_UNLIKELY(x)` / `GEOS_LIKELY(x)` | `__builtin_expect`, usage uniquement sur les chemins mesurés. |
| `GEOS_MMIO_READ32(addr)` / `GEOS_MMIO_WRITE32(addr, v)` | `*(volatile uint32_t*)`, barrière implicite `__asm__ volatile("" ::: "memory")` **après** écriture. |
| `GEOS_MMIO_READ64` / `GEOS_MMIO_WRITE64` | idem 64 bits. |
| `GEOS_BARRIER()` / `GEOS_RMB()` / `GEOS_WMB()` | `mfence`/`lfence`/`sfence` — jamais `lock` implicite. |
| `GEOS_SPIN_LOCK(l)` / `GEOS_SPIN_UNLOCK(l)` | Verrou ticket, désactive la préemption pendant la détention (PC-14). |
| `GEOS_USER_PTR_OK(p, len)` | Vérifie `p + len <= USER_ADDR_MAX` sans dépassement, préalable obligatoire à `stac`. |
| `GEOS_INLINE` | `__attribute__((always_inline)) static inline`, réservé aux accès `cpu_local` et aux wrappers de syscall. |
| `GEOS_NORETURN` | `__attribute__((noreturn))`, obligatoire sur `panic`, `thread_exit`, `sys_exit`. |
| `GEOS_PACKED` | `__attribute__((packed))`, uniquement sur les structures de §2 marquées comme telles. |

### 6.3 C++ (`userland/engine`, `lib/geosrt`)

| Macro / constexpr | Rôle |
| :--- | :--- |
| `GEOS_INLINE_CALL` | `__attribute__((always_inline))` sur les enveloppes de syscall (`sc_call`). |
| `GEOS_CEIL_DIV(a, b)` | `constexpr`, division entière arrondie, sans branche. |
| `GEOS_ARRAY_COUNT(a)` | `std::size`-like sans dépendance STL. |
| `GEOS_NO_EXCEPT` | Expand en rien ; documente l'absence d'exceptions (ADR-11). |
| `GEOS_DELETE_COPY(T)` | Supprime constructeur de copie et affectation, à poser sur tout objet contenant une ressource. |

---

## 7. Variables globales et leur propriété

| Variable | Type | Fichier | Écrit par | Lu par | Concurrence |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `g_cpu_locals[MAX_CPUS]` | `cpu_local_t` | `cpu_local.c` | `cpu_local_init`, `scheduler_switch` | tout, via `GS` | Une par CPU, jamais partagée en écriture. |
| `g_cpus_online` | `uint32_t` (bitmap) | idem | `cpu_local_init` | scheduler | Atomique. |
| `g_pmm` | `pmm_state_t` | `pmm.c` | PMM | PMM | Verrou unique. |
| `g_kernel_space` | `address_space_t*` | `vmm.c` | `vmm_init` | tout | Lecture seule après init. |
| `g_next_asid` | `asid_t` | idem | `vmm_alloc_asid` | idem | Atomique. |
| `g_runqueues[MAX_CPUS]` | `runqueue_t` | `scheduler.c` | scheduler | scheduler | Verrou par runqueue. |
| `g_irq_handlers[256]` | `irq_handler_t` | `isr_dispatch.c` | `isr_register` | `isr_dispatch` | Écrit au boot uniquement. |
| `g_syscall_table[MAX_SYSCALL]` | `syscall_fn_t` | `syscall_table.c` | `syscall_register` | `syscall_dispatch` | Écrit au boot uniquement. |
| `g_next_pid` / `g_next_tid` | `uint32_t` | `process.c` | création | création | Atomique. |
| `g_engine_process` | `process_t*` | `process.c` | `kernel_main` | scheduler, syscalls | Pointeur stable. |
| `g_pci_devices` / `g_pci_count` | `pci_device_t[32]`, `uint32_t` | `pci.c` | `pci_enumerate` | pilotes | Boot uniquement. |
| `g_nvme` | `nvme_controller_t*` | `nvme.c` | `nvme_init` | syscalls | `nvme.lock`. |
| `g_nvme_completion_ring` | `ring_queue_t` | idem | `nvme_irq` (CPU0) | `asset_poll` côté syscall | SPSC. |
| `g_hda` | `hda_controller_t*` | `hda_controller.c` | `hda_init` | `sys_audio_submit` | `hda.lock`. |
| `g_gpu` | `gpu_device_t*` | `gpu_device.c` | `gpu_init` | `sys_gpu_submit` | `gpu.lock`. |
| `g_log_ring` | `char[LOG_RING_SIZE]` + `head` atomique | `kernel_main.c` | `log_push` | `serial_panic_dump` | Écrivain unique par CPU, index atomique. |
| `g_ticks` | `uint64_t` | `game_tick.c` | `scheduler_tick` | `sys_clock` | Atomique, monotone. |
| `g_tsc_per_us` | `uint64_t` | idem | calibration boot | tout | Lecture seule. |
| `g_stat_syscalls` / `g_stat_irqs` / `g_stat_preemptions` | `uint64_t` | `kernel_main.c` | handlers | `sys_clock` | `__atomic_add_fetch`, jamais de verrou (EP-06). |

---

## 8. Ordre de création et couverture

Les `F-xxx` sont numérotés dans l'ordre d'implémentation :
`F-001…013` boot/asm (M0) → `F-014…039` noyau (M1) → `F-040…059` mémoire (M2) → `F-060…072` ordonnanceur (M2/M3) → `F-073…081` exécution (M4) → `F-082…093` syscalls (M4) → `F-094…123` pilotes (M3/M5) → `F-124…130` fastpath + adaptateurs (M5) → `F-131…152` moteur et `geosrt` (M5).

Trois règles de séquencement, indépendantes des jalons :

1. **Aucune fonction n'est écrite avant son test** (PD-03) : chaque `F-xxx` produit une entrée `tests/unit_test.sh` portant le même identifiant.
2. **Une fonction de §4 (traduction) précède toujours ses appelants** : `vmm_flags_to_entry` (`F-049`) avant tout mapping utilisateur.
3. **Les macros d'accès (`cpu_offsets.inc`, `SAVE_ALL`) sont figées avant `F-066`** : une modification ultérieure de `interrupt_frame_t` invalide tous les offsets.

Points à vérifier à la création de chaque structure, avant tout code :

- `sizeof` de chaque structure `packed` confronté à la fiche technique (`tss64_t`=104, `nvme_sqe_t`=64, `nvme_cqe_t`=16, `hda_bdle_t`=16, `idt_entry_t`=16, `gdt_entry_t`=8).
- `cpu_local_t` = 64 octets exactement, sinon la ligne de cache chaud est cassée (EP-08).
- Aucune structure interne ne dépasse 128 octets sans justification écrite (cache line × 2).
