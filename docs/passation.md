# GEOS — Document de passation pour la phase de développement

**Version 1.0 — 3 décembre 2026**
Objet : permettre de reprendre le développement dans une nouvelle conversation sans perdre aucune décision prise jusqu'ici.
À lire **avant** toute première ligne de code.

---

## 1. Le projet en dix lignes

GEOS est un système d'exploitation **bare-metal x86_64 (Long Mode)** dont le but n'est pas d'être universel mais de servir de socle à un **moteur de jeu greffé sur le système**. Noyau monolithique, image en higher-half, isolation Ring 0 / Ring 3, pilotes NVMe / HDA / GPU, moteur C++ en Ring 3.

Trois contraintes gouvernent tout :
1. **La performance du moteur arbitre chaque choix de code** (règle n°1 du projet).
2. **Rien ne doit être imprévisible dans la boucle** : pas de pagination à la demande, pas d'allocation en régime.
3. **Une seule frontière noyau ↔ moteur**, matérialisée par le dossier `abi/`.

Langue des échanges : **français** (anglais seulement si demandé). Langue du code et des commentaires : **anglais**.

---

## 2. Les 16 décisions verrouillées

Chacune a sa justification complète dans le cahier des charges v2.0. Ne pas les rediscuter sans ADR documenté (annexe A du cahier des charges).

| ID | Décision |
| :--- | :--- |
| ADR-01 | Amorçage **GRUB2 + multiboot2**, entrée en mode protégé 32 bits, montée en Long Mode par `boot/asm/boot.asm`. |
| ADR-02 | Noyau **monolithique**, image à `0xFFFFFFFF80000000`, map physique directe à `0xFFFF800000000000`, pagination 4 niveaux, LA57 désactivé. |
| ADR-03 | **Per-CPU dès M1** : `cpu_local` en `GS`, un TSS et des piles IST par CPU, spinlocks. AP en M7. |
| ADR-04 | Ordonnanceur **préemptif à priorités**, runqueues par CPU, moteur = tâche la plus prioritaire, épinglée. |
| ADR-05 | **Aucune pagination à la demande** : tout `PT_LOAD` pré-fauté, pile préallouée avec garde, pas de swap. |
| ADR-06 | Chargement dans un domaine dédié **`kernel/exec/`** (`elf_loader`, `process`, `thread`), plus `mm/uaccess.c`. |
| ADR-07 | ABI dans **`abi/`**, version vérifiée à l'exec via la note `.geos.abi`. |
| ADR-08 | **`fastpath/` = cœur pur partagé**, les `*_hal.c` du noyau deviennent des adaptateurs renommés `fastpath_*_adapter.c`. |
| ADR-09 | **Intel HDA est l'unique backend audio v1**, renommé `kernel/drivers/audio/hda/`. Le préfixe `direct_` disparaît. |
| ADR-10 | **GPU = sous-système de première classe** ; une `docs/annexe-gpu.md` est obligatoire **avant M5**. |
| ADR-11 | C++ en **subset strict** : pas d'exceptions, pas de RTTI, `lib/geosrt` fournie par le projet. |
| ADR-12 | **e1000 conservé mais reporté en M7**, module `kernel/drivers/net/`. |
| ADR-13 | **QEMU pour M0–M4**, **machine physique obligatoire à partir de M5**. |
| ADR-14 | Assets en **pack `.gap`**, index en tête, payload mappé RO, streaming DMA. |
| ADR-15 | **`docs/` = source unique de documentation** ; racine limitée à `Makefile`, `README.md`, `rules.txt`. |
| ADR-16 | **Temps sur TSC**, réveils par `IA32_TSC_DEADLINE`, noyau *tickless*. |

---

## 3. Documents produits (à récupérer avant de commencer)

| Fichier | Contenu | Rôle |
| :--- | :--- | :--- |
| `docs/cahier-des-charges.md` (livré ici sous `Cahier_des_charges_GEOS_v2.0.md`) | Spécification contractuelle : principes, 16 ADR, EF/AR/ET/EP/EC/PD/PC, jalons, budgets | La loi du projet |
| `docs/class_diagram_geos_v2_en.mmd` | Diagramme de classes Mermaid, 8 espaces de noms | Vue structurelle |
| `docs/sequence_diagram_geos_v2_en.mmd` | Séquence boot → Ring 3 → boucle de frame → complétion asynchrone | Vue dynamique |
| `docs/reference_structures_fonctions_geos.md` | ~40 structures détaillées, constantes, 24 variables globales, **152 fonctions `F-001…F-152`**, 33 macros | Le plan de travail concret |
| `docs/fiche-technique-architecture-x86_64-bare-metal.md` | Fiche d'origine : registres, MSR, structures `packed`, pièges | La référence matérielle |

Les deux `.mmd` ont été rendus avec `mmdc` : syntaxe validée. Les PNG de contrôle existent à côté.

**À joindre dans le nouveau chat** : ces cinq fichiers (ou au minimum le cahier des charges v2.0 et le référentiel structures/fonctions).

---

## 4. Règles de travail (reprises de `rules.txt` + les ajouts)

Ces règles sont la loi, pas des suggestions.

1. Tout code — assembleur, C ou C++ — est pensé pour la performance maximale du moteur.
2. Tout le code est **en anglais**, noms compris.
3. Commentaires **simples, sans formatage** : un bloc de plusieurs lignes au début de chaque étape logique, une ligne courte en fin de ligne critique seulement.
4. Découpage strict : **une macro / procédure / fonction = une tâche précise**. Jamais deux choses différentes.
5. Après le bootstrap : **une seule fonction/procédure à la fois**, toujours.
6. Pour chaque fonction : **écrire d'abord le test unitaire** (`tests/unit_test.sh`), puis le code, puis tester, puis mettre à jour `tests/global_test.sh` si nécessaire, puis test global par l'utilisateur.
7. Deux scripts à ces chemins exacts : `tests/unit_test.sh` (évolue à chaque unité) et `tests/global_test.sh` (stable).
8. Si un fichier temporaire est nécessaire, **le signaler** ; c'est l'utilisateur qui le crée.
9. Aucune régression : le test global reste vert.
10. Tout changement de signature publique, de GDT/IDT, d'ABI ou de convention d'appel est **annoncé avant** d'être appliqué.

Outillage : NASM, cross-compilateurs C/C++ vers `x86_64-elf`, `ld` avec `boot/linker.ld`, `Makefile` à la racine, ISO via `tools/build_iso.sh`.

---

## 5. État réel du dépôt — attention

L'arborescence transmise montre des modules **déjà existants** (`kernel/`, `boot/`, `userland/engine/`, des `.o` dans `build/`). Rien de nouveau n'a été codé pendant cette phase : seuls des documents ont été produits.

**Avant d'écrire quoi que ce soit**, faire dans cet ordre :
1. Lire `docs/implementation_status.md` et `docs/changes.md` — ils disent ce qui fonctionne réellement.
2. Confronter l'existant au §5 du cahier des charges v2.0 : plusieurs écarts sont **normatifs** et demandent des renommages ou des créations.
3. Ne jamais supposer que le dépôt est vierge, ni que les noms de fichiers correspondent déjà à la cible.

**Écarts à traiter (dans cet ordre, un par un) :**

| Écart | Action attendue |
| :--- | :--- |
| Pas de dossier `abi/` | Créer `abi/` (types, statuts, numéros d'appel, version), c'est le préalable de M4 |
| Pas de `kernel/exec/` | Créer le domaine (elf_loader, process, thread), déplacer ce qui s'y rattache |
| Pas de `kernel/drivers/net/` | Créer au moment de M7, pas avant |
| `direct_audio_dma_hal` et `fastpath_audio_hal` | Renommer selon ADR-09 et ADR-08, **une fois l'accord explicite obtenu** |
| Pas de `lib/geosrt` | Créer au début de M5 |
| Doublons `docs/rules.txt`, fiche en double à la racine, chemin parasite `home/bushido/...` | Supprimer, `docs/` devient la source unique (ADR-15) |
| Pas de chargeur ELF alors que le moteur existe | C'est EF-11 / `F-073…075`, à créer en M4 |

---

## 6. Par où commencer concrètement

L'ordre est déjà encodé dans la numérotation du référentiel : `F-001` → `F-152`. Les cinq premières unités, si le dépôt est vierge côté noyau :

| Unité | Fonction | Test à écrire avant |
| :--- | :--- | :--- |
| 1 | `F-001` `_start` | GRUB charge le noyau, le magic multiboot2 `0x36D76289` est lu, arrêt volontaire avant toute autre initialisation |
| 2 | `F-015` `serial_init` | Sortie d'un caractère sur COM1, vérifiée à l'octet |
| 3 | `F-016` `serial_write` | Chaîne complète, longueur exacte, aucun caractère perdu |
| 4 | `F-003` `build_page_tables` | Les 4 niveaux sont cohérents : chaque entrée pointe une table alignée 4 Kio |
| 5 | `F-004` `enable_long_mode` | `CS.L == 1` après le far jump, `CR0.PG == 1`, adresse de saut canonique |

Règle de progression : **on ne passe à l'unité suivante que quand le test global est vert**.

---

## 7. Pièges à ne pas refaire

1. **Croire que le dépôt est vierge** — il contient déjà du code, à confronter au cahier des charges.
2. **Renommer sans accord** — les renommages ADR-08/09 touchent des fichiers existants et doivent être annoncés (règle 10).
3. **Coder plusieurs fonctions dans un même tour** — c'est explicitement interdit après le bootstrap.
4. **Traiter la performance comme une intention** — elle se mesure : chaque chemin chaud doit produire un chiffre (cycles TSC), pas une affirmation.
5. **Oublier que `SYSCALL` ne change pas `RSP`** — `cpu_local.kernel_rsp` doit être réécrit à chaque commutation, sinon deux threads partagent une pile et corrompent le noyau (PC-13).
6. **Écrire `sysret` au lieu de `o64 sysret` en NASM** — retour silencieux en Compatibility Mode (PC-02).
7. **Supposer une adresse non canonique « presque bonne »** — `#GP` en Ring 0 avant tout changement de privilège (PC-03).

---

## 8. Ce qui reste réversible (et rien d'autre)

Seules trois choses peuvent être révisées, et uniquement après la campagne de mesures de M6, par ADR :

1. Les **budgets chiffrés** (§8 du cahier des charges : syscall, latence d'interruption, gigue de frame).
2. La **priorité exacte du thread moteur** et le quantum des threads normaux.
3. La **taille des Huge Pages** allouées au noyau (2 Mio vs 1 Gio).

Tout le reste est figeant. Une modification non documentée par un ADR n'a pas valeur de référence.

---

## 9. Message d'amorçage pour le nouveau chat

À copier tel quel, avec les fichiers joints :

> Projet GEOS — reprise du développement. Pièces jointes : cahier des charges v2.0, référentiel structures/fonctions, deux diagrammes Mermaid, fiche technique x86_64.
>
> Règles : code et commentaires en anglais, échanges en français. Un seul objet à la fois : tu écris d'abord le test unitaire dans `tests/unit_test.sh`, tu me donnes ensuite le code de la fonction, je teste, puis tu mets à jour `tests/global_test.sh` si nécessaire. Une fonction fait une seule tâche. Les décisions sont verrouillées par ADR : tu ne les rediscutes pas sans me le signaler explicitement.
>
> Avant de coder, lis `docs/implementation_status.md` et confronte l'existant au §5 du cahier des charges : plusieurs écarts sont normatifs (dossier `abi/`, `kernel/exec/`, renommages audio/gpu, suppression des doublons de `docs/`).
>
> Commence par l'unité `F-001` (`_start` dans `boot/asm/boot.asm`) : écris d'abord son test unitaire, puis le code.

---

## 10. Journal de la session (pour situer le contexte)

1. **Analyse des sources** — deux fichiers fournis : une fiche technique x86_64 (registres, structures `packed`, transition Ring 0/3, pagination, pièges) et `rules.txt` (nom GEOS, performance prioritaire, workflow par fonction, deux scripts de test). Premier cahier des charges produit en croisant les deux, avec des points ouverts plutôt que des inventions.
2. **Intégration de l'arborescence réelle** — l'arbre du dépôt tranche le débat sur le chargeur (GRUB/multiboot2) et révèle six incohérences avec la fiche : pas de pilote réseau, pas de chargeur ELF, pas d'ABI partagée, doublon `fastpath/`, audio nommé autrement que la fiche, GPU absent de la spécification.
3. **Version long terme** — 16 ADR tranchent les 14 points ouverts, budgets de performance chiffrés, procédure de révision figée.
4. **Diagrammes** — classes (8 espaces de noms) et séquence (boot → Ring 3 → frame), validés par rendu `mmdc`.
5. **Référentiel de données et de fonctions** — 152 fonctions numérotées dans l'ordre de création, chacune avec contrat, contexte d'exécution et codes d'erreur : c'est le plan de travail qui sert de point de départ à la phase suivante.
