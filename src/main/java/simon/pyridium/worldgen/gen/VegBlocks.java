package simon.pyridium.worldgen.gen;

import java.lang.reflect.Array;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.lang.reflect.Proxy;
import java.util.Collection;
import java.util.IdentityHashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderSet;
import net.minecraft.tags.FluidTags;
import net.minecraft.util.random.Weighted;
import net.minecraft.util.random.WeightedList;
import net.minecraft.world.level.LevelReader;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.DoublePlantBlock;
import net.minecraft.world.level.block.MossyCarpetBlock;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.block.state.properties.BlockStateProperties;
import net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.DualNoiseProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.NoiseProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.NoiseThresholdProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.SimpleStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.WeightedStateProvider;

/**
 * Block behaviour tables of the vegetation family, derived from the Vanilla block classes by evaluating them on a recording mock
 * level (never hard-coded per block): BlockState.canSurvive(level, pos) as "set of states below that let the block survive", the
 * placement recipe of double plants, fluid classes.
 *
 * State info table (SI, {@link #SI_STRIDE} words per block state id, filled for the states the features can place):
 * [kind, surviveSetAir, surviveSetFluid, surviveSetOther, lowerDry, lowerWet, upperDry, upperWet]
 * kind 0 = not enumerated (never placed by a compiled feature), 1 = plain block (canSurvive via the sets; -1 = always),
 * 2 = double plant (lower half placed at pos, upper at pos.above(); the +Wet variants are waterlogged copies); +8 = survive is a decision
 * tree (word 1 = root, evaluated by bpTree) instead of the three sets.
 * The three survive sets are chosen by the class of the state at pos (air / fluid / other), because some blocks look at it.
 */
final class VegBlocks {
    static final int SI_STRIDE = 8;
    static final int K_PLAIN = 1, K_DOUBLE = 2, K_TREE = 8;

    private final FeatureCompiler c;
    private final int nStates;
    private int siOff = -1, flOff = -1, waterSet = -1, replSet = -1;
    private final Map<BlockState, int[]> info = new IdentityHashMap<>();
    private final BlockState probeAir = Blocks.AIR.defaultBlockState();
    private final BlockState probeWater = Blocks.WATER.defaultBlockState();
    private final BlockState probeStone = Blocks.STONE.defaultBlockState();

    VegBlocks(FeatureCompiler c) {
        this.c = c;
        this.nStates = Block.BLOCK_STATE_REGISTRY.size();
    }

    // ------------------------------------------------------------------ tables shared by all features
    /** Word offset of the SI table (allocated once, entries are filled by {@link #enumerate}). */
    int siOffset() {
        if (siOff < 0) siOff = c.pt.appendWords(new int[nStates * SI_STRIDE]);
        return siOff;
    }

    /** Word offset of the per-state fluid class table (FluidState identity; 0 = empty fluid). */
    int fluidClassOffset() {
        if (flOff < 0) {
            int[] w = new int[nStates];
            Map<Object, Integer> ids = new IdentityHashMap<>();
            for (int id = 0; id < nStates; id++) {
                BlockState st = Block.BLOCK_STATE_REGISTRY.byId(id);
                if (st == null) continue;
                var fs = st.getFluidState();
                w[id] = fs.isEmpty() ? 0 : ids.computeIfAbsent(fs, k -> ids.size() + 1);
            }
            flOff = c.pt.appendWords(w);
        }
        return flOff;
    }

    /** State set: fluid state is water (Level.isWaterAt). */
    int waterSet() {
        if (waterSet < 0) waterSet = c.setOf(s -> s.getFluidState().is(FluidTags.WATER));
        return waterSet;
    }

    /** State set: BlockState.canBeReplaced(). */
    int replaceableSet() {
        if (replSet < 0) replSet = c.setOf(BlockState::canBeReplaced);
        return replSet;
    }

    private final Map<String, Integer> setCache = new java.util.HashMap<>();
    private int blockIdOff = -1;
    private final Map<Object, Integer> boolTables = new java.util.HashMap<>();

    /** State set: BlockState.isFaceSturdy(level, pos, face) (FULL support), evaluated on the mock level. */
    int sturdySet(net.minecraft.core.Direction face) {
        return setCache.computeIfAbsent("sturdy" + face, k -> shapeSet((s, lv) -> s.isFaceSturdy(lv, Probe.ORIGIN, face)));
    }

    /** State set: MultifaceBlock.canAttachTo(level, dirTowardsNeighbour, pos, state) for a neighbour in direction d (support or collision shape full on the opposite face). */
    int attachSet(net.minecraft.core.Direction d) {
        return setCache.computeIfAbsent("attach" + d,
                k -> shapeSet((s, lv) -> net.minecraft.world.level.block.MultifaceBlock.canAttachTo(lv, d, Probe.ORIGIN, s)));
    }

    /** State set of all states of a block (BlockState.is(block)). */
    int blockSet(Block b) {
        return setCache.computeIfAbsent("block" + System.identityHashCode(b), k -> c.setOf(s -> s.is(b)));
    }

    private interface ShapeTest {
        boolean test(BlockState s, LevelReader level);
    }

    private int shapeSet(ShapeTest t) {
        Probe p = new Probe(probeAir, probeAir);
        LevelReader lv = p.level();
        boolean[] ok = new boolean[nStates];
        for (int id = 0; id < nStates; id++) {
            BlockState st = Block.BLOCK_STATE_REGISTRY.byId(id);
            if (st == null) continue;
            p.at = st;
            try {
                ok[id] = t.test(st, lv);
            } catch (MockUnsupported e) {
                throw new ProviderTable.Unsupported("shape of " + st.getBlock().getDescriptionId() + ": " + e.getMessage());
            }
        }
        return setFrom(ok);
    }

    /** Per state: block index (states of the same Block share it). */
    int blockIdTable() {
        if (blockIdOff < 0) {
            int[] w = new int[nStates];
            Map<Block, Integer> ids = new IdentityHashMap<>();
            for (int id = 0; id < nStates; id++) {
                BlockState st = Block.BLOCK_STATE_REGISTRY.byId(id);
                if (st != null) w[id] = ids.computeIfAbsent(st.getBlock(), k -> ids.size());
            }
            blockIdOff = c.pt.appendWords(w);
        }
        return blockIdOff;
    }

    /** Per state: id of the state with the boolean property set to true when it has the property and it is false, else -1. */
    int boolTrueTable(net.minecraft.world.level.block.state.properties.BooleanProperty prop) {
        return boolTables.computeIfAbsent(prop, k -> {
            int[] w = new int[nStates];
            for (int id = 0; id < nStates; id++) {
                BlockState st = Block.BLOCK_STATE_REGISTRY.byId(id);
                w[id] = st != null && st.hasProperty(prop) && !st.getValue(prop) ? id(st.setValue(prop, true)) : -1;
            }
            return c.pt.appendWords(w);
        });
    }

    /** {setAir, setWater, setOther} of canSurvive for a state, see {@link #surviveSets}. */
    int[] surviveOf(BlockState s) {
        try {
            return surviveSets(s);
        } catch (NeedTree t) {
            throw new ProviderTable.Unsupported(t.getMessage());
        }
    }

    // ------------------------------------------------------------------ state enumeration (what a provider can output)
    /** All block states a BlockStateProvider can produce: exact states for the simple providers, whole blocks otherwise. */
    Set<BlockState> statesOf(BlockStateProvider p) {
        Set<BlockState> out = new LinkedHashSet<>();
        collect(p, out, new IdentityHashMap<>(), false);
        return out;
    }

    private static boolean exactProvider(Object o) {
        return o instanceof SimpleStateProvider || o instanceof WeightedStateProvider || o instanceof NoiseProvider
                || o instanceof NoiseThresholdProvider || o instanceof DualNoiseProvider;
    }

    private void collect(Object o, Set<BlockState> out, IdentityHashMap<Object, Boolean> seen, boolean whole) {
        if (o == null || seen.put(o, Boolean.TRUE) != null) return;
        if (o instanceof BlockState s) {
            if (whole) addBlock(s.getBlock(), out); else out.add(s);
            return;
        }
        if (o instanceof Block b) {
            addBlock(b, out);
            return;
        }
        if (o instanceof Holder<?> h) {
            collect(h.value(), out, seen, whole);
            return;
        }
        if (o instanceof HolderSet<?> hs) {
            hs.stream().forEach(h -> collect(h.value(), out, seen, true));
            return;
        }
        if (o instanceof Optional<?> op) {
            op.ifPresent(v -> collect(v, out, seen, whole));
            return;
        }
        if (o instanceof WeightedList<?> wl) {
            for (Weighted<?> w : wl.unwrap()) collect(w.value(), out, seen, whole);
            return;
        }
        if (o instanceof Collection<?> col) {
            for (Object e : col) collect(e, out, seen, whole);
            return;
        }
        if (o.getClass().isArray()) {
            if (!o.getClass().getComponentType().isPrimitive()) for (int i = 0; i < Array.getLength(o); i++) collect(Array.get(o, i), out, seen, whole);
            return;
        }
        if (o instanceof BlockStateProvider) {
            boolean w2 = whole || !exactProvider(o);
            for (Class<?> k = o.getClass(); k != null && k != Object.class; k = k.getSuperclass())
                for (Field f : k.getDeclaredFields()) {
                    if (Modifier.isStatic(f.getModifiers()) || f.getType().isPrimitive()) continue;
                    try {
                        f.setAccessible(true);
                        collect(f.get(o), out, seen, w2);
                    } catch (ReflectiveOperationException e) {
                        throw new ProviderTable.Unsupported("state enumeration: " + e);
                    }
                }
        }
    }

    private static void addBlock(Block b, Set<BlockState> out) {
        out.addAll(b.getStateDefinition().getPossibleStates());
    }

    // ------------------------------------------------------------------ per state info
    /** Enumerates the states and fills their SI entries; throws Unsupported when a state's behaviour is not reproducible. */
    void enumerate(Set<BlockState> states) {
        int off = siOffset();
        for (BlockState s : states) {
            int[] e = info.get(s);
            if (e == null) {
                e = computeInfo(s);
                info.put(s, e);
                int id = Block.BLOCK_STATE_REGISTRY.getId(s);
                for (int i = 0; i < SI_STRIDE; i++) c.pt.setWord(off + id * SI_STRIDE + i, e[i]);
            }
        }
    }

    private int[] computeInfo(BlockState s) {
        Block b = s.getBlock();
        if (b instanceof MossyCarpetBlock) throw new ProviderTable.Unsupported("MossyCarpetBlock (WorldGenRegion.getRandom stream)");
        int[] e = new int[SI_STRIDE];
        boolean tree = false;
        try {
            int[] surv = surviveSets(s);
            e[1] = surv[0];
            e[2] = surv[1];
            e[3] = surv[2];
        } catch (NeedTree t) {
            // survive depends on more than the block below / at pos: generic decision tree (infra) over the surrounding states
            e[1] = new SurviveCompiler(c, s).compile();
            tree = true;
        }
        if (b instanceof DoublePlantBlock) {
            e[0] = K_DOUBLE;
            BlockState lower = s.setValue(DoublePlantBlock.HALF, net.minecraft.world.level.block.state.properties.DoubleBlockHalf.LOWER);
            BlockState upper = s.setValue(DoublePlantBlock.HALF, net.minecraft.world.level.block.state.properties.DoubleBlockHalf.UPPER);
            e[4] = id(wl(lower, false));
            e[5] = id(wl(lower, true));
            e[6] = id(wl(upper, false));
            e[7] = id(wl(upper, true));
        } else {
            e[0] = K_PLAIN;
        }
        if (tree) e[0] |= K_TREE;
        return e;
    }

    /** DoublePlantBlock.copyWaterloggedFrom with a given isWaterAt result. */
    private static BlockState wl(BlockState s, boolean water) {
        return s.hasProperty(BlockStateProperties.WATERLOGGED) ? s.setValue(BlockStateProperties.WATERLOGGED, water) : s;
    }

    private static int id(BlockState s) {
        return Block.BLOCK_STATE_REGISTRY.getId(s);
    }

    // ------------------------------------------------------------------ canSurvive
    /** {setAir, setFluid, setOther}: state sets of the block below for which s.canSurvive holds, -1 = survives on everything. */
    private int[] surviveSets(BlockState s) {
        // 1. which positions does canSurvive read (with the block below varied)?
        Probe pr = new Probe(probeAir, null);
        boolean[] ok = new boolean[nStates];
        boolean all = true;
        for (int id = 0; id < nStates; id++) {
            BlockState b = Block.BLOCK_STATE_REGISTRY.byId(id);
            if (b == null) {
                ok[id] = true;
                continue;
            }
            pr.below = b;
            ok[id] = evalSurvive(s, pr);
            all &= ok[id];
        }
        if (pr.other) throw new NeedTree("canSurvive reads neighbours beyond the block below: " + s.getBlock().getDescriptionId());
        if (!pr.readPos) {
            int set = all ? -1 : setFrom(ok);
            return new int[]{set, set, set};
        }
        int[] res = new int[3];
        res[0] = all ? -1 : setFrom(ok);
        BlockState[] cls = {probeWater, probeStone};
        for (int k = 0; k < 2; k++) {
            Probe p2 = new Probe(cls[k], null);
            boolean[] ok2 = new boolean[nStates];
            boolean all2 = true;
            for (int id = 0; id < nStates; id++) {
                BlockState b = Block.BLOCK_STATE_REGISTRY.byId(id);
                if (b == null) {
                    ok2[id] = true;
                    continue;
                }
                p2.below = b;
                ok2[id] = evalSurvive(s, p2);
                all2 &= ok2[id];
            }
            if (p2.other) throw new NeedTree("canSurvive reads neighbours beyond the block below: " + s.getBlock().getDescriptionId());
            res[1 + k] = all2 ? -1 : setFrom(ok2);
        }
        return res;
    }

    private int setFrom(boolean[] ok) {
        return c.setOf(st -> ok[Block.BLOCK_STATE_REGISTRY.getId(st)]);
    }

    private static boolean evalSurvive(BlockState s, Probe pr) {
        try {
            return s.canSurvive(pr.level(), Probe.ORIGIN);
        } catch (MockUnsupported e) {
            throw new ProviderTable.Unsupported("canSurvive(" + s.getBlock().getDescriptionId() + "): " + e.getMessage());
        }
    }

    // ------------------------------------------------------------------ recording mock level
    /** canSurvive reads positions the set tables cannot express (decision-tree fallback for simple block states). */
    static final class NeedTree extends RuntimeException {
        NeedTree(String m) {
            super(m);
        }
    }

    static final class MockUnsupported extends RuntimeException {
        MockUnsupported(String m) {
            super(m, null, false, false);
        }
    }

    /** Mock level: pos holds {@code at}, pos.below() holds {@code below}, every other position is air and flags the probe. */
    static final class Probe implements InvocationHandler {
        static final BlockPos ORIGIN = new BlockPos(0, 64, 0);
        static final Class<?>[] IFACE = {LevelReader.class};
        BlockState at, below;
        boolean readPos, other;

        Probe(BlockState at, BlockState below) {
            this.at = at;
            this.below = below;
        }

        private LevelReader lv;

        LevelReader level() {
            if (lv == null) lv = (LevelReader) Proxy.newProxyInstance(LevelReader.class.getClassLoader(), IFACE, this);
            return lv;
        }

        @Override
        public Object invoke(Object proxy, Method m, Object[] args) throws Throwable {
            String n = m.getName();
            if (m.getDeclaringClass() == Object.class) {
                return switch (n) {
                    case "hashCode" -> System.identityHashCode(proxy);
                    case "equals" -> proxy == args[0];
                    default -> "MockLevel";
                };
            }
            if (n.equals("getBlockState") && args != null && args.length == 1 && args[0] instanceof BlockPos p) return stateAt(p);
            if (n.equals("getMinY")) return -64;
            if (n.equals("getMaxY")) return 319;
            if (n.equals("getHeight") && (args == null || args.length == 0)) return 384;
            if (n.equals("getBlockEntity")) return null;
            if (n.equals("getFluidState") && args != null && args.length == 1 && args[0] instanceof BlockPos p) return stateAt(p).getFluidState();
            // Light: the decoration stage runs before lighting, the light engine reports 0 for the (unlit) chunks (verified by comparing runs)
            if (n.equals("getRawBrightness") || n.equals("getBrightness")) return 0;
            if (m.isDefault()) return InvocationHandler.invokeDefault(proxy, m, args);
            throw new MockUnsupported(n);
        }

        private BlockState stateAt(BlockPos p) {
            if (p.equals(ORIGIN)) {
                readPos = true;
                return at;
            }
            if (p.equals(ORIGIN.below())) return below;
            other = true;
            return Blocks.AIR.defaultBlockState();
        }
    }
}
