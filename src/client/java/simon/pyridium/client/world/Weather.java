package simon.pyridium.client.world;

import net.minecraft.core.BlockPos;
import net.minecraft.tags.FluidTags;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.LightningBolt;
import net.minecraft.world.phys.Vec3;
import org.lwjgl.system.MemoryUtil;

/** Blitze, die gerade leuchten, und die Ringe, die alles Bewegte im Wasser hinterlässt. Render-Thread */
final class Weather {
    private static final int MOST = 512, RING = 20;
    private static final double LIFE = 2.5, REACH = 40;
    private static final long RINGS = MemoryUtil.nmemAlloc(MOST * RING);
    // Kreis: die ältesten verschwinden zuerst
    private static final double[] x = new double[MOST], y = new double[MOST], z = new double[MOST], born = new double[MOST];
    private static final float[] strength = new float[MOST];
    private static int next, flash;
    private static Vec3 struck;
    private static double struckAt;

    private Weather() {}

    static void reset() {
        java.util.Arrays.fill(strength, 0);
        struck = null;
    }
    private static double now() { return System.nanoTime() * 1e-9; }

    /** Je Takt einmal für jedes Wesen */
    static void meet(Entity e, Vec3 eye, int tick) {
        if (e instanceof LightningBolt) {
            if (e.getId() != flash) {
                flash = e.getId();
                struck = e.position().add(0, 90, 0);
                struckAt = now();
            }
            return;
        }
        if (Math.floorMod(tick + e.getId(), 3) != 0 || !e.isInWater()) return;
        double dx = e.getX() - e.xOld, dy = e.getY() - e.yOld, dz = e.getZ() - e.zOld, speed = Math.sqrt(dx * dx + dz * dz) + .5 * Math.abs(dy);
        if (speed < .02 || eye.distanceToSqr(e.position()) > REACH * REACH) return;
        // die Oberfläche, falls das Wesen sie berührt
        double top = e.getY() + e.getBbHeight() + .1;
        BlockPos.MutableBlockPos at = new BlockPos.MutableBlockPos();
        for (int by = (int)Math.floor(e.getY() - .3); by <= top; by++) {
            at.set(e.getX(), by, e.getZ());
            var f = e.level().getFluidState(at);
            if (!f.is(FluidTags.WATER)) continue;
            double level = by + f.getHeight(e.level(), at);
            if (level - by == 1) continue; // darüber geht es weiter
            if (level > top) return;
            x[next] = e.getX();
            y[next] = level;
            z[next] = e.getZ();
            born[next] = now();
            strength[next] = (float)Math.clamp(speed * 4 * Math.min(1, e.getBbWidth() * 1.4), .1, 1);
            next = (next + 1) % MOST;
            return;
        }
    }

    /** Schreibt beides in die Ansicht, wie View in native/world/world.zig */
    static void show(long view, Vec3 eye, boolean calm) {
        double now = now();
        float light = 0;
        if (struck != null) {
            // ein Hauptschlag und zwei schwächere danach
            double t = now - struckAt;
            for (double[] beat : new double[][]{{0, 1}, {.13, .55}, {.31, .8}}) if (t >= beat[0]) light = Math.max(light, (float)(beat[1] * Math.exp((beat[0] - t) * 13)));
            if (light < .01f) light = 0;
            if (t > 1) struck = null;
        }
        MemoryUtil.memPutFloat(view + 96, calm ? 0 : light);
        Vec3 at = struck == null ? eye.add(0, 90, 0) : struck;
        MemoryUtil.memPutDouble(view + 104, at.x);
        MemoryUtil.memPutDouble(view + 112, at.y);
        MemoryUtil.memPutDouble(view + 120, at.z);
        int n = 0;
        for (int i = 0; i < MOST; i++) {
            float age = (float)((now - born[i]) / LIFE);
            if (strength[i] == 0 || age >= 1) continue;
            long o = RINGS + (long)RING * n++;
            MemoryUtil.memPutFloat(o, (float)(x[i] - eye.x));
            MemoryUtil.memPutFloat(o + 4, (float)(y[i] - eye.y));
            MemoryUtil.memPutFloat(o + 8, (float)(z[i] - eye.z));
            MemoryUtil.memPutFloat(o + 12, age);
            MemoryUtil.memPutFloat(o + 16, strength[i]);
        }
        MemoryUtil.memPutInt(view + 100, n);
        MemoryUtil.memPutAddress(view + 128, RINGS);
    }
}
