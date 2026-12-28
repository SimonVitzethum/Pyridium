# How Pyridium renders

**Parts.** `src/client` holds the Java side, `native/world` turns Minecraft's data into Pyrit's, `native/gui` draws
the interface with CUDA, `native/renderer` is a copy of Pyrit (its commit is in `VERSION`; change it there, not here).
Pyrit itself knows nothing about Minecraft.

**One field for everything.** The world is a field of cells, one per block, stored as a compressed graph in which equal
parts exist once. Rays walk it on the RT cores: near the camera through real triangles, far away through voxels whose
size follows from the pixels of the picture. There are no fixed levels of detail.

**Loaded chunks** (`SectionSync`) are handed over section by section within a time budget. **Everything else**
(`ChunkStore`, `regions.zig`) is read from region files by background threads, packed and written to the field cache.
A cached region is used only if its region file has not changed since and blocks still look the same. Saves are only
ever opened for reading.

**The far view** (`rings.zig`) consists of rings around the camera, each with cells twice as wide as the one before. A
ring begins where its cells are no larger than a pixel, so their number and radii follow from the height of the
picture. `farView` only cuts off the outermost ring, so changing it leaves the others as they are. The first has cells of one block. Within the field, rings stand in for regions whose exact terrain is still
missing and give their memory back once it is there. Their columns come from `pg_land` in Pyridgen, which computes only
the land form, surface and growth. When the camera moves on, old tiles stay until their replacement is complete; before
the field itself moves, stand-ins for all of it are prepared out of sight.

**Looks on demand** (`BlockLook`, `kinds.zig`). Minecraft has tens of thousands of block states, Pyrit takes 4095
materials. So a shape gets its cell, materials and textures when it first comes into view. The numbers given to shapes
are kept in a file next to the field cache, so that cached regions stay valid.

**Shapes.** Parts of a model along the axes become voxels, 16 per block edge; they are exact because models are made of
such boxes. Slanted quads become triangles. Water and lava get a round surface through the heights of the four corners
that Minecraft computes, with matching slopes between neighbours. Far away these shapes use their voxels.

**Animated textures.** Pictures are painted by a background thread when a block is first seen, and take at most
256 MiB of video memory together. Blocks beyond that stand still. Pictures that Minecraft blends are switched.

**Entities and particles** (`EntityScene`, `ParticleScene`) are Minecraft's own models, given to Pyrit as moving bodies
and as particles. They cast shadows and appear in mirrors.

**Bobby.** `ChunkStore` uses `.bobby/<server>/<seed>/<namespace>/<dimension>`. If Bobby is installed it does the writing.
