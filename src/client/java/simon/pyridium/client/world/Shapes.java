package simon.pyridium.client.world;

import com.mojang.blaze3d.vertex.VertexConsumer;
import com.mojang.logging.LogUtils;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import net.minecraft.client.model.geom.ModelPart;
import net.minecraft.client.renderer.texture.UvMapping;
import org.lwjgl.system.MemoryUtil;
import org.slf4j.Logger;
import simon.pyridium.client.backend.PydTexture;
import simon.pyridium.client.gpu.Native;
import simon.pyridium.client.gpu.WorldNative;

/**
 * Die Netze zu den Modellen des Spiels: ein Rechteck je sichtbarem Texel, gleiche nur einmal.
 * Suchen darf jeder Faden, bauen nur der Hauptfaden zwischen zwei Durchgängen.
 */
final class Shapes {
    private static final Logger LOG = LogUtils.getLogger();
    private static final int FACET = 52;
    /** So viele neue Netze je Takt: der Rest kommt im nächsten */
    private static final int NEW_PER_TICK = 96;
    /** Pyrit braucht ein Netz noch im Bild danach; Haltungen sind höchstens acht Takte alt */
    private static final int KEEP = 100;
    private static final Map<Object, Geometry> ALL = new HashMap<>();
    private static int made;

    record Vertex(float x, float y, float z, float u, float v, int color) {}
    /** Stoffe mit eigenen Farben, Reihenfolge wie `special` in native/world/kinds.zig */
    static final int SKIN = 1, JELLY = 2, FOIL = 3, FIRE = 4, BOLT = 5, PEARL = 6;
    record Surface(PydTexture texture, List<Vertex> vertices, int stuff) {
        Surface(PydTexture texture, List<Vertex> vertices) { this(texture, vertices, 0); }
    }
    record Wish(Object key, List<Surface> surfaces) {}
    static final class Geometry {
        final int mesh; // 0: nichts zu sehen
        int seen;
        boolean gone;
        Geometry(int mesh) { this.mesh = mesh; }
    }

    private Shapes() {}

    static int count() { return ALL.size(); }
    static void reset() { ALL.clear(); }
    /** Neuer Takt: neue Netze wieder erlaubt */
    static void begin() { made = 0; }
    static Geometry find(Object key) { return ALL.get(key); }
    /** null: für diesen Takt genug gebaut */
    static Geometry make(Object key, List<Surface> surfaces) {
        Geometry g = ALL.get(key);
        if (g != null || made >= NEW_PER_TICK) return g;
        made++;
        g = new Geometry(createMesh(surfaces));
        g.seen = Crowd.ticks;
        ALL.put(key, g);
        return g;
    }
    static void clean() {
        ALL.values().removeIf(g -> {
            if (Crowd.ticks - g.seen <= KEEP) return false;
            if (g.mesh != 0) WorldNative.freeMesh(g.mesh);
            return g.gone = true;
        });
    }

    /** Ein Balken: Quader von a nach b */
    static void bar(List<Surface> to, float x0, float y0, float z0, float x1, float y1, float z1, float r, int color) {
        float[] a = {x0 - r, y0 - r, z0 - r}, b = {x1 + r, y1 + r, z1 + r};
        for (int d = 0; d < 3; d++) for (int side = 0; side < 2; side++) {
            List<Vertex> v = new ArrayList<>(4);
            for (int c = 0; c < 4; c++) {
                float[] p = new float[3];
                p[d] = side == 0 ? a[d] : b[d];
                p[(d + 1) % 3] = c == 1 || c == 2 ? b[(d + 1) % 3] : a[(d + 1) % 3];
                p[(d + 2) % 3] = c >= 2 ? b[(d + 2) % 3] : a[(d + 2) % 3];
                v.add(new Vertex(p[0], p[1], p[2], 0, 0, color));
            }
            to.add(new Surface(null, v));
        }
    }

    static List<Surface> partSurfaces(List<ModelPart.Cube> cubes, PydTexture texture, int tint, UvMapping uv, int stuff) {
        List<Surface> surfaces = new ArrayList<>();
        for (var cube : cubes) for (var polygon : cube.polygons) {
            List<Vertex> vertices = new ArrayList<>(4);
            for (var v : polygon.vertices()) vertices.add(new Vertex(v.x() / 16, v.y() / 16, v.z() / 16,
                uv == null ? v.u() : uv.getU(v.u()), uv == null ? v.v() : uv.getV(v.v()), tint));
            surfaces.add(new Surface(texture, List.copyOf(vertices), stuff));
        }
        return surfaces;
    }

    /** Sammelt nur die Ecken ein */
    static final class SurfaceConsumer implements VertexConsumer {
        final PydTexture texture;
        final List<Surface> faces = new ArrayList<>();
        final List<Vertex> vertices = new ArrayList<>(4);
        float x, y, z, u, v;
        int color;
        boolean pending;
        int stuff;
        SurfaceConsumer(PydTexture texture) { this.texture = texture; }
        private void flush() {
            if (!pending) return;
            vertices.add(new Vertex(x, y, z, u, v, color));
            if (vertices.size() == 4) {
                faces.add(new Surface(texture, List.copyOf(vertices), stuff));
                vertices.clear();
            }
            pending = false;
        }
        List<Surface> finish() {
            flush();
            if (!vertices.isEmpty()) throw new IllegalArgumentException("Unvollständige Custom-Quad-Geometrie");
            return List.copyOf(faces);
        }
        @Override public VertexConsumer addVertex(float x, float y, float z) {
            flush(); this.x = x; this.y = y; this.z = z; u = v = 0; color = -1; pending = true; return this;
        }
        @Override public VertexConsumer setColor(int r, int g, int b, int a) { color = a << 24 | r << 16 | g << 8 | b; return this; }
        @Override public VertexConsumer setColor(int argb) { color = argb; return this; }
        @Override public VertexConsumer setUv(float u, float v) { this.u = u; this.v = v; return this; }
        @Override public VertexConsumer setUv1(int u, int v) { return this; }
        @Override public VertexConsumer setUv2(int u, int v) { return this; }
        @Override public VertexConsumer setUv3(float u, float v) { return this; }
        @Override public VertexConsumer setNormal(float x, float y, float z) { return this; }
        @Override public VertexConsumer setLineWidth(float width) { return this; }
    }

    /** Ausschnitt einer Textur, vom Grafikspeicher geholt */
    private record Pixels(int x, int y, int w, int h, int[] abgr) {
        int at(float u, float v, int tw, int th) {
            int px = Math.floorMod((int)Math.floor(u * tw), tw), py = Math.floorMod((int)Math.floor(v * th), th);
            return abgr[Math.clamp(py - y, 0, h - 1) * w + Math.clamp(px - x, 0, w - 1)];
        }
    }

    private static Pixels read(PydTexture t, float u0, float v0, float u1, float v1) {
        int tw = t.getWidth(0), th = t.getHeight(0);
        int x0 = Math.clamp((int)Math.floor(u0 * tw), 0, tw - 1), x1 = Math.clamp((int)Math.ceil(u1 * tw), x0 + 1, tw);
        int y0 = Math.clamp((int)Math.floor(v0 * th), 0, th - 1), y1 = Math.clamp((int)Math.ceil(v1 * th), y0 + 1, th);
        int w = x1 - x0, h = y1 - y0;
        int[] out = new int[w * h];
        long buffer = MemoryUtil.nmemAlloc(4L * w * h);
        try {
            Native.download2d(buffer, 4L * w, t.ptr + 4L * (y0 * (long)tw + x0), 4L * tw, 4L * w, h);
            for (int i = 0; i < out.length; i++) out[i] = MemoryUtil.memGetInt(buffer + 4L * i);
        } finally { MemoryUtil.nmemFree(buffer); }
        return new Pixels(x0, y0, w, h, out);
    }

    static final float[] LINEAR = new float[256];
    static { for (int i = 0; i < 256; i++) LINEAR[i] = (float)Math.pow(i / 255.0, 2.2); }

    private static int createMesh(List<Surface> surfaces) {
        // Je Textur ein Ausschnitt für alle Flächen
        Map<PydTexture, float[]> bounds = new HashMap<>();
        for (Surface s : surfaces) if (s.texture != null) {
            float[] b = bounds.computeIfAbsent(s.texture, k -> new float[]{1, 1, 0, 0});
            for (Vertex v : s.vertices) {
                b[0] = Math.min(b[0], v.u); b[1] = Math.min(b[1], v.v); b[2] = Math.max(b[2], v.u); b[3] = Math.max(b[3], v.v);
            }
        }
        Map<PydTexture, Pixels> pixels = new HashMap<>();
        bounds.forEach((t, b) -> pixels.put(t, t.isClosed() ? null : read(t, b[0], b[1], b[2], b[3])));
        Facets out = new Facets();
        try {
            for (Surface s : surfaces) facets(out, s, pixels.get(s.texture));
            if (out.count == 0) return 0;
            int mesh = WorldNative.mesh(out.at, out.count);
            if (mesh == 0) LOG.warn("Pyridium: Modellteil mit {} Dreiecken abgelehnt: {}", out.count, WorldNative.error());
            return mesh;
        } finally { MemoryUtil.nmemFree(out.at); }
    }

    private static final class Facets {
        long at = MemoryUtil.nmemAlloc(FACET * 512L);
        int count, room = 512;
        void corner(int k, Vertex[] q, float s, float t) {
            long o = at + (long)count * FACET + 12L * k;
            float a = (1 - s) * (1 - t), b = s * (1 - t), c = s * t, d = (1 - s) * t;
            MemoryUtil.memPutFloat(o, q[0].x * a + q[1].x * b + q[2].x * c + q[3].x * d);
            MemoryUtil.memPutFloat(o + 4, q[0].y * a + q[1].y * b + q[2].y * c + q[3].y * d);
            MemoryUtil.memPutFloat(o + 8, q[0].z * a + q[1].z * b + q[2].z * c + q[3].z * d);
        }
        void rect(Vertex[] q, float s0, float t0, float s1, float t1, int rgb, int stuff) {
            if (count + 2 > room) at = MemoryUtil.nmemRealloc(at, (long)FACET * (room *= 2));
            for (int k = 0; k < 2; k++) {
                corner(0, q, s0, t0);
                corner(1, q, k == 0 ? s1 : s1, k == 0 ? t0 : t1);
                corner(2, q, k == 0 ? s1 : s0, t1);
                long o = at + (long)count * FACET + 36;
                for (int c = 0; c < 3; c++) MemoryUtil.memPutFloat(o + 4L * c, LINEAR[rgb >> 16 - 8 * c & 255]);
                MemoryUtil.memPutInt(o + 12, stuff == 0 ? 0 : 4096 + stuff); // eigene Farbe, sonst wie der Stoff
                count++;
            }
        }
    }

    /** Ein Rechteck je Texel; gleiche nebeneinander werden eins */
    private static void facets(Facets out, Surface s, Pixels px) {
        Vertex[] q = s.vertices.toArray(new Vertex[0]);
        int tw = px == null ? 1 : s.texture.getWidth(0), th = px == null ? 1 : s.texture.getHeight(0);
        int n = px == null ? 1 : steps(q[0], q[1], tw, th), m = px == null ? 1 : steps(q[0], q[3], tw, th);
        int[] c = new int[n * m];
        for (int j = 0; j < m; j++) for (int i = 0; i < n; i++) {
            float a = (i + .5f) / n, b = (j + .5f) / m, w0 = (1 - a) * (1 - b), w1 = a * (1 - b), w2 = a * b, w3 = (1 - a) * b;
            int t = px == null ? -1 : px.at(q[0].u * w0 + q[1].u * w1 + q[2].u * w2 + q[3].u * w3, q[0].v * w0 + q[1].v * w1 + q[2].v * w2 + q[3].v * w3, tw, th);
            float[] k = new float[4];
            for (int e = 0; e < 4; e++) k[e] = (q[0].color >>> 24 - 8 * e & 255) * w0 + (q[1].color >>> 24 - 8 * e & 255) * w1 + (q[2].color >>> 24 - 8 * e & 255) * w2 + (q[3].color >>> 24 - 8 * e & 255) * w3;
            if ((t >>> 24) * k[0] < 25 * 255) continue; // durchsichtig
            c[j * n + i] = 0xFF000000 | Math.round((t & 255) * k[1] / 255) << 16 | Math.round((t >> 8 & 255) * k[2] / 255) << 8 | Math.round((t >> 16 & 255) * k[3] / 255);
        }
        for (int j = 0; j < m; j++) for (int i = 0; i < n; i++) {
            int rgb = c[j * n + i];
            if (rgb == 0) continue;
            int w = 1, h = 1;
            while (i + w < n && c[j * n + i + w] == rgb) w++;
            grow: while (j + h < m) {
                for (int k = 0; k < w; k++) if (c[(j + h) * n + i + k] != rgb) break grow;
                h++;
            }
            for (int y = 0; y < h; y++) java.util.Arrays.fill(c, (j + y) * n + i, (j + y) * n + i + w, 0);
            out.rect(q, (float)i / n, (float)j / m, (float)(i + w) / n, (float)(j + h) / m, rgb, s.stuff);
        }
    }

    /** Texel entlang einer Kante; feiner als 1/64 Block lohnt nicht */
    private static int steps(Vertex a, Vertex b, int tw, int th) {
        int texels = Math.round(Math.max(Math.abs(a.u - b.u) * tw, Math.abs(a.v - b.v) * th));
        return Math.clamp(Math.min(texels, (int)Math.ceil(distance(a, b) * 64)), 1, 128);
    }

    private static float distance(Vertex a, Vertex b) {
        float x = a.x - b.x, y = a.y - b.y, z = a.z - b.z;
        return (float)Math.sqrt(x * x + y * y + z * z);
    }
}
