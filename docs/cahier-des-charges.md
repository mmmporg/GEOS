# Cahier des charges — Projet GEOS (version long terme)

**Version 2.0 — 1er décembre 2026**
Remplace la v1.1. Sources : fiche technique x86_64, `rules.txt`, arborescence du dépôt.
Cette version **tranche définitivement** les 14 points ouverts de la v1.1 : aucune décision n'est laissée en suspens. Toute évolution ultérieure passe par un ADR ajouté en annexe A.

---

## 1. Principes directeurs

Cinq principes arbitrent tous les choix ci-dessous. Ils sont ordonnés : en cas de conflit, le premier l'emporte.

1. **Performance du moteur (PC-01)** — mesure avant intuition, coût justifié sur le chemin critique.
2. **Déterminisme** — une image, une durée de frame et une latence reproductibles ; rien d'imprévisible dans la boucle de jeu.
3. **Une seule frontière** — un unique contrat noyau ↔ moteur, versionné, vérifié à la compilation.
4. **Zéro allocation en régime** — tout ce qui tourne en boucle est préalloué, poolé ou mappé.
5. **Nommer ce qu'on est** — pas d'abstraction générique anticipée ; un backend = un nom de device.

---

## 2. Décisions d'architecture (ADR)

| ID | Sujet | Choix retenu | Justification long terme |
| :--- | :--- | :--- | :--- |
| **ADR-01** | Amorçage | GRUB2 + multiboot2, entrée en mode protégé 32 bits, `boot/asm/boot.asm` assure la montée en Long Mode. | Aucun bootloader maison à maintenir ; le format multiboot2 donne gratuitement la carte mémoire, les modules et le RSDP. |
| **ADR-02** | Forme du noyau | **Monolithique**, image en **higher-half** `0xFFFFFFFF80000000`, map physique directe `0xFFFF800000000000`, pagination 4 niveaux, LA57 désactivé. | Un micro-noyau ajouterait un coût d'IPC sur chaque chemin chaud, incompatible avec PC-01. La séparation higher-half rend SMEP/SMAP exploitables et prépare KASLR. |
| **ADR-03** | SMP | **Per-CPU dès M1** (`cpu_local` en `GS`, un TSS et un jeu de piles IST par CPU, spinlocks), démarrage des AP en M7. | Rétrofitter le per-CPU dans un noyau écrit mono-cœur est une réécriture. Le coût immédiat est faible, le coût évité est total. |
| **ADR-04** | Ordonnanceur | **Préemptif à priorités fixes**, runqueues par CPU (files à bitmap, O(1)), moteur = tâche temps réel épinglée à un cœur, threads userland partageant l'espace d'adressage. | Un moteur de jeu a besoin d'un thread temps réel garanti et de workers de jobs. Le coopératif seul rendrait toute E/S bloquante visible dans la frame. |
| **ADR-05** | Mémoire à la demande | **Aucune pagination à la demande** : tout `PT_LOAD` est mappé et peuplé à l'exec, pile préallouée avec garde, pas de swap. | Le page fault dans la boucle est l'ennemi du déterminisme. Le coût est un temps de chargement plus long, acceptable pour un jeu. |
| **ADR-06** | Chargement | Nouveau domaine **`kernel/exec/`** : `elf_loader.c`, `process.c`, `thread.c`, et `kernel/mm/uaccess.c` pour `copy_from_user`/`copy_to_user`. | Charger un exécutable n'est ni de la pagination ni du scheduling : c'est un domaine. Séparer évite que `vmm.c` devienne un fourre-tout. |
| **ADR-07** | ABI syscall | Dossier racine **`abi/`**, seul code compilé des deux côtés : `syscall_numbers.h`, `syscall_abi.h`, `status.h`, `abi_version.h`. Version vérifiée à l'exec via une section `.geos.abi` de l'ELF. | Un en-tête unique et versionné rend impossible la dérive silencieuse entre noyau et moteur ; le refus d'un binaire d'ABI inconnue est explicite plutôt qu'un crash. |
| **ADR-08** | Doublons fastpath | `fastpath/` = **cœur algorithmique pur** (zéro MMIO, zéro include noyau, zéro allocation). Les fichiers `fastpath_*_hal.c` du noyau deviennent des **adaptateurs** renommés `fastpath_<domaine>_adapter.c`. Les commandes sont déposées dans un anneau SPSC en mémoire partagée ; un seul syscall de soumission par lot. | Dupliquer la logique entre deux contextes est la première cause de divergence. Le MMIO reste noyau uniquement (SMEP/SMAP), mais le chemin chaud évite un syscall par commande. |
| **ADR-09** | Audio | **Intel HDA est l'unique implémentation v1**, nommée explicitement : `kernel/drivers/audio/hda/` (`hda_controller.c`, `hda_stream.c`, `hda_hal.c`). Le préfixe `direct_` disparaît. | Nommer le matériel réel rend la fiche technique applicable telle quelle. Une abstraction multi-backend se paiera le jour du second contrôleur, pas avant. |
| **ADR-10** | GPU | Sous-système de **première classe** : `kernel/drivers/gpu/` (`gpu_device.c`, `gpu_ring.c`, `gpu_hal.c`), BAR `UC`, aperture VRAM `WC`, ring de commandes, fences. **Une annexe technique GPU est obligatoire avant M5.** | La fiche actuelle ne décrit pas le GPU : sans annexe, M5 serait codé à l'aveugle. Le rendu reste en userland ; le noyau ne fait que posséder le device et les files. |
| **ADR-11** | C++ | **Subset strict** : `-fno-exceptions -fno-rtti -fno-threadsafe-statics`, pas de `std::function`, pas de conteneurs STL dans les chemins chauds, `new/delete` sur pools, bibliothèque `lib/geosrt` fournie par le projet (mémoire, chaînes, `printf` minimal). | Les exceptions et le RTTI imposent des tables et du déroulement de pile inutiles dans un système fermé. Le subset reste compilable par un C++ moderne, donc outillé normalement. |
| **ADR-12** | Réseau | e1000 **conservé** (la fiche le spécifie entièrement) mais **reporté en M7**, module `kernel/drivers/net/e1000.c`. | Supprimer une spécification déjà écrite est du gâchis ; le mettre en v1 détourne l'effort du moteur. Le report est le seul arbitrage cohérent. |
| **ADR-13** | Cible de test | **QEMU `qemu-system-x86_64`** pour M0–M4 (déterminisme, CI, trace série), **machine physique obligatoire à partir de M5** (GPU et latences réelles). | QEMU émule NVMe, HDA et e1000 mais pas un GPU réel : le bon découpage est temporel, pas exclusif. |
| **ADR-14** | Assets | Conteneur **`.gap` (GEOS Asset Pack)** sur une partition NVMe brute : index en tête, payload mappé en lecture seule dans l'espace du moteur, streaming DMA par le même anneau pour les gros assets. | Le format est le contrat du moteur, pas du noyau : le noyau n'expose qu'une région RO et une file de lecture. Rien à changer au noyau quand le format évolue. |
| **ADR-15** | Documentation | **`docs/` est la source unique.** La racine ne garde que `Makefile`, `README.md`, `rules.txt`. Doublons `docs/rules.txt`, fiche en double à la racine et chemin parasite `home/bushido/...` supprimés. | Deux copies d'une même spécification divergent toujours. Un seul emplacement = une seule vérité. |
| **ADR-16** | Temps | Horloge monotone sur **TSC** calibré, réveils par **`IA32_TSC_DEADLINE`** (timer one-shot, noyau *tickless*), tick fixe uniquement pour l'ordonnanceur. | Un timer périodique à 1 kHz coûte des interruptions inutiles et brouille la mesure de gigue. TSC-deadline donne un réveil exact par événement. |

---

## 3. Périmètre et feuille de route

**v1 — M0 à M6** : boot, noyau CPU/mémoire, pilotes série/PS-2/PCIe/NVMe, Ring 3 + syscalls, moteur C++ avec audio HDA et GPU, outillage et mesures.

**v2 — M7 et au-delà** : démarrage des AP et SMP réel, e1000 et pile réseau minimale (ARP/IP/UDP), système de fichiers en lecture seule sur NVMe, second processus et isolation inter-processus, KASLR, profileur intégré, mise à jour de l'image.

**Hors périmètre définitif** : compatibilité binaire Linux/Windows, virtualisation, multi-utilisateurs, USB, réseau TCP complet, interface graphique générique.

---

## 4. Exigences fonctionnelles

| ID | Exigence | Module |
| :--- | :--- | :--- |
| **EF-01** | Démarrage depuis GRUB (multiboot2, 32 bits) vers le Long Mode : `cli`/`cld`, masquage du PIC 8259, FPU/SSE(/AVX), pagination 4 niveaux, Long Mode, GDT/TSS/IDT, LAPIC, MSR de syscall, chargement ELF, Ring 3. | `boot/asm/*`, `kernel/kernel_main.c` |
| **EF-02** | Exécution intégrale en Long Mode (`CS.L=1`, `CR0.PG=1`, `CR0.WP=1`, `CR4.PAE=1`), noyau en higher-half. | `boot/linker.ld`, `boot/asm/transition.asm` |
| **EF-03** | Frontière Ring 0/3 étanche : noyau et HAL en `U/S=0`, moteur en `DPL=3`, `SMEP` + `SMAP` actifs. | `kernel/mm/vmm.c` |
| **EF-04** | Syscalls par `SYSCALL`/`SYSRET` avec `swapgs`, pile noyau per-thread chargée depuis `cpu_local`, retour `o64 sysret`. | `kernel/arch/x86_64/syscall/syscall_gateway.c`, `boot/asm/transition.asm` |
| **EF-05** | Exceptions Ring 3 sur `TSS.RSP0` ; `IST1`=`#DF`, `IST2`=`NMI`, `IST3`=`#MC` ; panic multi-CPU par NMI shootdown. | `kernel/arch/x86_64/gdt_tss.c`, `isr_stubs.asm` |
| **EF-06** | 256 entrées d'IDT, vecteurs 0–31 exceptions, 32–255 matériels, `0xFF` spurious, portes `DPL=0`. | `kernel/arch/x86_64/interrupts/idt.c` |
| **EF-07** | PMM par frames 4 Kio ; noyau et HAL en Huge Pages 2 Mio/1 Gio ; MMIO `UC`, framebuffer `WC` ; map physique directe. | `kernel/mm/pmm.c`, `vmm.c` |
| **EF-08** | NVMe : reset, `AQA`/`ASQ`/`ACQ`, `CC.EN`, poll `CSTS.RDY`, files SQ/CQ, lecture `.gap`. | `kernel/drivers/io/nvme.c` |
| **EF-09** | PCIe : énumération ECAM, `Memory Space` + `Bus Master`, BAR, capacités MSI/MSI-X. | `kernel/drivers/io/pci.c` |
| **EF-10** | Audio HDA : `GCTL.CRST`, CORB/RIRB, streams et BDL 128 octets ; GPU : ring de commandes et fences. Chemin chaud servi par `fastpath/` + adaptateur. | `kernel/drivers/audio/hda/*`, `kernel/drivers/gpu/*`, `fastpath/*` |
| **EF-11** | Chargeur ELF64 (`ET_EXEC`, `EM_X86_64`) : `PT_LOAD` selon `p_flags`, `.bss` zéro-rempli, pile + garde, contrôle de la note `.geos.abi`. | `kernel/exec/elf_loader.c` |
| **EF-12** | Moteur en Ring 3, accès noyau uniquement par syscalls, threads multiples partageant l'espace, épinglage de cœur. | `userland/engine/`, `kernel/exec/thread.c` |
| **EF-13** | Temps : TSC calibré, `IA32_TSC_DEADLINE`, horloge monotone, noyau tickless. | `kernel/arch/x86_64/interrupts/game_tick.c`, `lapic.c` |
| **EF-14** | Trace et diagnostic sur port série, indépendant du GPU ; ring buffer de log dumpé sur panic. | `kernel/drivers/io/serial.c`, `kernel/kernel_main.c` |
| **EF-15** | SMP : `cpu_local` par CPU, démarrage des AP en v2, spinlocks à partir de M1. | `kernel/arch/x86_64/cpu_local.c` |

---

## 5. Arborescence cible

Modifications imposées par rapport à l'existant : `abi/` créé, `kernel/exec/` créé, `kernel/drivers/net/` créé, `kernel/drivers/audio/hda/` renommé, `lib/geosrt` créé, `docs/` unique, doublons et chemin parasite supprimés, `fastpath_*_hal.c` → `*_adapter.c`.

```
GEOS/
├── Makefile                     README.md     rules.txt
├── abi/                         # unique contrat noyau <-> moteur
│   ├── abi_version.h            syscall_numbers.h
│   └── syscall_abi.h            status.h
├── boot/
│   ├── asm/  boot.asm kernel_entry.asm gdt.asm gdt_selectors.inc
│   │         paging.asm transition.asm isr_stubs.asm cpu_offsets.inc
│   └── linker.ld                # image a 0xFFFFFFFF80000000
├── kernel/
│   ├── kernel_main.c
│   ├── include/kernel/          kernel_main.h port.h
│   ├── arch/x86_64/
│   │   ├── cpu_local.c          gdt_tss.c
│   │   ├── interrupts/          idt.c isr_dispatch.c apic.c lapic.c ioapic.c game_tick.c
│   │   │   └── include/         apic.h idt.h ioapic.h isr.h lapic.h
│   │   └── syscall/             syscall_gateway.c syscall_table.c include/syscall_gateway.h
│   ├── exec/                    elf_loader.c process.c thread.c include/*.h
│   ├── mm/                      multiboot2.c pmm.c vmm.c uaccess.c include/*.h
│   ├── sched/                   scheduler.c runqueue.c ring_queue.c include/*.h
│   └── drivers/
│       ├── io/                  acpi.c pci.c nvme.c ps2.c serial.c include/*.h
│       ├── net/                 e1000.c  (v2, M7)
│       ├── audio/hda/           hda_controller.c hda_stream.c hda_hal.c
│       └── gpu/                 gpu_device.c gpu_ring.c gpu_hal.c
├── fastpath/                    # coeur pur, sans dependance noyau
│   ├── fastpath_audio.c         fastpath_gpu.c
│   └── include/                 fastpath_audio.h fastpath_gpu.h
├── lib/geosrt/                  # runtime C++ minimal, freestanding
│   ├── include/                 memory.h string.h new_delete.h
│   └── src/                     memory.cpp new_delete.cpp
├── userland/engine/
│   ├── include/                 asset_stream_manager.hpp game_engine_app.hpp
│   │                            render_graph_pipeline.hpp task_job_graph.hpp
│   └── src/                     *.cpp
├── tests/                       unit_test.sh global_test.sh abi_check.c
├── tools/                       build_iso.sh  iso/grub.cfg
├── docs/                        cahier-des-charges.md changes.md implementation_status.md
│                                fiche-technique-architecture-x86_64-bare-metal.md
│                                annexe-gpu.md  class_diagram_os_game_engine_en.mmd
│                                sequence_os_game_engine_en.mmd
└── build/                       # genere, non versionne
```

---

## 6. Exigences d'architecture

| ID | Exigence |
| :--- | :--- |
| **AR-01** | L'arborescence ci-dessus est la référence ; aucun fichier source à la racine hors `Makefile`, `README.md`, `rules.txt`. |
| **AR-02** | Un module = un dossier = un rôle. Tout ce qui touche au CPU dans `arch/x86_64/` ; le chargement et les processus dans `exec/` ; la mémoire dans `mm/`. |
| **AR-03** | En-têtes publics dans le sous-dossier `include/` du module, jamais mêlés aux sources. |
| **AR-04** | `boot/linker.ld` seul script de linkage ; `tools/build_iso.sh` seul constructeur d'image ; `Makefile` seule entrée de build. |
| **AR-05** | `build/` est un répertoire de sortie pur, jamais édité ni versionné. |
| **AR-06** | `fastpath/` ne contient que du code pur : aucune inclusion `kernel/`, aucun MMIO, aucune allocation, compilable en freestanding. |
| **AR-07** | `gdt_selectors.inc` est la source unique des sélecteurs ; `cpu_offsets.inc` la source unique des offsets de `cpu_local`. Aucun littéral dupliqué. |
| **AR-08** | `abi/` est le seul dossier inclus **à la fois** par le noyau et le moteur. Toute structure partagée y vit, avec `_Static_assert` sur sa taille. |
| **AR-09** | Le moteur n'inclut aucun en-tête `kernel/` ; réciproquement le noyau n'inclut aucun en-tête `userland/`. |
| **AR-10** | Chaque unité ajoutée est répercutée dans `docs/changes.md` et son état dans `docs/implementation_status.md` ; un diagramme concerné est mis à jour. |
| **AR-11** | Renommage normatif : un fichier décrit le matériel ou le mécanisme, jamais un concept creux. `direct_` est proscrit ; `fastpath_*_adapter.c` désigne un adaptateur noyau, `fastpath/*.c` le cœur partagé. |
| **AR-12** | `tests/abi_check.c` compile `abi/` dans les deux configurations (freestanding noyau, hosted userland) et compare tailles et versions : échec = build refusé. |

---

## 7. Exigences techniques

**ET-01 — Registres/MSR.** `CR0` (`PE`,`MP`,`NE`,`WP`,`PG`; `EM`/`NW`/`CD`=0), `CR3` (+PCID/ASID), `CR4` (`PAE`,`PGE`,`OSFXSR`,`OSXMMEXCPT`,`SMEP`,`SMAP`,`UMIP`,`OSXSAVE`,`FSGSBASE`,`PCIDE`,`TSD`=0), `CR8`, `IA32_EFER` (`SCE`,`LME`,`NXE`), `IA32_STAR/LSTAR/FMASK`, `IA32_FS_BASE/GS_BASE/KERNEL_GS_BASE`, `IA32_PAT`, `IA32_APIC_BASE`, `IA32_TSC_DEADLINE`, `IA32_TSC_AUX`.

**ET-02 — GDT figée** (indispensable à `SYSRET`/`IRETQ`) : `0x00` null, `0x08` KCode (`0x9A`/`0x20`), `0x10` KData (`0x92`/`0x00`), `0x18` UData `DPL=3` (`0xF2`/`0x00`) **avant** `0x20` UCode `DPL=3` (`0xFA`/`0x20`), `0x28` TSS 16 octets (`0x89`).

**ET-03 — `cpu_local` en `GS`.** Structure à offsets figés, générée dans `cpu_offsets.inc` : `kernel_rsp` (pile noyau du thread courant, mise à jour à chaque commutation), `user_rsp_scratch`, `self_ptr`, `cpu_index`, `current_thread`, `preempt_count`, `lapic_id`, `idle_thread`. Les champs chauds tiennent dans les 64 premiers octets.

**ET-04 — Structures matérielles** : `gdt_entry_t`, `tss64_t`, `idt_entry_t`, `nvme_sqe_t`/`cqe_t`, `hda_bdle_t`, `e1000_rx_desc_t`/`tx_desc_t` en `__attribute__((packed))`, taille vérifiée statiquement.

**ET-05 — ELF → pagination** : `p_flags 0x5` → `P=1 RW=0 US=1 NX=0` ; `0x4` → `P=1 RW=0 US=1 NX=1` ; `0x6` → `P=1 RW=1 US=1 NX=1` ; `0x7` interdit en v1 (JIT refusé, aucune page RWX n'existe). Tables intermédiaires de l'espace utilisateur en `US=1, RW=1, NX=0`.

**ET-06 — Cohérence mémoire** : buffers DMA physiquement contigus (ou PRP/SGL/BDL) en `WB` ; BAR en `UC` (`PCD=1, PWT=1, PAT=0`→`PA3`) ; framebuffer en `WC` via `PAT PA4=0x01` ; `stac`/`clac` obligatoires autour de tout accès utilisateur depuis le noyau.

**ET-07 — Interruptions** : MSI/MSI-X (`0xFEE00000 | (APIC_ID<<12)`, `DM=0`, `RH=0`) ; routage IOAPIC depuis la MADT ; priorité par `CR8`/TPR ; TSS `RSP0` mise à jour à chaque commutation.

**ET-08 — Alignements** : tables de pagination et PRP 4 Kio ; Huge Pages 2 Mio/1 Gio ; pile System V 16 octets ; `FXSAVE`/`XSAVE` 16/64 octets ; CORB/RIRB/BDL 128 octets ; structures chaudes alignées 64 octets.

**ET-09 — Pollings obligatoires** : NVMe (`CSTS.RDY==0` après `CC.EN=0`, puis `==1`), HDA (`GCTL.CRST` aller-retour + 521 µs), e1000 (~10 ms après `CTRL.RST`).

---

## 8. Exigences de performance (budgets contractuels)

Objectifs mesurés en M6 sur la machine physique de référence, révisables une seule fois après première mesure, par ADR.

| ID | Exigence / budget |
| :--- | :--- |
| **EP-01** | Aucune allocation dans un chemin critique : boucle moteur, entrée/sortie de syscall, handler d'interruption, adaptateurs `fastpath`. Pools et free-lists uniquement. |
| **EP-02** | Aller-retour d'un syscall triviaux (`abi_null`) ≤ **400 cycles**, mesure TSC, boucle de 10 000 itérations. |
| **EP-03** | Latence d'interruption matérielle (assertion → première instruction du handler) ≤ **2 µs** typique, ≤ **10 µs** pire cas. |
| **EP-04** | Temps maximal passé dans un handler : **10 µs** ; tout dépassement impose un report en file de travail. |
| **EP-05** | Gigue de la frame du moteur ≤ **100 µs** en régime stable (60 Hz), mesurée sur 10 000 frames. |
| **EP-06** | Surcoût logiciel d'une lecture NVMe 4 Kio ≤ **20 µs** au-dessus du temps device. |
| **EP-07** | Démarrage : noyau en Long Mode ≤ **40 ms**, premier ELF en Ring 3 ≤ **300 ms** sur QEMU. |
| **EP-08** | Noyau en Huge Pages ; structures chaudes dans un minimum de lignes de cache ; `cpu_local` chaud sur une ligne. |
| **EP-09** | E/S en zéro-copie : buffers DMA réutilisés, aucune copie entre couches ; anneau SPSC sans verrou pour les soumissions en lot (un syscall par lot). |
| **EP-10** | Build : noyau `-O2 -ffreestanding -fno-stack-protector -fno-pic -fno-pie -mno-red-zone -mcmodel=kernel -Werror -Wall -Wextra` ; moteur `-O2 -fno-exceptions -fno-rtti -fno-threadsafe-statics`. |
| **EP-11** | `W^X` absolu : aucune page exécutable et inscriptible dans le système, JIT compris. |

---

## 9. Code et style

| ID | Exigence |
| :--- | :--- |
| **EC-01** | Tout le code en **anglais**, noms compris. |
| **EC-02** | Commentaires simples, sans formatage spécial, ni Markdown, ni encadrés, ni listes. |
| **EC-03** | Commentaire multi-ligne au début de **chaque étape logique**, expliquant ce que fait le bloc. |
| **EC-04** | Commentaire de fin de ligne **uniquement** sur les lignes critiques, expliquant pourquoi. |
| **EC-05** | Une macro, procédure ou fonction = **une seule tâche précise** ; une unité d'orchestration n'orchestre que, elle ne calcule pas. |
| **EC-06** | Choix macro/procédure/fonction libre ; toute unité non prévue peut être ajoutée si EC-05 est respecté. |
| **EC-07** | Une unité logique = un fichier ; `.asm`/`.inc` (NASM), `.c`/`.h` (noyau, HAL, adaptateurs), `.cpp`/`.hpp` (moteur et `geosrt`). Pas de code substantiel dans un en-tête. |
| **EC-08** | Aucune dépendance à la libc hôte ; tout passe par `lib/geosrt`. |
| **EC-09** | Fichiers en `snake_case` partout ; en-têtes C++ en `.hpp` uniquement. |
| **EC-10** | `foo.c` ↔ `include/foo.h` : miroir obligatoire dans tout le dépôt. |
| **EC-11** | API du noyau : préfixe par domaine (`vmm_map`, `pmm_alloc`, `nvme_submit`, `hda_stream_write`), retour `geos_status_t`, aucun `void` ambigu. |
| **EC-12** | C++ : pas d'exceptions, pas de RTTI, pas de `std::function`, pas de conteneur STL dans un chemin chaud, pas de variable globale mutable non triviale (singleton de fait interdit hors `cpu_local`). |
| **EC-13** | Tout échec matériel est remonté, jamais ignoré : `(void)` sur un `geos_status_t` est interdit hors justification commentée. |

---

## 10. Processus, tests et définition de « terminé »

| ID | Règle |
| :--- | :--- |
| **PD-01** | Échanges en **français**, anglais sur demande explicite. |
| **PD-02** | Après le bootstrap, **une seule fonction/procédure à la fois**. |
| **PD-03** | Ordre imposé par unité : (1) `tests/unit_test.sh` écrit d'abord, (2) code fourni, (3) test et validation, (4) mise à jour éventuelle de `tests/global_test.sh`, (5) test global par l'utilisateur. |
| **PD-04** | Le test unitaire reste dans le contexte du projet ; tout fichier temporaire nécessaire est signalé, l'utilisateur le crée. |
| **PD-05** | `tests/unit_test.sh` (une unité, évolue à chaque ajout) et `tests/global_test.sh` (stable, modifié seulement sur nécessité annoncée, sur ces chemins exacts). |
| **PD-06** | Aucune régression : le global reste vert ; une unité qui le casse n'est pas validée. |
| **PD-07** | Toute modification de signature publique, de GDT/IDT, de convention d'appel ou de l'ABI `abi/` est annoncée avant application. |
| **PD-08** | Build par `make` ; `make check` enchaîne `abi_check`, tests unitaires et test global. Aucun fichier compilé hors `Makefile`. |
| **PD-09** | **Défini comme terminé** : unité découpée selon EC-05, test unitaire présent et vert, pas de régression, aucune allocation en chemin critique, mesure fournie si chemin chaud, `docs/changes.md` et `implementation_status.md` à jour, aucune contrainte PC violée. |

---

## 11. Contraintes critiques

| ID | Contrainte |
| :--- | :--- |
| **PC-01** | La performance du moteur arbitre tout choix de code. |
| **PC-02** | `o64 sysret` obligatoire en NASM ; `sysret` seul revient en Compatibility Mode. |
| **PC-03** | Toute adresse virtuelle (`RCX` avant `SYSRET`, `RIP` avant `IRETQ`, `LSTAR`, `FS_BASE`, `GS_BASE`) doit être canonique (bits 63:48 = extension de signe du bit 47). |
| **PC-04** | `SMEP` : jamais d'exécution Ring 0 sur une page `U/S=1`. `SMAP` : jamais d'accès utilisateur hors `stac`/`clac`. |
| **PC-05** | Sélecteurs utilisateur `RPL=3` vers descripteurs `DPL=3`, sinon `IRETQ` → `#GP`. |
| **PC-06** | Portes d'interruption matérielles en `DPL=0` (`0x8E`). |
| **PC-07** | `CR4.UMIP=1`, `RFLAGS.IOPL=0` : `sgdt`, `sidt`, `sldt`, `str`, `smsw`, `in`/`out`, `cli`/`sti` interdits en Ring 3. |
| **PC-08** | Alignements (ET-08) et pollings (ET-09) obligatoires ; les contourner donne blocages silencieux ou `#GP`. |
| **PC-09** | `IA32_FMASK` masque au moins `IF` (`0x200`) ; `swapgs` **avant** tout accès via `GS`. |
| **PC-10** | Aucune exigence sans fichier : une fonctionnalité doit avoir un module identifié, ou être déclarée « à créer » avant d'être lancée. |
| **PC-11** | Une seule frontière noyau ↔ moteur, matérialisée par `abi/` ; aucun type partagé ailleurs. |
| **PC-12** | Aucune duplication entre `fastpath/` et les adaptateurs ; le second adapte, il ne recopie pas. |
| **PC-13** | Pile noyau **par thread** : `cpu_local.kernel_rsp` est mis à jour à chaque commutation, sans exception, sinon deux threads partagent une pile et corrompent le noyau. |
| **PC-14** | Aucune section critique de noyau ne peut s'endormir ni allouer ; un spinlock tenu au-delà de 5 µs est un bug. |

---

## 12. Jalons et acceptation

| Jalon | Contenu | Acceptation |
| :--- | :--- | :--- |
| **M0** | `Makefile`, `tools/`, `boot/`, image ISO, Long Mode, série. | `make` produit `build/geos.iso` ; trace série en Long Mode ≤ 40 ms ; `make check` vert. |
| **M1** | GDT/TSS/IDT, exceptions, `cpu_local`, LAPIC/IOAPIC, ACPI, TSC. | `#PF`/`#GP`/`#DF` interceptées ; panic dump ; tick TSC-deadline sans gigue > 100 µs. |
| **M2** | PMM, VMM, Huge Pages, PAT, map directe, heap noyau. | `UC`/`WC` vérifiés ; `SMEP`/`SMAP` déclenchent un défaut ; multiboot2 parsé. |
| **M3** | Série, PS/2, PCIe, NVMe. | Énumération PCIe correcte ; lecture/écriture NVMe ; clavier PS/2. |
| **M4** | `abi/`, `kernel/exec/`, `uaccess`, chargeur ELF, syscalls. | ELF de test en Ring 3 ; `abi_check` vert ; tests négatifs (adresse non canonique, accès user depuis Ring 0, RWX) échouent comme prévu ; syscall ≤ 400 cycles. |
| **M5** | Annexe GPU, HAL GPU, `geosrt`, moteur, graphes, streaming, HDA. | Moteur en Ring 3 sans allocation dans la boucle ; audio et GPU servis par le chemin rapide ; gigue ≤ 100 µs sur machine physique. |
| **M6** | Optimisations guidées par mesure, `docs/`, nettoyage. | Tous budgets EP mesurés et documentés ; tous tests verts ; aucune PC violée. |
| **M7 (v2)** | APs/SMP, e1000, FS lecture seule, second processus. | Boot multiprocesseur stable, réseau minimal, isolation inter-processus vérifiée. |

---

## 13. Livrables

1. Code conforme à §5, avec commentaires EC-03/EC-04.
2. `Makefile`, `tools/build_iso.sh`, `tools/iso/grub.cfg`, `boot/linker.ld`.
3. `abi/` et `tests/abi_check.c`, `tests/unit_test.sh`, `tests/global_test.sh`.
4. `build/geos.iso` démarrable ; ELF du moteur ; pack `.gap` de démonstration.
5. `docs/` : ce cahier des charges, `changes.md`, `implementation_status.md`, fiche technique, `annexe-gpu.md`, deux diagrammes.
6. Rapport de mesures de performance par jalon.

---

## 14. Résolution des points ouverts de la v1.1

| Point v1.1 | Décision v2.0 |
| :--- | :--- |
| 1. Chargeur | Tranché : GRUB2 + multiboot2 — **ADR-01**. |
| 2. SMP | Per-CPU dès M1, APs en M7 — **ADR-03**, EF-15. |
| 3. Ordonnanceur | Préemptif à priorités, runqueues per-CPU, moteur temps réel épinglé — **ADR-04**. |
| 4. Réseau e1000 | Conservé, reporté en M7, `kernel/drivers/net/` — **ADR-12**. |
| 5. Cible de test | QEMU M0–M4, physique M5+ — **ADR-13**. |
| 6. Chargeur ELF | `kernel/exec/elf_loader.c` — **ADR-06**, EF-11. |
| 7. ABI syscall | `abi/` versionné + note `.geos.abi` — **ADR-07**, AR-08, AR-12. |
| 8. Doublons fastpath | Cœur pur + `*_adapter.c`, anneau SPSC — **ADR-08**, AR-06, AR-11. |
| 9. Audio vs HDA | HDA unique backend, `kernel/drivers/audio/hda/` — **ADR-09**. |
| 10. GPU | Sous-système de première classe + `annexe-gpu.md` obligatoire — **ADR-10**. |
| 11. C++ | Subset strict sans exceptions/RTTI, `lib/geosrt` — **ADR-11**, EC-12. |
| 12. Assets | `.gap` + mmap RO + streaming DMA — **ADR-14**. |
| 13. Budgets | Chiffrés en §8 (EP-02 à EP-07). |
| 14. Chemins parasites | `docs/` source unique, racine épurée — **ADR-15**. |

**Aucun point ouvert ne subsiste.** Trois décisions sont volontairement réversibles par mesure (budgets EP, priorité du thread moteur, taille des Huge Pages) : elles seules peuvent être révisées après la première campagne de mesures de M6, par ADR documenté.

---

## Annexe A — Procédure de révision

Toute modification d'une décision de §2 exige : un ADR daté ajouté ici (contexte, décision, conséquences, coût de retour arrière), la mise à jour des exigences impactées, et l'annonce préalable à l'utilisateur (PD-07). Une décision non documentée par un ADR n'a pas valeur de référence.
