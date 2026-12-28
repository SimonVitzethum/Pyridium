# Pyridium

Path-traced renderer for Minecraft Java 26.4.1 as a Fabric client mod. It draws the whole picture – world,
entities, particles, interface – on the GPU without OpenGL or Vulkan. The world is rendered by
Pyrit (`native/renderer`), an engine written in Zig and hand-written PTX (CUDA + OptiX).

- **World:** loaded chunks, and beyond them everything that was ever saved, up to 512 chunks away. In single player
  Pyridgen (included) computes what was never generated.
- **Far view:** in single player the land goes on for 16,384 chunks in every direction, to the horizon. Beyond 512
  chunks it shows the shape of the land, water, surfaces and trees, but neither buildings nor what players changed.
  The Nether and servers end at 512 chunks.
  *Far View* in the video settings (or `farView` in `config/pyridium.properties`) sets how far it reaches: up to
  32,768 chunks, or nothing beyond what the game itself loads. It takes effect immediately.
- **Far chunks** come from the region files of the save (read only) or, on servers, from Bobby's `.bobby` folder.
  If Bobby is not installed, Pyridium writes received chunks there itself, in the same format.
- **Field cache:** the compact form of far regions is kept in `<game directory>/pyridium-cache`. It can be deleted
  at any time and is rebuilt from the region files.
- **Blocks** take their look from the block models and the resource pack, including block states, normal and specular
  maps (LabPBR) and animated textures. Slanted quads (plants, fire, wall torches) are real triangles, and so are
  water and lava, with round slopes where they flow. Waves are part of the shading of water.

## Requirements

Linux (Wayland) or Windows, x86_64 with AVX2, NVIDIA RTX GPU with a current driver, JDK 25, Zig 0.17.1, Minecraft 26.4.1, Fabric Loader 0.20.0.
Neither the CUDA toolkit nor the OptiX SDK is needed. One jar holds the libraries for both systems; the Windows ones are cross-compiled on Linux and tested under Wine only.

## Build, run, test

```bash
./gradlew build        # mod JAR, builds the native libraries as well
./gradlew runClient    # client
( cd native && zig build test )                              # native tests
bash tools/check_renderer.sh 'run/saves/Pyridium Test'       # headless Full HD run on a disposable copy of a save
bash tools/sync_pyrit.sh                                     # copy Pyrit from ../Pyrit into native/renderer
```

`check_renderer.sh` never touches the save it is given. Its options are at the top of the script.

## Options

| JVM flag | Meaning | Default |
|---|---|---|
| `-Dpyridium.maxTextureSize=N` | largest block texture in pixels | 256 |
| `-Dpyridium.budgetMs=N` | GPU time a frame may take | 8 |

## Known limits

- Water, grass and leaves have the default biome colours everywhere.
- The hand in first person and the cracks of a block being broken are not drawn yet.
- Subsurface scattering, smoke volumes and many mirror bounces in a row are not implemented.

How it works: [RENDERER.md](RENDERER.md).

## License

GPL-3.0-or-later (see [LICENSE](LICENSE)).
