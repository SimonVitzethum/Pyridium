package simon.pyridium.worldgen.gen;

import java.util.ArrayList;
import java.util.IdentityHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.WeakHashMap;
import net.minecraft.core.Direction;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderSet;
import net.minecraft.util.random.Weighted;
import net.minecraft.util.random.WeightedList;
import net.minecraft.util.valueproviders.IntProvider;
import net.minecraft.util.InclusiveRange;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.block.state.properties.BlockStateProperties;
import net.minecraft.world.level.block.state.properties.IntegerProperty;
import net.minecraft.world.level.block.state.properties.Property;
import net.minecraft.world.level.levelgen.blockpredicates.BlockPredicate;
import net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.CopyPropertiesProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.DualNoiseProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.NoiseProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.NoiseThresholdProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.RandomBlockProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.RandomizedIntStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.RotatedBlockProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.RuleBasedStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.SimpleStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.WeightedStateProvider;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * BlockStateProvider -> int record (device side: evalStateProvider in wgf_state.cuh). Owner: infra.
 * Supported: simple, weighted, random_block, rotated, randomized_int, noise, dual_noise, noise_threshold, rule_based.
 * Unsupported (throws): copy_properties (needs a per-level-state property transfer table), unknown/modded provider classes.
 * Property edits (rotated, randomized_int) are shipped as sparse state maps built with Vanilla's own trySetValue/setValue.
 */
final class StateProviderEncoder {
    static final int SP_SIMPLE = 0, SP_WEIGHTED = 1, SP_RANDOM_BLOCK = 2, SP_ROTATED = 3, SP_RANDOMIZED = 4, SP_NOISE = 5, SP_THRESHOLD = 6, SP_DUAL = 7, SP_RULE = 8;

    private StateProviderEncoder() {
    }

    private static final Map<FeatureCompiler, Map<BlockStateProvider, Integer>> MEMO = new WeakHashMap<>();

    private static int id(BlockState s) {
        return Block.BLOCK_STATE_REGISTRY.getId(s);
    }

    /** Returns the word offset of the record. Throws ProviderTable.Unsupported for unknown types. */
    static int encode(FeatureCompiler c, BlockStateProvider p) {
        Map<BlockStateProvider, Integer> m;
        synchronized (MEMO) {
            m = MEMO.computeIfAbsent(c, k -> new IdentityHashMap<>());
        }
        Integer o = m.get(p);
        if (o != null) return o;
        try {
            o = encode0(c, p);
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("stateprovider:" + p.getClass().getSimpleName() + ":" + e);
        }
        m.put(p, o);
        return o;
    }

    @SuppressWarnings("unchecked")
    private static int encode0(FeatureCompiler c, BlockStateProvider p) throws ReflectiveOperationException {
        if (p instanceof SimpleStateProvider s) return c.pt.appendWords(new int[]{SP_SIMPLE, id(s.state())});
        if (p instanceof WeightedStateProvider w) {
            List<Weighted<BlockState>> items = w.weightedList().unwrap();
            int[] a = new int[3 + items.size() * 2];
            a[0] = SP_WEIGHTED;
            a[1] = items.size();
            int total = 0;
            for (int i = 0; i < items.size(); i++) {
                a[3 + i * 2] = id(items.get(i).value());
                a[4 + i * 2] = items.get(i).weight();
                total += items.get(i).weight();
            }
            a[2] = total;
            return c.pt.appendWords(a);
        }
        if (p instanceof RandomBlockProvider r) {
            List<Integer> ids = new ArrayList<>();
            for (Holder<Block> h : r.blocks()) ids.add(id(h.value().defaultBlockState()));
            int[] a = new int[2 + ids.size()];
            a[0] = SP_RANDOM_BLOCK;
            a[1] = ids.size();
            for (int i = 0; i < ids.size(); i++) a[2 + i] = ids.get(i);
            return c.pt.appendWords(a);
        }
        if (p instanceof RotatedBlockProvider r) {
            BlockStateProvider src = r.state().value();
            int srcOff = encode(c, src);
            Optional<Direction> dir = r.direction();
            Set<BlockState> dom = possible(src);
            int[] a = new int[9];
            a[0] = SP_ROTATED;
            a[1] = srcOff;
            a[2] = dir.isPresent() ? dir.get().ordinal() : -1;
            int[] tables = new int[6];
            int shared = -1;
            for (int d = 0; d < 6; d++) {
                if (dir.isPresent() && dir.get().ordinal() != d) {
                    tables[d] = -1;
                    continue;
                }
                Direction dd = Direction.values()[d];
                List<int[]> entries = new ArrayList<>();
                forDomain(dom, s -> {
                    BlockState ns = rotate(s, dd);
                    if (ns != s) entries.add(new int[]{id(s), id(ns)});
                });
                tables[d] = mapTable(c, 1, entries);
                if (shared < 0) shared = tables[d];
            }
            for (int d = 0; d < 6; d++) a[3 + d] = tables[d] >= 0 ? tables[d] : shared;
            return c.pt.appendWords(a);
        }
        if (p instanceof RandomizedIntStateProvider r) {
            BlockStateProvider src = ((Holder<BlockStateProvider>) ExactPlan.fieldIn(r, "source")).value();
            String propName = (String) ExactPlan.fieldIn(r, "propertyName");
            IntProvider values = (IntProvider) ExactPlan.fieldIn(r, "values");
            int mn = values.minInclusive(), mx = values.maxInclusive();
            int width = mx - mn + 1;
            int srcOff = encode(c, src);
            int node = c.pt.intProvider(values);
            Set<BlockState> dom = possible(src);
            List<int[]> entries = new ArrayList<>();
            forDomain(dom, s -> {
                IntegerProperty prop = findProperty(s, propName);
                if (prop == null) return;
                int[] e = new int[1 + width];
                e[0] = id(s);
                boolean changed = false;
                for (int v = mn; v <= mx; v++) {
                    BlockState ns;
                    try {
                        ns = s.setValue(prop, v);
                    } catch (IllegalArgumentException ex) {
                        ns = s;   // Vanilla throws for values outside the property range
                    }
                    e[1 + v - mn] = id(ns);
                    if (ns != s) changed = true;
                }
                if (changed) entries.add(e);
            });
            int table = mapTable(c, width, entries);
            return c.pt.appendWords(new int[]{SP_RANDOMIZED, srcOff, node, mn, width, table});
        }
        if (p instanceof DualNoiseProvider d) {
            List<BlockState> states = (List<BlockState>) ExactPlan.fieldIn(d, "states");
            float scale = (float) ExactPlan.fieldIn(d, "scale");
            float slowScale = (float) ExactPlan.fieldIn(d, "slowScale");
            InclusiveRange<Integer> variety = (InclusiveRange<Integer>) ExactPlan.fieldIn(d, "variety");
            int stack = NoiseEncoder.perlinStack(c, ExactPlan.fieldIn(d, "noise"));
            int slow = NoiseEncoder.perlinStack(c, ExactPlan.fieldIn(d, "slowNoise"));
            int[] a = new int[9 + states.size()];
            a[0] = SP_DUAL;
            a[1] = stack;
            a[2] = NoiseEncoder.lo((double) scale);
            a[3] = NoiseEncoder.hi((double) scale);
            a[4] = slow;
            a[5] = Float.floatToRawIntBits(slowScale);
            a[6] = variety.minInclusive();
            a[7] = variety.maxInclusive() + 1;
            a[8] = states.size();
            for (int i = 0; i < states.size(); i++) a[9 + i] = id(states.get(i));
            return c.pt.appendWords(a);
        }
        if (p instanceof NoiseProvider n && p.getClass() == NoiseProvider.class) {
            List<BlockState> states = (List<BlockState>) ExactPlan.fieldIn(n, "states");
            float scale = (float) ExactPlan.fieldIn(n, "scale");
            int stack = NoiseEncoder.perlinStack(c, ExactPlan.fieldIn(n, "noise"));
            int[] a = new int[5 + states.size()];
            a[0] = SP_NOISE;
            a[1] = stack;
            a[2] = NoiseEncoder.lo((double) scale);
            a[3] = NoiseEncoder.hi((double) scale);
            a[4] = states.size();
            for (int i = 0; i < states.size(); i++) a[5 + i] = id(states.get(i));
            return c.pt.appendWords(a);
        }
        if (p instanceof NoiseThresholdProvider n) {
            List<BlockState> low = (List<BlockState>) ExactPlan.fieldIn(n, "lowStates");
            List<BlockState> high = (List<BlockState>) ExactPlan.fieldIn(n, "highStates");
            float scale = (float) ExactPlan.fieldIn(n, "scale");
            int stack = NoiseEncoder.perlinStack(c, ExactPlan.fieldIn(n, "noise"));
            int[] a = new int[9 + low.size() + high.size()];
            a[0] = SP_THRESHOLD;
            a[1] = stack;
            a[2] = NoiseEncoder.lo((double) scale);
            a[3] = NoiseEncoder.hi((double) scale);
            a[4] = Float.floatToRawIntBits((float) ExactPlan.fieldIn(n, "threshold"));
            a[5] = Float.floatToRawIntBits((float) ExactPlan.fieldIn(n, "highChance"));
            a[6] = id((BlockState) ExactPlan.fieldIn(n, "defaultState"));
            a[7] = low.size();
            a[8] = high.size();
            for (int i = 0; i < low.size(); i++) a[9 + i] = id(low.get(i));
            for (int i = 0; i < high.size(); i++) a[9 + low.size() + i] = id(high.get(i));
            return c.pt.appendWords(a);
        }
        if (p instanceof RuleBasedStateProvider r) {
            List<RuleBasedStateProvider.Rule> rules = r.rules();
            int fb = r.fallback() == null ? -1 : encode(c, r.fallback().value());
            int[] a = new int[3 + rules.size() * 2];
            a[0] = SP_RULE;
            a[1] = fb;
            a[2] = rules.size();
            for (int i = 0; i < rules.size(); i++) {
                BlockPredicate pr = rules.get(i).ifTrue();
                a[3 + i * 2] = c.blockPredicate(pr);
                a[4 + i * 2] = encode(c, rules.get(i).then().value());
            }
            return c.pt.appendWords(a);
        }
        if (p instanceof CopyPropertiesProvider) throw new ProviderTable.Unsupported("stateprovider:copy_properties");
        throw new ProviderTable.Unsupported("stateprovider:" + p.getClass().getSimpleName());
    }

    // ---------------------------------------------------------------- state maps

    private static BlockState rotate(BlockState s, Direction d) {
        BlockState ns = s.trySetValue(BlockStateProperties.AXIS, d.getAxis()).trySetValue(BlockStateProperties.FACING, d);
        return d.getAxis().isHorizontal() ? ns.trySetValue(BlockStateProperties.HORIZONTAL_FACING, d) : ns;
    }

    private static IntegerProperty findProperty(BlockState s, String name) {
        for (Property<?> pr : s.getProperties()) if (pr.getName().equals(name) && pr instanceof IntegerProperty ip) return ip;
        return null;
    }

    private static void forDomain(Set<BlockState> dom, java.util.function.Consumer<BlockState> f) {
        if (dom != null) {
            for (BlockState s : dom) f.accept(s);
            return;
        }
        for (int i = 0; i < Block.BLOCK_STATE_REGISTRY.size(); i++) {
            BlockState s = Block.BLOCK_STATE_REGISTRY.byId(i);
            if (s != null) f.accept(s);
        }
    }

    /** [count, width, (in, out*width)*count] sorted by in; entries are {in, out...}. */
    private static int mapTable(FeatureCompiler c, int width, List<int[]> entries) {
        entries.sort((x, y) -> Integer.compare(x[0], y[0]));
        int[] w = new int[2 + entries.size() * (1 + width)];
        w[0] = entries.size();
        w[1] = width;
        for (int i = 0; i < entries.size(); i++) System.arraycopy(entries.get(i), 0, w, 2 + i * (1 + width), 1 + width);
        return c.pt.appendWords(w);
    }

    /** All states a provider can return, or null if unbounded (reads the level / data not enumerable). */
    @SuppressWarnings("unchecked")
    private static Set<BlockState> possible(BlockStateProvider p) throws ReflectiveOperationException {
        Set<BlockState> out = new LinkedHashSet<>();
        if (p instanceof SimpleStateProvider s) {
            out.add(s.state());
        } else if (p instanceof WeightedStateProvider w) {
            for (Weighted<BlockState> e : w.weightedList().unwrap()) out.add(e.value());
        } else if (p instanceof RandomBlockProvider r) {
            HolderSet<Block> blocks = r.blocks();
            for (Holder<Block> h : blocks) out.add(h.value().defaultBlockState());
            if (out.isEmpty()) return null;
        } else if (p instanceof RotatedBlockProvider r) {
            Set<BlockState> in = possible(r.state().value());
            if (in == null) return null;
            for (BlockState s : in)
                for (Direction d : Direction.values()) {
                    if (r.direction().isPresent() && r.direction().get() != d) continue;
                    out.add(rotate(s, d));
                }
        } else if (p instanceof RandomizedIntStateProvider r) {
            Set<BlockState> in = possible(((Holder<BlockStateProvider>) ExactPlan.fieldIn(r, "source")).value());
            if (in == null) return null;
            String name = (String) ExactPlan.fieldIn(r, "propertyName");
            IntProvider values = (IntProvider) ExactPlan.fieldIn(r, "values");
            for (BlockState s : in) {
                out.add(s);
                IntegerProperty prop = findProperty(s, name);
                if (prop == null) continue;
                for (int v = values.minInclusive(); v <= values.maxInclusive(); v++) {
                    try {
                        out.add(s.setValue(prop, v));
                    } catch (IllegalArgumentException e) {
                        out.add(s);
                    }
                }
            }
        } else if (p instanceof DualNoiseProvider || p instanceof NoiseProvider) {
            out.addAll((List<BlockState>) ExactPlan.fieldIn(p, "states"));
        } else if (p instanceof NoiseThresholdProvider n) {
            out.add((BlockState) ExactPlan.fieldIn(n, "defaultState"));
            out.addAll((List<BlockState>) ExactPlan.fieldIn(n, "lowStates"));
            out.addAll((List<BlockState>) ExactPlan.fieldIn(n, "highStates"));
        } else if (p instanceof RuleBasedStateProvider r) {
            if (r.fallback() == null) return null;   // no rule matched -> the level's own state
            Set<BlockState> f = possible(r.fallback().value());
            if (f == null) return null;
            out.addAll(f);
            for (RuleBasedStateProvider.Rule rule : r.rules()) {
                Set<BlockState> t = possible(rule.then().value());
                if (t == null) return null;
                out.addAll(t);
            }
        } else {
            return null;
        }
        return out;
    }
}
