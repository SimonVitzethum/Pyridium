# Exact feature engine (GPU) - developer guide

Goal: GPU-generated chunks match Vanilla (26.3) block for block (target > 99.5 % of the non-air blocks of a region), for **any datapack**
(Terralith etc.). Nothing about a specific feature, biome, structure or block may be hard-coded: the Java side compiles the registries
(`PlacedFeature`, `Feature` objects, placement modifiers, providers, predicates, state providers) into an int table, the device side
interprets it. Vanilla feature *types* (ore, tree, disk ...) are the engine's primitives; their parameters always come from the data.
A later step JIT-compiles the same records to straight-line CUDA (NVRTC), so keep records simple and self-describing.

## Pipeline (see `gen/TileFeatures.java`, `full/FullChunkPipeline.runTiled`)
1. Terrain + carvers for the requested chunks R plus a 2-chunk ring (exact, bit-exact with Vanilla `TERRAIN` status).
2. `wg_tile_hm`: heightmaps of every tile chunk (6 types, see below) and per-chunk biome sets.
3. `wg_feat`: 9 waves (chunk colour = (cx mod 3, cz mod 3)); one thread decorates one chunk exactly like
   `ChunkGenerator.applyBiomeDecoration`: per step, features of the biomes present in the 3x3 chunks (ascending index), each with
   `WorldgenRandom(Xoroshiro)` seeded `setFeatureSeed(decorationSeed, index, step)`, positions produced by the placement modifiers.
4. Pack/heightmaps/light of the requested chunks.

## Files and ownership (edit only your own files; additive minimal edits elsewhere)
| Device (`src/main/resources/assets/pyridium/cuda/`) | Java (`src/main/java/simon/pyridium/worldgen/gen/`) | Owner |
|---|---|---|
| `wgf_core.cuh` (tile access, heightmaps, biome zoom, RuleTest, placement VM) | `FeatureCompiler`, `ProviderTable`, `TileFeatures` | core |
| `wgf_ore.cuh` | `FeatureCompiler.encodeOre` | core |
| `wgf_pred.cuh` `evalBlockPredicate` | `PredicateEncoder` | infra |
| `wgf_state.cuh` `evalStateProvider` | `StateProviderEncoder` | infra |
| `wgf_mods.cuh` `placeModExtra` | `PlacementEncoder` | infra |
| `wgf_fam_veg.cuh` (ids 0x100..0x1ff) | `VegEncoder` | vegetation |
| `wgf_fam_tree.cuh` (ids 0x200..0x2ff) | `TreeEncoder` | trees |
| `wgf_fam_misc.cuh` (ids 0x300..0x3ff) | `MiscEncoder` | misc |

New device files must be `#include`d from `wg_feat.cu` (the only translation unit); every `.cu` in that directory is compiled by Gradle
`compileCuda` with `-fmad=false -prec-div=true -prec-sqrt=true -ftz=false` (exact IEEE, no FMA contraction - required for bit equality).
Feature record: word 0 = type id (family = id >> 8), the rest is yours. Encoders: `c.addEncoder((comp, feature) -> feature instanceof X x ? words : null)`
(`Feature` objects are the configured features in 26.3: `placedFeature.feature().value()`). Helpers on the compiler:
`c.pt.intProvider/floatProvider/heightProvider(...)` (node index, sample with `pvInt/pvFloat/pvHeight(gFT, node, c.r)`), `c.pt.appendWords(int[])` (returns word
offset), `c.setOf(Predicate<BlockState>)` (bitset of block states, test with `inSet(set, state)`), `c.ruleTest(RuleTest)` / `ruleEval`,
`c.placedRef(holder)` / device `placeNested(c, pfOff, x, y, z)`, `c.stateProvider(..)` / `evalStateProvider`, `c.blockPredicate(..)` / `evalBlockPredicate`.
Anything that cannot be done exactly: `throw new ProviderTable.Unsupported("name")` -> that PlacedFeature is skipped and shows up in the
"Noch nicht portiert" log line (the to-do list). Never approximate silently.

## Exactness rules (the traps we already hit)
* **Random**: `FCtx.r` is `WRand` = `WorldgenRandom(XoroshiroRandomSource)`. WorldgenRandom extends LegacyRandomSource and only overrides `next(bits)`,
  so `rNextInt(r, bound)`, `rNextLong`, `rNextFloat`, `rNextDouble`, `rNextBool` are the *BitRandomSource* algorithms on top of `next(bits) = (int)(xoroshiro.nextLong() >>> 64-bits)` -
  NOT Xoroshiro's own `nextInt`. Use the templates in `wgv_rng.cuh`. `RandomSource.nextInt(origin, bound)` = `rNextIntRange`, `Mth.randomBetween*` helpers exist.
  Positional/noise random (`PositionalRandomFactory`, `NormalNoise`) is a different thing (pure Xoroshiro, `Xo` in `wg_exact_random.cuh`).
* **Evaluation order**: Java fixes operand order, C++ does not. Every expression with more than one random draw or side effect must be split into statements in Vanilla order.
  Argument evaluation order matters too (e.g. `f(random.nextInt(), random.nextInt())`).
* **Types**: copy Java's float/double/int/long types exactly (a `float` field times a `double` is a double product; `(float)` casts; integer overflow wraps - use `jmul32/jmul64`).
  `Math.sin/cos/log/sqrt` -> CUDA double `sin/cos/log/sqrt`; `Mth.sin/cos` -> `mthSin/mthCos` (table). `Mth.floor/ceil` -> `mthFloor` / write ceil explicitly.
* **PlacementModifier**: `FeaturePlacer` is a depth-first stack walk; a modifier computes all its outputs first (draws included), then they are processed in order.
* **World access** (`wgf_core.cuh`): `getBlock(x,y,z)` (air outside tile/height), `setBlock(c,x,y,z,state)` = `WorldGenRegion.setBlock` (write zone = 3x3 chunks around the decorated one,
  maintains live heightmaps), `setBlockRaw` = `LevelChunkSection.setBlockState` (no heightmaps, no zone check - use only where Vanilla uses sections directly, like OreFeature),
  `canWrite`, `outsideBuildHeight`, `getHeight(type,x,z)` (= `Level.getHeight`: first free y above the highest matching block). Heightmaps: `HM_WSG`/`HM_OFWG` (the *_WG types) are **frozen**
  after carving, `HM_WS/HM_OF/HM_MB/HM_NL` are live (maintained by `setBlock`, same update rule as `Heightmap.update`). Features use both kinds; take the type the Vanilla code names.
* `biomeAt(x,y,z)` = `level.getBiome(pos)` (zoomed, fiddled); biome index space = `ExactBiomePipeline` biome list. Biome-dependent data (temperature, precipitation, grass colour...) must come
  from tables compiled from the registries (never hard-code biomes).
* State flags `gFlg[state]` (`FullTables.F_*`) exist for air/fluid/motion/leaves/heightmap predicates; add tables via the compiler (`setOf`) rather than hard-coded ids.
* Block state ids are `Block.BLOCK_STATE_REGISTRY` ids; never hard-code them on the device, pass them through records.
* Stack: per-thread stack is 16 KB (`cuCtxSetLimit`); big arrays (e.g. ore `tested` bitset) are fine up to a few KB; recursion is allowed but bounded.

## Test loop (GPU shared: all runs take the lock in the main checkout, one at a time)
```
# reference: Vanilla places only the listed Feature classes (FeaturePlacerFilterMixin); status FEATURES = decoration done
CMP_EXTRA_JVM="-Dpyridium.cmpStatus=FEATURES -Dpyridium.onlyFeatureClasses=OreFeature" tools/cmp_run.sh vanilla build/scratch/van_x.bin
# GPU: same filter on the compiler side (FeatureCompiler honours the property too)
CMP_EXTRA_JVM="-Dpyridium.cmpStatus=FEATURES -Dpyridium.fullMode=exact -Dpyridium.onlyFeatureClasses=OreFeature" tools/cmp_run.sh gpu build/scratch/gpu_x.bin
python3 tools/cmp_chunks.py build/scratch/van_x.bin build/scratch/gpu_x.bin 25     # diff by block pair and y band
```
Region = 17x17 chunks around (0,0) (`CMP_AT`, `CMP_R`); first GPU run after changing a `.cu` file costs ~40 s (driver PTX JIT, cached afterwards).
`tools/cmp_chunks.py` metric "non-air union" is the strict one. Vanilla vs Vanilla differs by ~0.11 % (overlapping ore blobs depend on generation order), so < 0.2 % per family is the noise floor.
Judge a family by its own block types (see how `ore` was verified: per-type counts `vanilla / gpu / both`), not only by the global number: structures (still approximate) and terrain
beardifier effects add unrelated differences near villages/trial chambers - restrict to chunks with few diffs if needed. The unfiltered run (no `onlyFeatureClasses`) is the end goal.
Worktrees: `ln -s <main>/.mcsrc .mcsrc`, `ln -s <main>/.mcassets .mcassets` (both git-ignored); pass the save explicitly or rely on the default (main checkout's `run/saves/Pyridium Test`).
Vanilla source for porting: `.mcsrc/net/minecraft/...` (decompiled 26.3, read the real code; do not port from memory).

## Open items
The to-do list is the "Noch nicht portiert" log line printed when the engine starts (`pyridium/feature-compiler` in `build/cmp-run.*/logs/latest.log`).
Status, measurements, plan and tools: `docs/EXACT_GENERATION.md`.
