package simon.pyridium.worldgen.gen;

import it.unimi.dsi.fastutil.ints.IntArrayList;
import java.util.List;
import net.minecraft.util.random.Weighted;
import net.minecraft.util.random.WeightedList;
import net.minecraft.util.valueproviders.BiasedToBottomInt;
import net.minecraft.util.valueproviders.ClampedInt;
import net.minecraft.util.valueproviders.ClampedNormalInt;
import net.minecraft.util.valueproviders.ConstantFloat;
import net.minecraft.util.valueproviders.ConstantInt;
import net.minecraft.util.valueproviders.FloatProvider;
import net.minecraft.util.valueproviders.IntProvider;
import net.minecraft.util.valueproviders.TrapezoidFloat;
import net.minecraft.util.valueproviders.TrapezoidInt;
import net.minecraft.util.valueproviders.UniformFloat;
import net.minecraft.util.valueproviders.UniformInt;
import net.minecraft.util.valueproviders.VeryBiasedToBottomInt;
import net.minecraft.util.valueproviders.WeightedListInt;
import net.minecraft.world.level.levelgen.VerticalAnchor;
import net.minecraft.world.level.levelgen.WorldGenerationContext;
import net.minecraft.world.level.levelgen.heightproviders.BiasedToBottomHeight;
import net.minecraft.world.level.levelgen.heightproviders.ConstantHeight;
import net.minecraft.world.level.levelgen.heightproviders.HeightProvider;
import net.minecraft.world.level.levelgen.heightproviders.TrapezoidHeight;
import net.minecraft.world.level.levelgen.heightproviders.UniformHeight;
import net.minecraft.world.level.levelgen.heightproviders.VeryBiasedToBottomHeight;
import net.minecraft.world.level.levelgen.heightproviders.WeightedListHeight;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Compiles Int/Float/HeightProviders into the 8-int node table sampled by wgv_provider.cuh (bit-exact with the
 * Vanilla sampling order). Node 0 is reserved for the owner's header. Height anchors are resolved here.
 * Anything the device cannot sample exactly throws {@link Unsupported}.
 */
public final class ProviderTable {
    public static final int NODE = 8;

    public static final class Unsupported extends RuntimeException {
        public Unsupported(String m) {
            super(m);
        }
    }

    private final IntArrayList t = new IntArrayList();
    private final WorldGenerationContext ctx;

    public ProviderTable(WorldGenerationContext ctx) {
        this.ctx = ctx;
        alloc(1);
    }

    /** Reserves k consecutive nodes, returns the first node index. */
    public int alloc(int k) {
        int n = t.size() / NODE;
        for (int i = 0; i < k * NODE; i++) t.add(0);
        return n;
    }

    private void set(int node, int kind, int... a) {
        int b = node * NODE;
        t.set(b, kind);
        for (int i = 0; i < a.length; i++) t.set(b + 1 + i, a[i]);
    }

    /** Appends int words (e.g. a header table) rounded up to whole nodes; returns the int offset. */
    public int appendWords(int[] words) {
        int node = alloc((words.length + NODE - 1) / NODE);
        for (int i = 0; i < words.length; i++) t.set(node * NODE + i, words[i]);
        return node * NODE;
    }

    public void setWord(int index, int v) {
        t.set(index, v);
    }

    public int[] toArray() {
        return t.toIntArray();
    }

    private static int fb(float f) {
        return Float.floatToRawIntBits(f);
    }

    public int intProvider(IntProvider p) {
        try {
            if (p instanceof ConstantInt c) return leaf(0, c.minInclusive());
            if (p instanceof UniformInt u) return leaf(1, u.minInclusive(), u.maxInclusive());
            if (p instanceof BiasedToBottomInt b) return leaf(2, b.minInclusive(), b.maxInclusive());
            if (p instanceof VeryBiasedToBottomInt b) return leaf(6, b.minInclusive(), b.maxInclusive());
            if (p instanceof TrapezoidInt z) return leaf(5, z.minInclusive(), z.maxInclusive(), z.plateau());
            if (p instanceof ClampedInt c) {
                int src = intProvider(c.source());
                int n = alloc(1);
                set(n, 3, src, c.minInclusive(), c.maxInclusive());
                return n;
            }
            if (p instanceof ClampedNormalInt) throw new Unsupported("clamped_normal int");
            if (p instanceof WeightedListInt w) {
                @SuppressWarnings("unchecked")
                WeightedList<IntProvider> d = (WeightedList<IntProvider>) ExactPlan.fieldIn(w, "distribution");
                List<Weighted<IntProvider>> items = d.unwrap();
                int[] aux = new int[items.size() * 2];
                int total = 0;
                for (int i = 0; i < items.size(); i++) {
                    aux[i * 2] = intProvider(items.get(i).value());
                    aux[i * 2 + 1] = items.get(i).weight();
                    total += items.get(i).weight();
                }
                int off = appendWords(aux);
                int n = alloc(1);
                set(n, 7, off, items.size(), total);
                return n;
            }
        } catch (ReflectiveOperationException e) {
            throw new Unsupported(e.toString());
        }
        throw new Unsupported("IntProvider " + p.getClass().getSimpleName());
    }

    public int floatProvider(FloatProvider p) {
        if (p instanceof ConstantFloat c) return leaf(0, fb(c.min()));
        if (p instanceof UniformFloat u) return leaf(1, fb(u.min()), fb(u.max()));
        if (p instanceof TrapezoidFloat z) return leaf(2, fb(z.min()), fb(z.max()), fb(z.plateau()));
        throw new Unsupported("FloatProvider " + p.getClass().getSimpleName());
    }

    private int anchor(Object o, String field) throws ReflectiveOperationException {
        return ((VerticalAnchor) ExactPlan.fieldIn(o, field)).resolveY(ctx);
    }

    public int heightProvider(HeightProvider p) {
        try {
            if (p instanceof ConstantHeight c) return leaf(0, c.getValue().resolveY(ctx));
            if (p instanceof UniformHeight) return leaf(1, anchor(p, "minInclusive"), anchor(p, "maxInclusive"));
            if (p instanceof BiasedToBottomHeight)
                return leaf(2, anchor(p, "minInclusive"), anchor(p, "maxInclusive"), (int) ExactPlan.fieldIn(p, "inner"));
            if (p instanceof VeryBiasedToBottomHeight)
                return leaf(3, anchor(p, "minInclusive"), anchor(p, "maxInclusive"), (int) ExactPlan.fieldIn(p, "inner"));
            if (p instanceof TrapezoidHeight)
                return leaf(4, anchor(p, "minInclusive"), anchor(p, "maxInclusive"), (int) ExactPlan.fieldIn(p, "plateau"));
            if (p instanceof WeightedListHeight w) {
                @SuppressWarnings("unchecked")
                WeightedList<HeightProvider> d = (WeightedList<HeightProvider>) ExactPlan.fieldIn(w, "distribution");
                List<Weighted<HeightProvider>> items = d.unwrap();
                int[] aux = new int[items.size() * 2];
                int total = 0;
                for (int i = 0; i < items.size(); i++) {
                    aux[i * 2] = heightProvider(items.get(i).value());
                    aux[i * 2 + 1] = items.get(i).weight();
                    total += items.get(i).weight();
                }
                int off = appendWords(aux);
                int n = alloc(1);
                set(n, 5, off, items.size(), total);
                return n;
            }
        } catch (ReflectiveOperationException e) {
            throw new Unsupported(e.toString());
        }
        throw new Unsupported("HeightProvider " + p.getClass().getSimpleName());
    }

    private int leaf(int kind, int... a) {
        int n = alloc(1);
        set(n, kind, a);
        return n;
    }
}
