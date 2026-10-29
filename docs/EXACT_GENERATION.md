# Exakte GPU-Generierung (Vanilla-Übereinstimmung): Stand und Plan

Stand: 2026-10-19, Branch `terrain-exact`. Dieses Dokument beschreibt Ziel, Architektur, Messwerte, Werkzeuge, bekannte Abweichungen und
den Plan. Das ältere Design in `GPU_WORLDGEN.md` nennt Bitgleichheit „kein Ziel“ - das gilt für den Weltgenerator der LOD-Ferne
(`wg_lod_*`), **nicht** für den hier beschriebenen exakten Pfad.

## Ziel und Vorgaben

Der GPU-Pfad soll Vanilla-26.3-Chunks Block für Block reproduzieren (Ziel > 99,5 % der Nicht-Luft-Blöcke einer Region), für **jedes
Datapack** (z. B. Terralith), mit mindestens 20 000 Chunks/s. Vorgaben des Auftraggebers, die den Entwurf bestimmen:

* Terrain, Features und Strukturen kommen ausschließlich aus Registries/Datapacks. Nichts ist für einzelne Features, Biome, Blöcke oder
  Strukturen hartcodiert; die Engine kennt nur die Vanilla-Feature-*Typen* als parametrisierte Bausteine.
* Strukturen werden aus Template-Pools/Jigsaw-Blöcken der Datapacks erzeugt, keine handgeschriebenen Strukturen im Code.
* Datapacks sollen JIT (NVRTC) für die Pipeline kompiliert werden können (Plan, siehe unten).
* Aktiver Code ist nur Java, Zig oder CUDA→PTX/SASS. Python/Bash sind reine Entwicklerwerkzeuge (`tools/`) und werden durch Java ersetzt.
* Nichts auf der CPU, alles auf der GPU (CPU nur bei 20k Chunks/s und doppelt so schnell). Host-RAM maximal 1-4 GiB; Chunks gehen direkt in
  den HashDAG und werden nie dauerhaft gespeichert.
* Chunks werden parallel berechnet, keine serielle Generierung; überlappende Inhalte an Chunkgrenzen dürfen als Ausnahme parallel laufen.
* FP64 vermeiden (sehr teuer): int12 für chunk-relative Koordinaten, int32 sonst, int64 nur bei Überlauf, FP32/BF16/TF32 statt FP64.
* Kernel fusionieren und unabhängige Stufen parallel auf mehreren Streams starten.

## Pipeline (Tile-Modus, `full/FullChunkPipeline.runTiled`, `gen/TileFeatures`)

1. **Biome** (`ExactBiomePipeline`): Klimafunktionen + R-Baum auf dem Quart-Raster, bitgenau.
2. **Terrain** (`ExactTerrainPipeline`): Dichte, Aquifer, Oberflächenregeln, bitgenau zu Vanilla (`NoiseBasedChunkGenerator.buildTerrain` ohne Carver).
3. **Carver** (`gen/CarverGpu`, `wg_carve_exact.cu`): Vanillas `CaveWorldCarver`/`CanyonWorldCarver` bitgenau. Jeder Tunnel wird einmal pro
   Quell-Chunk simuliert und per Scatter in die Carving-Masken aller Ziel-Chunks (≤ 8 Chunks entfernt) geschrieben (statt wie Vanilla
   pro Ziel-Chunk neu: ~100× weniger Arbeit). Die Quellbiome (Biom bei Quart (4cx, 0, 4cz)) liefert die Biom-Pipeline im Punktmodus auf der GPU.
   Die Maske wird im Aquifer-Pass 4 mit `computeSubstance(x,y,z,0.0)` angewendet.
4. **Tile**: die angeforderten Chunks plus 2 Chunks Rand liegen in einem Gerätepuffer (Zustände, Biome, Heightmaps), damit Features über
   Chunkgrenzen lesen und schreiben können.
5. **Strukturen**: GPU-Strukturstarts/Jigsaw-Löser (`structures/`, `wg_struct_*`), Beardifier-Daten fürs Terrain, Blöcke per `wg_full_struct`.
6. **Features** (`wgf_*.cuh`, `wg_feat.cu`, `gen/FeatureCompiler`): Vanillas `applyBiomeDecoration` je Chunk: je Schritt die PlacedFeatures der in
   den 3×3 Chunks vorkommenden Biome in aufsteigendem Index, jedes mit `WorldgenRandom(Xoroshiro)` und `setFeatureSeed(decorationSeed, index, step)`.
   Die Registries werden **einmal** in eine Int-Tabelle kompiliert, die Geräteseite interpretiert sie (`docs/EXACT_FEATURES.md`).
7. **Ausgabe**: Heightmaps, Licht, Palette/Bit-Packung pro 16³-Sektion (`wg_full_pack`), Kopie in Minecrafts Container nur für den Server-Pfad.

## Zufall und Numerik (die Stellen, an denen Bitgleichheit scheitert)

* `WorldgenRandom(Xoroshiro)` erbt `LegacyRandomSource` und überschreibt nur `next(bits)`; `nextInt(bound)`, `nextLong`, `nextFloat` sind die
  `BitRandomSource`-Algorithmen auf den oberen Bits des Xoroshiro-Longs, **nicht** Xoroshiros eigenes `nextInt` (`wgv_rng.cuh`).
* C++ lässt die Auswertungsreihenfolge offen, Java legt sie fest: jeder Ausdruck mit mehreren Zufallsziehungen ist in Anweisungen zerlegt.
* Übersetzt wird mit `-fmad=false -prec-div=true -prec-sqrt=true -ftz=false` (kein FMA-Zusammenziehen).
* Heightmaps: die `*_WG`-Typen sind nach den Carvern eingefroren, die vier `FINAL`-Typen werden live gepflegt (`Heightmap.update`).
* Block-/Placement-Daten (Tags, Prädikate, would_survive, has_sturdy_face) werden generisch aus Vanillas Code zur Ladezeit in Tabellen
  übersetzt, nie für einzelne Blöcke hartcodiert.

## Messwerte (Region 17×17 Chunks, strenge Metrik „Nicht-Luft-Vereinigung“)

| Test | Übereinstimmung |
|---|---|
| Vanilla gegen Vanilla (Rauschboden, reihenfolgeabhängige Erz-Überlappung) | 99,886 % |
| TERRAIN (Rauschen + Oberfläche + Aquifer + Carver) | 99,77 % (Rest: Beardifier an Strukturen, inzwischen angebunden) |
| Nur Strukturen + Terrain + Carver (alle Features gefiltert) | 99,58 % |
| **Alle Features + Strukturen (FULL), Region (0,0)** | **99,42 %** |
| FULL, Region (−900, 300) (Ozean) | 99,53 % |
| FULL, Region (1500, 1200) (Ozean, kleine Insel) | 99,53 % |
| Carver-Maske gegen Vanillas Java-Carver (Orakel `carverCheckAt`) | 35 von 63 295 Bits abweichend |
| Erze je Typ (Orakel-Statistik) | 92-99,8 % |

Visuell: `build/scratch/viz*.png` (aus den Blockdumps, Vanilla | GPU | Differenz) und Renderer-Aufnahmen unter `build/renderer-check.*/shots/`.
Der HashDAG-Renderer kann eigene Darstellungsfehler haben; belastbar sind die Blockdump-Vergleiche.

### Feature-Abdeckung

241 von 260 PlacedFeatures des Overworlds werden exakt portiert (Erze, Bäume mit allen Trunk/Foliage/Root-Placern und Dekoratoren, Vegetation,
Selektoren, Scheiben, Seen, Quellen, Eis, Geoden, Tropfstein, Fossilien, Pilze, Korallen, ...). Nicht portiert (werden geloggt statt ungenau gerechnet):
`MossyCarpetBlock` (Region-Zufallsstrom), `clamped_normal`-IntProvider (2), `NoOpFeature`, `SculkPatchFeature` und der Sculk-Spreader,
`root_system` mit hängender Wurzel, eine Template-Formänderung (`sand`), `pale_moss` mit Bodenfleck, sowie 10 verschachtelte Features, die daran hängen.

### Bekannte Abweichungen

* **Mineshaft** (Nicht-Jigsaw-Struktur): Vanilla-`cave_air`-Korridore fehlen, Planken/Zäune/Schienen teils verschoben. Das sind ~0,3 % der Blöcke und
  der größte Posten der Restabweichung. Die hand-codierte Mineshaft-Erzeugung widerspricht der Vorgabe „Strukturen nur aus Daten“ und soll durch
  exportierte Daten ersetzt werden.
* Reihenfolgeabhängige Überlappungen (Andesit/Diorit/Granit-Blobs, Bäume an Nähten) liegen im Rauschboden von Vanilla selbst.
* Parallel überlappend gerechnete Chunk-Nähte sind erlaubt (Vorgabe), können bei Neuerzeugung leicht abweichen.
* `has_sturdy_face` für 199 formdynamische Zustände wird mit leerer Umgebung ausgewertet.

## Geschwindigkeit (ehrlich: noch weit unter dem Ziel)

### Aktuelle Ausgangsmessung (2026-10-29)

Auf `1e5536f`, NVIDIA GeForce RTX 5070 Laptop GPU (sm_120), lieferte der exakte
Vollchunk-Selbsttest **1 303 Chunks/s**: 3 380 angeforderte Chunks in 2 593,4 ms,
169 Chunks pro Tile, inklusive Synchronisierung und Download. Die GPU wurde mit
anderen Prozessen geteilt. Dies ist ein einzelner Lauf, kein garantierter Durchsatz;
das Ziel liegt nun bei 20 000 Chunks/s. Der Test verwendet einen zusammenhängenden
Bereich ab Chunk `(4000, 0)` und ist kein Datapack- oder Blockvergleich.

Der Compiler meldete 241 von 260 PlacedFeatures als portiert; weitere 11
Strukturprozessor-Regeln mit Welt-/Positionsprädikaten wurden übersprungen. Der
Durchsatz ist deshalb **kein Nachweis vollständiger Datapack-Unterstützung**.
Das Tile-Wandzeitprotokoll meldete 54,7 ms Strukturvorbereitung, 42,1 ms Terrain
und 41,0 ms Features/Ausgabe je Tile. Diese Zahlen enthalten auch Aufwärm- und
Profiliterationen und mögliche Wartezeiten auf GPU-Arbeit; sie sind nicht direkt
als additive Aufteilung der obigen Durchsatzmessung zu interpretieren.

Reproduktion (der Testlauf verwendet eine Wegwerfkopie des Spielstands):

```sh
CMP_R=0 CMP_EXTRA_JVM='-Dpyridium.fullMode=exact -Dpyridium.fullSelfBench=true -Dpyridium.fullProfile=true -Dpyridium.autoQuit=90' \
  bash tools/cmp_run.sh gpu build/scratch/none
```

Die `SelfBench`- und `Noch nicht portiert`-Zeilen stehen im am Ende angegebenen
`latest.log`. Für einen Kompatibilitätsnachweis müssen zusätzlich Vanilla- und
GPU-Blockdumps für jedes getestete Datapack verglichen werden.

Ältere Messung mit `-Dpyridium.fullSelfBench=true` (GPU-only, 64-Chunk-Stapel, nur Erz-Features): **35 Chunks/s**. Aufteilung je 64-Chunk-Stapel:
Terrain+Aquifer+Surface ~8 ms (0,13 ms/Chunk), Carver-Simulation 20-28 ms, Feature-Phase 9 Wellen à 150-190 ms mit je nur ~12 Threads
(ein Thread dekoriert einen ganzen Chunk seriell, latenzgebunden). Mit allen 241 Features und Land (Bäume) ist die Feature-Phase deutlich langsamer:
im Test-Harness (inkl. Minecraft-Chunksystem) 1,6-3,3 Chunks/s. FP64 ist der nächste Hebel: Anteil im SASS Carver 12 %, Aquifer 8 %, Surface 13 %, Features 3 %.

### Plan zur Beschleunigung (in dieser Reihenfolge)

1. Feature-Profil je PlacedFeature (clock64-Zähler) → Hotspots finden.
2. **Gitter-Modus** (Branch `wip-grid-refactor`, unfertig/ungetestet): Terrain-Rechtecke mit Indexarithmetik statt CPU-Tabellen (Biom-Slots,
   Oberflächentabelle, Wellenlisten), eine Kernel-Kette je Tile ohne CPU-Sync, Dekoration in **einem** Launch über alle Chunks (keine 9 Wellen,
   Nahtabweichungen erlaubt).
3. Features: Warp pro Chunk, unabhängige Versuche (Erze/Platzierungen) auf Lanes parallel, Anwenden in Vanilla-Reihenfolge; große Tiles
   (Tausende Chunks gleichzeitig), 16-Bit-Zustände.
4. FP64 → FP32/Ganzzahl, jeweils gegen Vanilla gemessen (Orakel + Region-Diff, ≥ 99,5 %).
5. Kernel fusionieren, Stufen auf mehreren Streams überlappen; Module als SASS-Fatbin (Standard in `build.gradle`: sm_86/89/120 + PTX; das
   Treiber-JIT des großen Feature-Moduls braucht sonst > 19 GB Host-RAM).
6. JIT: aus den Records des `FeatureCompiler` CUDA-Quelltext mit eingebackenen Konstanten erzeugen (NVRTC), Cache nach Datapack-Hash.
7. Ausgabe direkt als Voxelliste/Haut in den HashDAG (Pyrit-`generate`-Callback), kein CPU-Chunkspeicher.

## Werkzeuge

| Werkzeug | Zweck |
|---|---|
| `tools/cmp_run.sh <gpu\|vanilla> out.bin` | erzeugt eine Region (Wegwerf-Save-Kopie, GPU-Sperre) und schreibt alle Blockzustände (`full/ChunkCompare`); Umgebung `CMP_AT=cx,cz`, `CMP_R`, `CMP_EXTRA_JVM`, `CMP_DATAPACK=a.zip,b.zip` |
| `tools/cmp_chunks.py ref.bin test.bin [N]` | Diff nach Blockpaar und y-Band, strenge Metrik |
| `tools/gc.sh` | kompiliert unter der Test-Sperre (nie während eines Laufs kompilieren: es zerstört `build/classes`) |
| `tools/nbt_enable_pack.py` | aktiviert ein Datapack in `level.dat` einer Save-Kopie |
| `-Dpyridium.cmpStatus=TERRAIN\|FEATURES\|FULL` | Chunk-Status des Dumps |
| `-Dpyridium.onlyFeatureClasses=A,B` | Vanilla (Mixin `FeaturePlacerFilterMixin`) und GPU setzen nur die genannten Top-Level-Feature-Klassen (Isolation einer Familie) |
| `-Dpyridium.carverCheckAt=cx,cz` | Orakel: GPU-Carver gegen Vanillas Java-Carver, Maske für Maske |
| `-Dpyridium.fullSelfBench=true`, `-Dpyridium.fullProfile=true` | GPU-only-Durchsatz, Stufenzeiten |
| `-Dpyridium.testAutoConfirm=true` | beantwortet die Backup/Experimental-Abfrage bei Datapack-Welten im Headless-Test |
| `-Pcubin=none\|120\|true` | nur PTX / SASS für sm_120 / viele Architekturen |

Test-Hinweis: Terralith 2.6.5+26.3 (Modrinth, Datapack) liegt für Tests unter `build/scratch/Terralith.zip`. Ein End-to-End-Lauf mit Terralith ist noch nicht
ausgewertet (die Läufe standen hinter anderen GPU-Tests in der Warteschlange).

## Offene Punkte

* Geschwindigkeit (siehe Plan), Terralith-Auswertung, Mineshaft-/Strukturdaten statt hand-codierter Kernel, restliche 19 Features, JIT,
  HashDAG-Ausgabe, Terrain-Ring-Cache für Einzelanfragen des Servers, Ersatz der Python/Bash-Werkzeuge durch Java, Entfernen der alten
  Näherungsstufen (`wg_full_ore/decor/carve`, Fast-Modus, Erz-Heuristik in `FullTables`).
* `.mcassets` im Projektwurzelverzeichnis ging bei einem Merge-Unfall (Symlink-Commit) verloren; das Projekt liest es nirgends, es kann bei Bedarf neu geladen werden.
  `.mcsrc` wurde aus `../Vulkanfish/.mc263src` wiederhergestellt.
