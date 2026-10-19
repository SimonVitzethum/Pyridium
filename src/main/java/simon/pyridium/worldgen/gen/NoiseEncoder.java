package simon.pyridium.worldgen.gen;

import java.util.IdentityHashMap;
import java.util.Map;
import java.util.WeakHashMap;
import net.minecraft.world.level.levelgen.synth.PerlinNoise;
import net.minecraft.world.level.levelgen.synth.SimplexNoise;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Noise objects (already constructed and seeded by Vanilla) -> device records (wgf_infra.cuh). Owner: infra.
 * GradientNoise record (70 words): 256 permutation bytes packed 4 per int, then offsetX/Y/Z as doubles (lo, hi).
 * NoiseStack record: [nLayers, (freqLo, freqHi, amplitudeFloatBits, gradientRecordOffset)*n].
 */
final class NoiseEncoder {
    private NoiseEncoder() {
    }

    private static final Map<FeatureCompiler, Map<Object, Integer>> MEMO = new WeakHashMap<>();

    private static synchronized Map<Object, Integer> memo(FeatureCompiler c) {
        return MEMO.computeIfAbsent(c, k -> new IdentityHashMap<>());
    }

    private static int[] gradientWords(Object noise) throws ReflectiveOperationException {
        byte[] perms = (byte[]) ExactPlan.fieldIn(noise, "perms");
        int[] w = new int[70];
        for (int i = 0; i < 256; i++) w[i >> 2] |= (perms[i] & 0xff) << ((i & 3) * 8);
        double[] off = {(double) ExactPlan.fieldIn(noise, "offsetX"), (double) ExactPlan.fieldIn(noise, "offsetY"), (double) ExactPlan.fieldIn(noise, "offsetZ")};
        for (int i = 0; i < 3; i++) {
            long bits = Double.doubleToRawLongBits(off[i]);
            w[64 + i * 2] = (int) bits;
            w[65 + i * 2] = (int) (bits >>> 32);
        }
        return w;
    }

    /** SimplexNoise (2D/3D use the same record). */
    static int simplex(FeatureCompiler c, Object noise) {
        if (noise.getClass() != SimplexNoise.class) throw new ProviderTable.Unsupported("noise:" + noise.getClass().getSimpleName());
        Map<Object, Integer> m = memo(c);
        Integer o = m.get(noise);
        if (o != null) return o;
        try {
            int off = c.pt.appendWords(gradientWords(noise));
            m.put(noise, off);
            return off;
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("simplex:" + e);
        }
    }

    /** NoiseStack made of PerlinNoise layers only (what NormalNoise.create builds). */
    static int perlinStack(FeatureCompiler c, Object stack) {
        Map<Object, Integer> m = memo(c);
        Integer o = m.get(stack);
        if (o != null) return o;
        try {
            if (!stack.getClass().getName().contains("NoiseStack")) throw new ProviderTable.Unsupported("noise:" + stack.getClass().getSimpleName());
            Object[] layers = (Object[]) ExactPlan.fieldIn(stack, "layers");
            int[] w = new int[1 + layers.length * 4];
            w[0] = layers.length;
            for (int i = 0; i < layers.length; i++) {
                Object noise = ExactPlan.fieldIn(layers[i], "noise");
                if (noise.getClass() != PerlinNoise.class) throw new ProviderTable.Unsupported("noise layer:" + noise.getClass().getSimpleName());
                long fb = Double.doubleToRawLongBits((double) ExactPlan.fieldIn(layers[i], "frequency"));
                w[1 + i * 4] = (int) fb;
                w[2 + i * 4] = (int) (fb >>> 32);
                w[3 + i * 4] = Float.floatToRawIntBits((float) ExactPlan.fieldIn(layers[i], "amplitude"));
                w[4 + i * 4] = c.pt.appendWords(gradientWords(noise));
            }
            int off = c.pt.appendWords(w);
            m.put(stack, off);
            return off;
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("noise stack:" + e);
        }
    }

    static int lo(double d) {
        return (int) Double.doubleToRawLongBits(d);
    }

    static int hi(double d) {
        return (int) (Double.doubleToRawLongBits(d) >>> 32);
    }
}
