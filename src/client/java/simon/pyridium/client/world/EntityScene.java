package simon.pyridium.client.world;

import com.mojang.blaze3d.vertex.PoseStack;
import com.mojang.blaze3d.vertex.VertexConsumer;
import com.mojang.logging.LogUtils;
import com.mojang.renderpearl.api.pipeline.PrimitiveTopology;
import java.nio.ByteBuffer;
import it.unimi.dsi.fastutil.longs.Long2ObjectOpenHashMap;
import it.unimi.dsi.fastutil.objects.Reference2ObjectOpenHashMap;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import net.minecraft.client.Minecraft;
import net.minecraft.client.model.Model;
import net.minecraft.client.model.geom.ModelPart;
import net.minecraft.client.model.geom.builders.UVPair;
import net.minecraft.client.renderer.OrderedSubmitNodeCollector;
import net.minecraft.client.renderer.SubmitNodeCollection;
import net.minecraft.client.renderer.SubmitNodeCollector;
import net.minecraft.client.renderer.entity.state.EntityRenderState;
import net.minecraft.client.renderer.feature.phase.TranslucentFeatureRenderPhase;
import net.minecraft.client.renderer.item.ItemStackRenderState;
import net.minecraft.client.renderer.rendertype.RenderType;
import net.minecraft.client.renderer.state.level.BlockOutlineRenderState;
import net.minecraft.client.renderer.state.level.CameraRenderState;
import net.minecraft.client.renderer.state.level.PlayerRenderState;
import net.minecraft.world.level.GameType;
import net.minecraft.client.renderer.state.level.QuadParticleRenderState;
import net.minecraft.client.renderer.texture.UvMapping;
import net.minecraft.client.resources.model.geometry.BakedQuad;
import net.minecraft.client.resources.model.geometry.ItemQuads;
import net.minecraft.world.item.ItemDisplayContext;
import net.minecraft.world.phys.Vec3;
import org.joml.Matrix4f;
import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.MemoryUtil;
import org.slf4j.Logger;
import simon.pyridium.client.backend.PydTexture;
import simon.pyridium.client.backend.PydTextureView;
import simon.pyridium.client.gpu.Native;
import simon.pyridium.client.gpu.WorldNative;
import simon.pyridium.client.mixin.ModelPartAccessor;

/**
 * Wesen, Blöcke mit eigenem Modell, Gegenstände: die Teile der Spielmodelle mit ihren Bewegungen.
 * Jedes Teil ist einmal ein Netz mit einem Rechteck je sichtbarem Texel, das danach nur noch bewegt wird.
 */
public final class EntityScene {
    private static final int MAX_BODIES = 1 << 20, BODY = 56, FACET = 52;
    /** So viele neue Netze je Bild: der Rest kommt in den nächsten */
    private static final int NEW_PER_FRAME = 32;
    private static final Geometry LATER = new Geometry(0);
    private static final Logger LOG = LogUtils.getLogger();
    private static final Map<Object, Geometry> GEOMETRIES = new HashMap<>();
    private static final Map<Look, Reference2ObjectOpenHashMap<ModelPart, Geometry>> LOOKS = new HashMap<>();
    private static final Long2ObjectOpenHashMap<Owner> ENTITIES = new Long2ObjectOpenHashMap<>(), BLOCKS = new Long2ObjectOpenHashMap<>();
    private static ByteBuffer instances;
    private static long nextIdentity = 1, frame, nextLog;
    private static int instanceCount, made;
    /** Wie ein Modell bemalt ist; darunter je Teil sein Netz */
    private record Look(PydTexture texture, int tint, float u0, float u1, float v0, float v1) {}
    private record ItemFace(BakedQuad quad, PydTexture texture, int tint) {}
    private record ItemKey(List<ItemFace> faces) {}
    private record CustomKey(RenderType type, List<Surface> faces) {}
    private record Vertex(float x, float y, float z, float u, float v, int color) {}
    private record Surface(PydTexture texture, List<Vertex> vertices) {}
    private static final class Geometry {
        final int mesh; // 0: nichts zu sehen
        long seen;
        Geometry(int mesh) { this.mesh = mesh; }
    }
    /**
     * Die Teile eines Wesens in der Reihenfolge, in der es sie zeigt, jedes mit bleibender Nummer.
     * Meist ist sie dieselbe wie im Bild davor; sonst wird gesucht.
     */
    private static final class Owner {
        Object[] parts = new Object[8];
        RenderType[] types = new RenderType[8];
        long[] ids = new long[8], used = new long[8];
        int count, next;
        long seen;

        long id(Object part, RenderType type) {
            if (seen != frame) {
                seen = frame;
                next = 0;
            }
            int at = -1;
            if (next < count && parts[next].equals(part) && types[next] == type && used[next] != frame) at = next;
            else for (int i = 0; i < count && at < 0; i++) if (used[i] != frame && types[i] == type && parts[i].equals(part)) at = i;
            if (at < 0) {
                at = count++;
                if (at == ids.length) {
                    parts = Arrays.copyOf(parts, 2 * at);
                    types = Arrays.copyOf(types, 2 * at);
                    ids = Arrays.copyOf(ids, 2 * at);
                    used = Arrays.copyOf(used, 2 * at);
                }
                parts[at] = part;
                types[at] = type;
                ids[at] = nextIdentity++;
            }
            used[at] = frame;
            next = at + 1;
            return ids[at];
        }
    }

    private EntityScene() {}

    public static void reset() {
        GEOMETRIES.clear();
        LOOKS.clear();
        ENTITIES.clear();
        BLOCKS.clear();
        frame = nextLog = 0;
    }

    public static void render(CameraRenderState camera, Vec3 renderPosition) {
        Minecraft mc = Minecraft.getInstance();
        var state = mc.gameRenderer.gameRenderState().levelRenderState;
        frame++;
        if (instances == null) instances = MemoryUtil.memAlloc(BODY * 256);
        instanceCount = made = 0;
        Collector collector = new Collector(camera, renderPosition);
        PoseStack poses = new PoseStack();
        for (EntityRenderState entity : state.entityRenderStates) {
            long id = ((PyritEntityState)entity).pyridium$id();
            collector.own(ENTITIES, id);
            if (id == 0) throw new IllegalStateException("Entity-Renderzustand ohne stabile Identität");
            mc.levelRenderer.entityRenderDispatcher().submit(entity, camera,
                entity.x - camera.pos.x, entity.y - camera.pos.y, entity.z - camera.pos.z, poses, collector);
        }
        for (var block : state.blockEntityRenderStates) {
            collector.own(BLOCKS, block.blockPos.asLong());
            poses.pushPose();
            poses.translate(block.blockPos.getX() - camera.pos.x, block.blockPos.getY() - camera.pos.y, block.blockPos.getZ() - camera.pos.z);
            mc.levelRenderer.blockEntityRenderDispatcher().submit(block, poses, collector, camera);
            poses.popPose();
        }
        if (state.blockOutlineRenderState != null) collector.outline(state.blockOutlineRenderState, poses);
        hand(mc, state.playerRenderState, camera, collector);
        ParticleScene.begin();
        for (var group : state.particlesRenderState.particles) if (group instanceof QuadParticleRenderState quads) ParticleScene.add(quads);
        ParticleScene.weather(state.weatherRenderState, camera.pos, state.gameTime % 72000 + state.worldPartialTicks);
        try (var stack = MemoryStack.stackPush()) {
            var origin = stack.mallocDouble(3).put(0, renderPosition.x).put(1, renderPosition.y).put(2, renderPosition.z);
            WorldNative.bodies(MemoryUtil.memAddress(instances), instanceCount, MemoryUtil.memAddress(origin));
            origin.put(0, camera.pos.x).put(1, camera.pos.y).put(2, camera.pos.z);
            ParticleScene.show(MemoryUtil.memAddress(origin));
        }
        if (frame % 60 == 0) {
            ENTITIES.values().removeIf(o -> frame - o.seen > 120);
            BLOCKS.values().removeIf(o -> frame - o.seen > 120);
            GEOMETRIES.values().removeIf(EntityScene::old);
            LOOKS.values().removeIf(parts -> {
                parts.values().removeIf(EntityScene::old);
                return parts.isEmpty();
            });
        }
        int unhandledGroups = 0;
        for (var phase : collector.allPhases()) if (!phase.isEmpty()) unhandledGroups++;
        if (System.currentTimeMillis() >= nextLog) {
            nextLog = System.currentTimeMillis() + 10000;
            LOG.info("Pyridium: {} Entities, {} Block-Entities, {} Modellteile, {} Netze; {} Item- und {} Custom-Instanzen; {} noch nicht übernommene Featuregruppen",
                state.entityRenderStates.size(), state.blockEntityRenderStates.size(), instanceCount, GEOMETRIES.size() + LOOKS.values().stream().mapToInt(Map::size).sum(),
                collector.itemInstances, collector.customInstances, unhandledGroups);
        }
        // These snapshots are consumed exactly once, just as Vanilla submitFeatures does.
        state.entityRenderStates.clear();
        state.blockEntityRenderStates.clear();
    }

    /** Pyrit braucht ein Netz noch im Bild danach */
    private static boolean old(Geometry g) {
        if (frame - g.seen <= 240) return false;
        if (g.mesh != 0) WorldNative.freeMesh(g.mesh);
        return true;
    }

    /**
     * Die Hand hat ein eigenes Sichtfeld und wird zum Auge hin verkleinert: Im Bild ändert das
     * nichts, aber sie bleibt innerhalb des Spielers und steckt nie in einer Wand.
     */
    private static final float HAND_SIZE = .35f;
    private static void hand(Minecraft mc, PlayerRenderState player, CameraRenderState camera, Collector collector) {
        var game = mc.gameRenderer.gameRenderState();
        if (camera.isPanoramicMode || !player.hasPlayer || !game.optionsRenderState.cameraType.isFirstPerson()
            || camera.entityRenderState.isSleeping || game.guiRenderState.isHudHidden
            || mc.gameMode == null || mc.gameMode.getPlayerMode() == GameType.SPECTATOR) return;
        float world = Math.abs(camera.projectionMatrix.m11());
        float wide = world > 0 ? 1 / (world * (float)Math.tan(Math.toRadians(camera.hudFov) / 2)) : 1;
        PoseStack poses = new PoseStack();
        poses.mulPose(camera.viewRotationMatrix.invert(new Matrix4f()));
        poses.mulPose(new Matrix4f().scaling(HAND_SIZE * wide, HAND_SIZE * wide, HAND_SIZE));
        HandBob bob = (HandBob)mc.gameRenderer;
        bob.pyridium$bobHurt(camera, poses);
        if (game.optionsRenderState.bobView) bob.pyridium$bobView(camera, poses);
        collector.own(BLOCKS, Long.MIN_VALUE + 1);
        collector.direct = true;
        mc.gameRenderer.firstPersonHandsAndItemsRenderer.submitHandsWithItems(camera.cameraEntityPartialTicks, poses, collector,
            player, player.firstPersonHandsAndItems);
        collector.direct = false;
    }

    private static final class Collector extends SubmitNodeCollection implements SubmitNodeCollector {
        final CameraRenderState camera;
        final Vec3 renderPosition;
        final Map<RenderType, PydTexture> textures = new HashMap<>();
        boolean direct; // direct: nur vom Auge aus zu sehen
        Owner owner;
        int itemInstances, customInstances;
        Look last;
        Reference2ObjectOpenHashMap<ModelPart, Geometry> painted;

        void own(Long2ObjectOpenHashMap<Owner> all, long id) {
            owner = all.get(id);
            if (owner == null) all.put(id, owner = new Owner());
        }

        Collector(CameraRenderState camera, Vec3 renderPosition) {
            super(false, new TranslucentFeatureRenderPhase());
            this.camera = camera;
            this.renderPosition = renderPosition;
        }

        @Override public OrderedSubmitNodeCollector order(int order) { return this; }

        // Pyrit traces physical shadows from the same model geometry. Do not
        // enqueue Vanilla's duplicate screen-space shadow decals.
        @Override public void submitShadow(PoseStack poses, float radius, java.util.List<EntityRenderState.ShadowPiece> pieces) {}

        @Override
        public <S> void submitModel(Model<? super S> model, S state, PoseStack poses, RenderType renderType,
            int light, int overlay, int tint, UvMapping uv, int outline) {
            if (renderType.isOutline()) return;
            PydTexture texture = texture(renderType);
            if (texture == null) return;
            model.setupAnim(state);
            var look = new Look(texture, tint, uv == null ? 0 : uv.getU(0), uv == null ? 1 : uv.getU(1), uv == null ? 0 : uv.getV(0), uv == null ? 1 : uv.getV(1));
            if (!look.equals(last)) {
                last = look;
                painted = LOOKS.computeIfAbsent(look, k -> new Reference2ObjectOpenHashMap<>());
            }
            visit(model.root(), poses, renderType, texture, tint, uv);
        }

        private void visit(ModelPart part, PoseStack poses, RenderType type, PydTexture texture, int tint, UvMapping uv) {
            if (!part.visible) return;
            poses.pushPose();
            part.translateAndRotate(poses);
            ModelPartAccessor access = (ModelPartAccessor)(Object)part;
            if (!part.skipDraw && !access.pyridium$cubes().isEmpty()) {
                Geometry geo = painted.get(part);
                if (geo == null) {
                    if (made++ >= NEW_PER_FRAME) geo = LATER;
                    else painted.put(part, geo = new Geometry(createMesh(partSurfaces(access.pyridium$cubes(), texture, tint, uv))));
                }
                submitGeometry(geo, part, type, poses);
            }
            for (ModelPart child : access.pyridium$children().values()) visit(child, poses, type, texture, tint, uv);
            poses.popPose();
        }

        private PydTexture texture(RenderType type) {
            if (textures.containsKey(type)) return textures.get(type);
            PydTexture result = null;
            for (var binding : type.prepare().textures()) {
                if (binding.name().equals("Sampler0") && binding.textureView() instanceof PydTextureView view) {
                    PydTexture p = view.pyd();
                    if (p.bpp == 4 && !p.isClosed()) result = p;
                    break;
                }
            }
            textures.put(type, result);
            return result;
        }

        @Override
        public void submitItem(PoseStack poses, ItemDisplayContext display, int light, int overlay, int outline,
            int[] tints, ItemQuads quads, ItemStackRenderState.FoilType foil) {
            List<ItemFace> faces = new ArrayList<>(quads.all().size());
            for (BakedQuad quad : quads.all()) {
                var material = quad.materialInfo();
                PydTexture texture = texture(material.itemRenderType());
                if (texture == null) continue;
                int i = material.tintIndex();
                faces.add(new ItemFace(quad, texture, i >= 0 && i < tints.length ? tints[i] : -1));
            }
            if (faces.isEmpty()) return;
            ItemKey key = new ItemKey(List.copyOf(faces));
            Geometry geo = geometry(key, () -> {
                List<Surface> surfaces = new ArrayList<>(faces.size());
                for (ItemFace face : faces) {
                    List<Vertex> vertices = new ArrayList<>(4);
                    for (int c = 0; c < 4; c++) {
                        var p = face.quad.position(c);
                        long uv = face.quad.packedUV(c);
                        vertices.add(new Vertex(p.x(), p.y(), p.z(), UVPair.unpackU(uv), UVPair.unpackV(uv), face.tint));
                    }
                    surfaces.add(new Surface(face.texture, List.copyOf(vertices)));
                }
                return surfaces;
            });
            // Submission slot remains stable even when the held item changes.
            submitGeometry(geo, display, null, poses);
            if (geo.mesh != 0) itemInstances++;
        }

        @Override
        public void submitCustomGeometry(PoseStack poses, RenderType type, SubmitNodeCollector.CustomGeometryRenderer renderer) {
            if (type.isOutline()) return;
            if (type.primitiveTopology() != PrimitiveTopology.QUADS) {
                super.submitCustomGeometry(poses, type, renderer);
                return;
            }
            // Emit original local vertices, never camera-relative vertices: moving
            // a billboard/item must change its pose, not rebuild its GPU DAG.
            SurfaceConsumer consumer = new SurfaceConsumer(texture(type));
            renderer.render(new PoseStack().last(), consumer);
            List<Surface> surfaces = consumer.finish();
            if (surfaces.isEmpty()) return;
            CustomKey key = new CustomKey(type, surfaces);
            Geometry geo = geometry(key, () -> surfaces);
            submitGeometry(geo, type, type, poses);
            if (geo.mesh != 0) customInstances++;
        }

        private void submitGeometry(Geometry geo, Object part, RenderType type, PoseStack poses) {
            geo.seen = frame;
            long id = owner.id(part, type);
            if (geo.mesh == 0) return;
            append(id, geo.mesh, poses.last().pose(), (float)(camera.pos.x - renderPosition.x), (float)(camera.pos.y - renderPosition.y),
                (float)(camera.pos.z - renderPosition.z), direct);
        }

        /** Rahmen um den Block, auf den der Spieler zeigt */
        void outline(BlockOutlineRenderState state, PoseStack poses) {
            Geometry geo = geometry(state.shape(), () -> {
                List<Surface> surfaces = new ArrayList<>();
                state.shape().forAllEdges((x0, y0, z0, x1, y1, z1) -> bar(surfaces, (float)x0, (float)y0, (float)z0, (float)x1, (float)y1, (float)z1));
                return surfaces;
            });
            own(BLOCKS, Long.MIN_VALUE);
            poses.pushPose();
            poses.translate(state.pos().getX() - camera.pos.x, state.pos().getY() - camera.pos.y, state.pos().getZ() - camera.pos.z);
            direct = true;
            submitGeometry(geo, "rahmen", null, poses);
            direct = false;
            poses.popPose();
        }

        private static void bar(List<Surface> to, float x0, float y0, float z0, float x1, float y1, float z1) {
            float r = 1 / 256f;
            float[] a = {x0 - r, y0 - r, z0 - r}, b = {x1 + r, y1 + r, z1 + r};
            for (int d = 0; d < 3; d++) for (int side = 0; side < 2; side++) {
                List<Vertex> v = new ArrayList<>(4);
                for (int c = 0; c < 4; c++) {
                    float[] p = new float[3];
                    p[d] = side == 0 ? a[d] : b[d];
                    p[(d + 1) % 3] = c == 1 || c == 2 ? b[(d + 1) % 3] : a[(d + 1) % 3];
                    p[(d + 2) % 3] = c >= 2 ? b[(d + 2) % 3] : a[(d + 2) % 3];
                    v.add(new Vertex(p[0], p[1], p[2], 0, 0, 0xFF000000));
                }
                to.add(new Surface(null, v));
            }
        }
    }

    private static List<Surface> partSurfaces(List<ModelPart.Cube> cubes, PydTexture texture, int tint, UvMapping uv) {
        List<Surface> surfaces = new ArrayList<>();
        for (var cube : cubes) for (var polygon : cube.polygons) {
            List<Vertex> vertices = new ArrayList<>(4);
            for (var v : polygon.vertices()) vertices.add(new Vertex(v.x() / 16, v.y() / 16, v.z() / 16,
                uv == null ? v.u() : uv.getU(v.u()), uv == null ? v.v() : uv.getV(v.v()), tint));
            surfaces.add(new Surface(texture, List.copyOf(vertices)));
        }
        return surfaces;
    }

    /** Sammelt nur die Ecken ein */
    private static final class SurfaceConsumer implements VertexConsumer {
        final PydTexture texture;
        final List<Surface> faces = new ArrayList<>();
        final List<Vertex> vertices = new ArrayList<>(4);
        float x, y, z, u, v;
        int color;
        boolean pending;
        SurfaceConsumer(PydTexture texture) { this.texture = texture; }
        private void flush() {
            if (!pending) return;
            vertices.add(new Vertex(x, y, z, u, v, color));
            if (vertices.size() == 4) {
                faces.add(new Surface(texture, List.copyOf(vertices)));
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

    private static Geometry geometry(Object key, java.util.function.Supplier<List<Surface>> surfaces) {
        Geometry geo = GEOMETRIES.get(key);
        if (geo != null) return geo;
        if (made++ >= NEW_PER_FRAME) return LATER;
        geo = new Geometry(createMesh(surfaces.get()));
        GEOMETRIES.put(key, geo);
        return geo;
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
        void rect(Vertex[] q, float s0, float t0, float s1, float t1, int rgb) {
            if (count + 2 > room) at = MemoryUtil.nmemRealloc(at, (long)FACET * (room *= 2));
            for (int k = 0; k < 2; k++) {
                corner(0, q, s0, t0);
                corner(1, q, k == 0 ? s1 : s1, k == 0 ? t0 : t1);
                corner(2, q, k == 0 ? s1 : s0, t1);
                long o = at + (long)count * FACET + 36;
                for (int c = 0; c < 3; c++) MemoryUtil.memPutFloat(o + 4L * c, LINEAR[rgb >> 16 - 8 * c & 255]);
                MemoryUtil.memPutInt(o + 12, 0);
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
            out.rect(q, (float)i / n, (float)j / m, (float)(i + w) / n, (float)(j + h) / m, rgb);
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

    private static void append(long id, int mesh, Matrix4f m, float x, float y, float z, boolean direct) {
        if (instanceCount >= MAX_BODIES) return;
        if ((instanceCount + 1) * BODY > instances.capacity()) instances = MemoryUtil.memRealloc(instances, instances.capacity() * 2);
        int o = instanceCount++ * BODY;
        instances.putInt(o, mesh);
        instances.putInt(o + 4, (int)(id % 0xFFFFFE) + 1 | (direct ? 0x80000000 : 0));
        // JOML-Spalten -> Zeilen 3 x 4
        instances.putFloat(o + 8, m.m00()).putFloat(o + 12, m.m10()).putFloat(o + 16, m.m20()).putFloat(o + 20, m.m30() + x);
        instances.putFloat(o + 24, m.m01()).putFloat(o + 28, m.m11()).putFloat(o + 32, m.m21()).putFloat(o + 36, m.m31() + y);
        instances.putFloat(o + 40, m.m02()).putFloat(o + 44, m.m12()).putFloat(o + 48, m.m22()).putFloat(o + 52, m.m32() + z);
    }
}
