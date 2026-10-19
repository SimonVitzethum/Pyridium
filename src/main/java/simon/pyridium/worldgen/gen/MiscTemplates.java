package simon.pyridium.worldgen.gen;

import it.unimi.dsi.fastutil.ints.IntArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Direction;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderSet;
import net.minecraft.resources.Identifier;
import net.minecraft.server.MinecraftServer;
import net.minecraft.util.random.Weighted;
import net.minecraft.world.RandomizableContainer;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.EntityBlock;
import net.minecraft.world.level.block.LiquidBlockContainer;
import net.minecraft.world.level.block.Rotation;
import net.minecraft.world.level.block.SimpleWaterloggedBlock;
import net.minecraft.world.level.block.state.BlockBehaviour;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.block.state.properties.BlockStateProperties;
import net.minecraft.world.level.levelgen.feature.FossilFeature;
import net.minecraft.world.level.levelgen.feature.TemplateFeature;
import net.minecraft.world.level.levelgen.structure.templatesystem.BlockRotProcessor;
import net.minecraft.world.level.levelgen.structure.templatesystem.NopProcessor;
import net.minecraft.world.level.levelgen.structure.templatesystem.PosAlwaysTrueTest;
import net.minecraft.world.level.levelgen.structure.templatesystem.ProcessorRule;
import net.minecraft.world.level.levelgen.structure.templatesystem.ProtectedBlockProcessor;
import net.minecraft.world.level.levelgen.structure.templatesystem.RuleProcessor;
import net.minecraft.world.level.levelgen.structure.templatesystem.RuleTest;
import net.minecraft.world.level.levelgen.structure.templatesystem.StructureProcessor;
import net.minecraft.world.level.levelgen.structure.templatesystem.StructureProcessorList;
import net.minecraft.world.level.levelgen.structure.templatesystem.StructureTemplate;
import net.minecraft.world.level.material.Fluids;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Template based features (FossilFeature, TemplateFeature): StructureTemplate placement as a device program. The NBT templates are read through the
 * server's StructureTemplateManager (data / datapack driven) and baked once into block tables per palette; processor lists become small programs.
 * Device side: wgf_misc_template.cuh. See there for the record layouts.
 *
 * Exactness guards (throw Unsupported instead of approximating): block entity side effects are not generated (only the loot-table seed draw of
 * RandomizableContainers is reproduced), templates with entities, non simple LiquidBlockContainers (kelp, seagrass), blocks overriding updateShape
 * (Vanilla re-evaluates shapes after placing) and processors other than block_rot / protected_blocks / rule(+nop).
 */
final class MiscTemplates {
    static final int FT_FOSSIL = 0x30c, FT_TEMPLATE = 0x30d;
    static final int MAX_BLOCKS = 700;

    private static volatile MinecraftServer server;

    /** Binds the server whose StructureTemplateManager supplies the NBT templates (called from the world setup). */
    static void bind(MinecraftServer s) {
        server = s;
    }

    private final FeatureCompiler c;
    private final Map<Identifier, Integer> tplCache = new HashMap<>();
    private final Map<Holder<StructureProcessorList>, Integer> procCache = new HashMap<>();
    private int globals = -1;

    MiscTemplates(FeatureCompiler c) {
        this.c = c;
    }

    private static int id(BlockState s) {
        return MiscEncoder.id(s);
    }

    // ------------------------------------------------------------------ globals (fluid sets, waterlogging map)
    /** [fluidSourceSet, fluidWaterSet (fluid type == WATER), simpleContainerSet, waterlogMapOff] */
    int globals() {
        if (globals >= 0) return globals;
        int src = c.setOf(s -> s.getFluidState().isSource());
        int water = c.setOf(s -> s.getFluidState().getType() == Fluids.WATER);
        int cont = c.setOf(s -> s.getBlock() instanceof LiquidBlockContainer);
        IntArrayList map = new IntArrayList();
        map.add(0);
        int n = 0;
        for (int sid = 0; sid < c.nStates; sid++) {
            BlockState s = Block.BLOCK_STATE_REGISTRY.byId(sid);
            if (s == null || !(s.getBlock() instanceof SimpleWaterloggedBlock) || !s.hasProperty(BlockStateProperties.WATERLOGGED)) continue;
            if (s.getValue(BlockStateProperties.WATERLOGGED)) continue;
            map.add(sid);
            map.add(id(s.setValue(BlockStateProperties.WATERLOGGED, true)));
            n++;
        }
        map.set(0, n);
        int mapOff = c.pt.appendWords(map.toIntArray());
        globals = c.pt.appendWords(new int[]{src, water, cont, mapOff});
        return globals;
    }

    // ------------------------------------------------------------------ states
    private static boolean overridesUpdateShape(Block b) {
        for (Class<?> k = b.getClass(); k != null && k != BlockBehaviour.class; k = k.getSuperclass()) {
            for (var m : k.getDeclaredMethods()) if (m.getName().equals("updateShape")) return true;
        }
        return false;
    }

    private void checkState(BlockState s) {
        Block b = s.getBlock();
        if (b instanceof LiquidBlockContainer && !(b instanceof SimpleWaterloggedBlock))
            throw new ProviderTable.Unsupported("template: liquid container " + b);
        if (overridesUpdateShape(b)) throw new ProviderTable.Unsupported("template: shape update of " + b);
    }

    // ------------------------------------------------------------------ templates
    /** [sx, sy, sz, nPalettes, paletteOff...]; palette: [n, (x, y, z, state, rotated[4] (NONE, CW90, CW180, CCW90), flags, 0)*n]; flags 1 nbt, 2 loot container */
    int template(Identifier tid) {
        Integer have = tplCache.get(tid);
        if (have != null) return have;
        MinecraftServer srv = server;
        if (srv == null) throw new ProviderTable.Unsupported("template data unavailable (no server bound)");
        Optional<StructureTemplate> ot = srv.getStructureTemplateManager().get(tid);
        if (ot.isEmpty()) throw new ProviderTable.Unsupported("template missing " + tid);
        StructureTemplate t = ot.get();
        try {
            List<?> ents = (List<?>) ExactPlan.fieldIn(t, "entityInfoList");
            if (!ents.isEmpty()) throw new ProviderTable.Unsupported("template with entities " + tid);
            @SuppressWarnings("unchecked")
            List<StructureTemplate.Palette> pals = (List<StructureTemplate.Palette>) ExactPlan.fieldIn(t, "palettes");
            if (pals.isEmpty()) throw new ProviderTable.Unsupported("template without palette " + tid);
            int[] w = new int[4 + pals.size()];
            var size = t.getSize();
            w[0] = size.getX();
            w[1] = size.getY();
            w[2] = size.getZ();
            w[3] = pals.size();
            Rotation[] rots = Rotation.values();
            for (int p = 0; p < pals.size(); p++) {
                var blocks = pals.get(p).blocks();
                if (blocks.size() > MAX_BLOCKS) throw new ProviderTable.Unsupported("template too large " + tid);
                int[] pw = new int[1 + blocks.size() * 10];
                pw[0] = blocks.size();
                for (int i = 0; i < blocks.size(); i++) {
                    var bi = blocks.get(i);
                    BlockState s = bi.state();
                    checkState(s);
                    int o = 1 + i * 10;
                    pw[o] = bi.pos().getX();
                    pw[o + 1] = bi.pos().getY();
                    pw[o + 2] = bi.pos().getZ();
                    pw[o + 3] = id(s);
                    for (int r = 0; r < 4; r++) pw[o + 4 + r] = id(s.rotate(rots[r]));
                    int flags = 0;
                    if (bi.nbt() != null) {
                        flags |= 1;
                        if (s.getBlock() instanceof EntityBlock eb && eb.newBlockEntity(BlockPos.ZERO, s) instanceof RandomizableContainer) flags |= 2;
                    }
                    pw[o + 8] = flags;
                }
                w[4 + p] = c.pt.appendWords(pw);
            }
            int off = c.pt.appendWords(w);
            tplCache.put(tid, off);
            return off;
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("template reflection: " + e);
        }
    }

    StructureTemplate templateObj(Identifier tid) {
        return server.getStructureTemplateManager().get(tid).orElseThrow();
    }

    // ------------------------------------------------------------------ processors
    /** [nOps, ops...]; ROT [1, integrityBits, rottableSet|-1]; PROTECTED [2, set]; RULE [3, nRules, (inRule, locRule, out, outRot[4])*] */
    int processors(Holder<StructureProcessorList> h) {
        Integer have = procCache.get(h);
        if (have != null) return have;
        IntArrayList w = new IntArrayList();
        w.add(0);
        int n = 0;
        try {
            for (StructureProcessor p : h.value().list()) {
                if (p instanceof NopProcessor) continue;
                if (p instanceof BlockRotProcessor) {
                    @SuppressWarnings("unchecked")
                    Optional<HolderSet<Block>> rot = (Optional<HolderSet<Block>>) ExactPlan.fieldIn(p, "rottableBlocks");
                    float integrity = (float) ExactPlan.fieldIn(p, "integrity");
                    w.add(1);
                    w.add(Float.floatToRawIntBits(integrity));
                    w.add(rot.isPresent() ? c.setOf(s -> s.is(rot.get())) : -1);
                } else if (p instanceof ProtectedBlockProcessor pb) {
                    HolderSet<Block> set = pb.cannotReplace();
                    w.add(2);
                    w.add(c.setOf(s -> s.is(set)));
                } else if (p instanceof RuleProcessor) {
                    @SuppressWarnings("unchecked")
                    List<ProcessorRule> rules = (List<ProcessorRule>) ExactPlan.fieldIn(p, "rules");
                    w.add(3);
                    w.add(rules.size());
                    Rotation[] rots = Rotation.values();
                    for (ProcessorRule r : rules) {
                        if (!(ExactPlan.fieldIn(r, "posPredicate") instanceof PosAlwaysTrueTest))
                            throw new ProviderTable.Unsupported("processor rule position predicate");
                        BlockState out = (BlockState) ExactPlan.fieldIn(r, "outputState");
                        checkState(out);
                        w.add(c.ruleTest((RuleTest) ExactPlan.fieldIn(r, "inputPredicate")));
                        w.add(c.ruleTest((RuleTest) ExactPlan.fieldIn(r, "locPredicate")));
                        w.add(id(out));
                        for (int k = 0; k < 4; k++) w.add(id(out.rotate(rots[k])));
                    }
                } else {
                    throw new ProviderTable.Unsupported("processor " + p.getClass().getSimpleName());
                }
                n++;
            }
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("processor reflection: " + e);
        }
        w.set(0, n);
        int off = c.pt.appendWords(w.toIntArray());
        procCache.put(h, off);
        return off;
    }

    // ------------------------------------------------------------------ features
    /** [type, globals, maxEmptyCorners, fossilProc, overlayProc, emptyCornerSet, n, fossilTpl[n], overlayTpl[n]] */
    int[] fossil(FossilFeature f) {
        int n = f.fossilStructures().size();
        int[] w = new int[7 + 2 * n];
        w[0] = FT_FOSSIL;
        w[1] = globals();
        w[2] = f.maxEmptyCornersAllowed();
        w[3] = processors(f.fossilProcessors());
        w[4] = processors(f.overlayProcessors());
        w[5] = c.setOf(s -> s.isAir() || s.is(net.minecraft.world.level.block.Blocks.LAVA) || s.is(net.minecraft.world.level.block.Blocks.WATER));
        w[6] = n;
        for (int i = 0; i < n; i++) {
            w[7 + i] = template(f.fossilStructures().get(i));
            w[7 + n + i] = template(f.overlayStructures().get(i));
        }
        return w;
    }

    /** [type, globals, procOff, nEntries, totalWeight, entries (weight, tplOff, nRot, rot[4], dx[4], dz[4])*] */
    int[] templateFeature(TemplateFeature f) {
        List<Weighted<TemplateFeature.TemplateEntry>> items = f.templates().unwrap();
        int total = 0;
        IntArrayList w = new IntArrayList();
        w.add(FT_TEMPLATE);
        w.add(globals());
        w.add(f.processors().isPresent() ? processors(f.processors().get()) : c.pt.appendWords(new int[]{0}));
        w.add(items.size());
        int totalIdx = w.size();
        w.add(0);
        Rotation[] rots = Rotation.values();
        for (Weighted<TemplateFeature.TemplateEntry> it : items) {
            total += it.weight();
            TemplateFeature.TemplateEntry e = it.value();
            w.add(it.weight());
            w.add(template(e.template()));
            StructureTemplate t = templateObj(e.template());
            List<Rotation> rl = e.rotations();
            w.add(rl.size());
            for (int k = 0; k < 4; k++) w.add(k < rl.size() ? rl.get(k).ordinal() : 0);
            if (rl.size() > 4) throw new ProviderTable.Unsupported("template rotations > 4");
            int[] dx = new int[4], dz = new int[4];
            for (int r = 0; r < 4; r++) {
                // getRotatedOffset(rotation, X, template) + getRotatedOffset(rotation, Z, template)
                var ox = rots[r].rotate(Direction.Axis.X.getNegative()).getUnitVec3i().multiply(t.getSize().getX() / 2);
                var oz = rots[r].rotate(Direction.Axis.Z.getNegative()).getUnitVec3i().multiply(t.getSize().getZ() / 2);
                dx[r] = ox.getX() + oz.getX();
                dz[r] = ox.getZ() + oz.getZ();
            }
            for (int r = 0; r < 4; r++) w.add(dx[r]);
            for (int r = 0; r < 4; r++) w.add(dz[r]);
        }
        w.set(totalIdx, total);
        return w.toIntArray();
    }
}
