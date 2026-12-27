package simon.pyridium.client.world;

import com.mojang.blaze3d.vertex.PoseStack;
import com.mojang.renderpearl.api.pipeline.PrimitiveTopology;
import com.mojang.renderpearl.api.textures.GpuTextureView;
import it.unimi.dsi.fastutil.objects.Reference2ObjectOpenHashMap;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;
import net.fabricmc.fabric.api.client.renderer.v1.mesh.Mesh;
import net.fabricmc.fabric.api.client.renderer.v1.mesh.MeshView;
import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.Font;
import net.minecraft.client.gui.font.TextRenderable;
import net.minecraft.client.model.Model;
import net.minecraft.client.model.geom.ModelPart;
import net.minecraft.client.model.geom.builders.UVPair;
import net.minecraft.client.renderer.OrderedSubmitNodeCollector;
import net.minecraft.client.renderer.SubmitNodeCollection;
import net.minecraft.client.renderer.SubmitNodeCollector;
import net.minecraft.client.renderer.block.MovingBlockRenderState;
import net.minecraft.client.renderer.block.dispatch.BlockStateModelPart;
import net.minecraft.client.renderer.chunk.ChunkSectionLayer;
import net.minecraft.client.renderer.entity.state.EntityRenderState;
import net.minecraft.client.renderer.feature.phase.TranslucentFeatureRenderPhase;
import net.minecraft.client.renderer.item.ItemStackRenderState;
import net.minecraft.client.renderer.rendertype.RenderType;
import net.minecraft.client.renderer.rendertype.RenderTypes;
import net.minecraft.client.renderer.state.level.BlockOutlineRenderState;
import net.minecraft.client.renderer.state.level.CameraRenderState;
import net.minecraft.client.renderer.texture.TextureAtlasSprite;
import net.minecraft.client.renderer.texture.UvMapping;
import net.minecraft.client.resources.model.ModelBakery;
import net.minecraft.client.resources.model.geometry.BakedQuad;
import net.minecraft.client.resources.model.geometry.ItemQuads;
import net.minecraft.core.Direction;
import net.minecraft.network.chat.Component;
import net.minecraft.util.ARGB;
import net.minecraft.util.FormattedCharSequence;
import net.minecraft.util.RandomSource;
import net.minecraft.world.item.ItemDisplayContext;
import net.minecraft.world.phys.Vec3;
import org.joml.Matrix4f;
import org.joml.Quaternionf;
import org.lwjgl.system.MemoryUtil;
import simon.pyridium.client.backend.PydTexture;
import simon.pyridium.client.backend.PydTextureView;
import simon.pyridium.client.gpu.WorldNative;
import simon.pyridium.client.mixin.ModelPartAccessor;
import simon.pyridium.client.world.Shapes.Geometry;
import simon.pyridium.client.world.Shapes.Surface;
import simon.pyridium.client.world.Shapes.Vertex;

/**
 * Nimmt entgegen, was das Spiel zu einem Wesen zeigen würde, und schreibt daraus dessen Haltung:
 * je Teil ein Netz, ein Name und eine Bewegung. Jeder Faden hat seinen eigenen.
 */
final class Poser extends SubmitNodeCollection implements SubmitNodeCollector {
    private static final int ROW = 56;
    private static final int[] NO_TINT = {};
    /** Bilder zu den Arten zu malen; auf Nebenfäden nur zu lesen */
    private static final Map<RenderType, PydTexture> TEXTURES = new HashMap<>();

    /** Wie ein Modell bemalt ist; darunter je Teil sein Netz */
    private record Look(PydTexture texture, int tint, float u0, float u1, float v0, float v1, int stuff) {}
    private record ItemFace(BakedQuad quad, PydTexture texture, int tint) {}
    /** Dieselben Teile (nicht nur gleiche: das zu vergleichen dauerte länger als sie zu zeigen) mit denselben Farben */
    private record Quads(Object[] parts, int[] tints) {
        @Override public boolean equals(Object o) {
            if (!(o instanceof Quads q) || q.parts.length != parts.length || !Arrays.equals(q.tints, tints)) return false;
            for (int i = 0; i < parts.length; i++) if (parts[i] != q.parts[i]) return false;
            return true;
        }
        @Override public int hashCode() {
            int h = Arrays.hashCode(tints);
            for (Object p : parts) h = h * 31 + System.identityHashCode(p);
            return h;
        }
    }

    private final Map<Look, Reference2ObjectOpenHashMap<ModelPart, Geometry>> looks = new HashMap<>();
    private final Map<Object, Geometry> known = new HashMap<>();
    private final List<Shapes.Wish> wishes = new ArrayList<>();
    private final List<RenderType> unknown = new ArrayList<>();
    private Look last;
    private Reference2ObjectOpenHashMap<ModelPart, Geometry> painted;
    private long rows = MemoryUtil.nmemAlloc(ROW * 64);
    private int room = 64, count;
    CameraRenderState camera;
    /** Nur vom Auge aus zu sehen */
    boolean direct;
    /** Etwas fehlte noch / geht nur auf dem Hauptfaden */
    boolean incomplete, alone;
    /** Woraus das Wesen besteht, das gerade kommt: Shapes.SKIN, JELLY oder 0 */
    int body;
    private final java.util.IdentityHashMap<RenderType, Integer> stuffs = new java.util.IdentityHashMap<>();
    /** Der Stoff zu einer Art zu malen; -1: der des Wesens */
    private int stuff(RenderType type) {
        Integer have = stuffs.get(type);
        if (have == null) {
            String name = type.toString();
            name = name.substring(0, Math.min(name.length(), 64)); // der Name steht vorn
            stuffs.put(type, have = type == RenderTypes.lightning() ? Shapes.BOLT : name.contains("glint") ? Shapes.FOIL : name.contains("armor") || name.contains("eyes") ? 0 : -1);
        }
        return have < 0 ? body : have;
    }

    Poser() { super(false, new TranslucentFeatureRenderPhase()); }

    void begin() {
        count = 0;
        incomplete = alone = false;
        body = 0;
    }
    int count() { return count; }
    /** Gibt zurück, wie weit sich ein Teil gegen die letzte Haltung bewegt hat */
    float end(int slot, int tick, int span) { return WorldNative.pose(slot, tick, span, rows, count); }

    // ------------------------------------------------------------ zwischen den Durchgängen, Hauptfaden

    /** Bilder können neu angelegt worden sein */
    static void refresh() { TEXTURES.replaceAll((type, old) -> look(type)); }
    static void forget() { TEXTURES.clear(); }
    /** Was in diesem Durchgang gefehlt hat */
    void serve() {
        for (RenderType type : unknown) TEXTURES.computeIfAbsent(type, Poser::look);
        unknown.clear();
        for (var w : wishes) Shapes.make(w.key(), w.surfaces());
        wishes.clear();
    }
    void clean() {
        looks.values().removeIf(parts -> {
            parts.values().removeIf(g -> g.gone);
            return parts.isEmpty();
        });
        known.values().removeIf(g -> g.gone);
        last = null;
    }
    void reset() {
        looks.clear();
        known.clear();
        wishes.clear();
        unknown.clear();
        last = null;
    }
    private static PydTexture look(RenderType type) {
        for (var binding : type.prepare().textures()) if (binding.name().equals("Sampler0")) return usable(binding.textureView());
        return null;
    }
    private static PydTexture usable(GpuTextureView view) {
        return view instanceof PydTextureView v && v.pyd().bpp == 4 && !v.pyd().isClosed() ? v.pyd() : null;
    }

    // ------------------------------------------------------------ Teile

    private PydTexture texture(RenderType type) {
        PydTexture t = TEXTURES.get(type);
        if (t != null || TEXTURES.containsKey(type)) return t;
        if (!Crowd.aside()) {
            TEXTURES.put(type, t = look(type));
            return t;
        }
        unknown.add(type);
        incomplete = true;
        return null;
    }
    /** null: gibt es noch nicht, ist aber bestellt */
    private Geometry shape(Object key, List<Surface> surfaces) {
        Geometry g = Shapes.find(key);
        if (g != null) return g;
        if (!Crowd.aside()) g = Shapes.make(key, surfaces);
        else wishes.add(new Shapes.Wish(key, surfaces));
        if (g == null) incomplete = true;
        return g;
    }
    private void put(Geometry g, int key, PoseStack poses) {
        if (g == null) return;
        if (g.seen != Crowd.ticks) g.seen = Crowd.ticks;
        if (g.mesh != 0) row(g.mesh, key, poses.last().pose());
    }
    private void row(int mesh, int key, Matrix4f m) {
        if (count == room) rows = MemoryUtil.nmemRealloc(rows, (long)ROW * (room *= 2));
        long o = rows + (long)ROW * count++;
        MemoryUtil.memPutInt(o, mesh | (direct ? 0x80000000 : 0));
        MemoryUtil.memPutInt(o + 4, key);
        // JOML-Spalten -> Zeilen 3 x 4
        MemoryUtil.memPutFloat(o + 8, m.m00()); MemoryUtil.memPutFloat(o + 12, m.m10()); MemoryUtil.memPutFloat(o + 16, m.m20()); MemoryUtil.memPutFloat(o + 20, m.m30());
        MemoryUtil.memPutFloat(o + 24, m.m01()); MemoryUtil.memPutFloat(o + 28, m.m11()); MemoryUtil.memPutFloat(o + 32, m.m21()); MemoryUtil.memPutFloat(o + 36, m.m31());
        MemoryUtil.memPutFloat(o + 40, m.m02()); MemoryUtil.memPutFloat(o + 44, m.m12()); MemoryUtil.memPutFloat(o + 48, m.m22()); MemoryUtil.memPutFloat(o + 52, m.m32());
    }

    @Override public OrderedSubmitNodeCollector order(int order) { return this; }

    @Override
    public <S> void submitModel(Model<? super S> model, S state, PoseStack poses, RenderType type,
        int light, int overlay, int tint, UvMapping uv, int outline) {
        if (type.isOutline()) return;
        PydTexture texture = texture(type);
        if (texture == null) return;
        model.setupAnim(state);
        int stuff = stuff(type);
        var look = new Look(texture, tint, uv == null ? 0 : uv.getU(0), uv == null ? 1 : uv.getU(1), uv == null ? 0 : uv.getV(0), uv == null ? 1 : uv.getV(1), stuff);
        if (!look.equals(last)) {
            last = look;
            painted = looks.computeIfAbsent(look, k -> new Reference2ObjectOpenHashMap<>());
        }
        visit(model.root(), poses, model.getClass().hashCode() * 31 + type.hashCode(), texture, tint, uv, stuff);
    }

    /** `key`: der Weg durch das Modell, auf jedem Faden derselbe */
    private void visit(ModelPart part, PoseStack poses, int key, PydTexture texture, int tint, UvMapping uv, int stuff) {
        if (!part.visible) return;
        poses.pushPose();
        part.translateAndRotate(poses);
        ModelPartAccessor access = (ModelPartAccessor)(Object)part;
        if (!part.skipDraw && !access.pyridium$cubes().isEmpty()) {
            Geometry g = painted.get(part);
            if (g == null) {
                var surfaces = Shapes.partSurfaces(access.pyridium$cubes(), texture, tint, uv, stuff);
                g = shape(surfaces, surfaces);
                if (g != null) painted.put(part, g);
            }
            put(g, key, poses);
        }
        int child = 1;
        for (ModelPart c : access.pyridium$children().values()) visit(c, poses, key * 31 + child++, texture, tint, uv, stuff);
        poses.popPose();
    }

    @Override
    public void submitItem(PoseStack poses, ItemDisplayContext display, int light, int overlay, int outline,
        int[] tints, ItemQuads quads, ItemStackRenderState.FoilType foil) {
        // der Name bleibt derselbe, auch wenn der Gegenstand in der Hand wechselt
        quads(poses, new Object[]{quads, foil}, List.of(quads.all()), tints, 0x17E30000 + display.ordinal(), foil != ItemStackRenderState.FoilType.NONE);
    }
    @Override
    public void submitBlockModel(PoseStack poses, RenderType type, List<BlockStateModelPart> parts, int[] tints, int light, int overlay, int outline) {
        if (type.isOutline()) return;
        List<List<BakedQuad>> all = new ArrayList<>();
        for (var part : parts) {
            all.add(part.getQuads(null));
            for (Direction d : Direction.values()) all.add(part.getQuads(d));
        }
        quads(poses, parts.toArray(), all, tints, 0xB10C, false);
    }
    @Override
    public void submitMovingBlock(PoseStack poses, MovingBlockRenderState block, int outline) {
        List<BlockStateModelPart> parts = new ArrayList<>();
        Minecraft mc = Minecraft.getInstance();
        mc.getModelManager().getBlockStateModelSet().get(block.blockState)
            .collectParts(RandomSource.createThreadLocalInstance(block.blockState.getSeed(block.randomSeedPos)), parts);
        var sources = mc.getBlockColors().getTintSources(block.blockState);
        int[] tints = sources.isEmpty() ? NO_TINT : new int[sources.size()];
        for (int i = 0; i < tints.length; i++) tints[i] = 0xFF000000 | sources.get(i).colorInWorld(block.blockState, block, block.blockPos);
        submitBlockModel(poses, RenderTypes.cutoutMovingBlock(), parts, tints, 0, 0, 0);
    }
    // Fabrics eigene Wege: Modelle anderer Mods, und mit Fabric auch die gewöhnlichen
    @Override
    public void submitBlockModel(PoseStack poses, Function<ChunkSectionLayer, RenderType> types, boolean translucent, List<BlockStateModelPart> parts,
        Mesh mesh, int[] tints, int light, int overlay, int outline) {
        if (!parts.isEmpty()) submitBlockModel(poses, RenderTypes.cutoutMovingBlock(), parts, tints, light, overlay, outline);
        mesh(poses, mesh, tints, 0xB10D, false);
    }
    @Override
    public void submitItem(PoseStack poses, ItemDisplayContext display, int light, int overlay, int outline, int[] tints, ItemQuads quads, MeshView mesh,
        ItemStackRenderState.FoilType foil) {
        if (!quads.all().isEmpty()) submitItem(poses, display, light, overlay, outline, tints, quads, foil);
        mesh(poses, mesh, tints, 0x17E40000 + display.ordinal(), foil != ItemStackRenderState.FoilType.NONE);
    }
    private void mesh(PoseStack poses, MeshView mesh, int[] tints, int name, boolean foil) {
        if (mesh == null || mesh.size() == 0) return;
        boolean before = incomplete;
        incomplete = false;
        List<Surface> surfaces = new ArrayList<>(mesh.size());
        mesh.forEach(q -> {
            RenderType type = q.itemRenderType();
            PydTexture texture = texture(type != null ? type : RenderTypes.cutoutMovingBlock());
            if (texture == null) return;
            int i = q.tintIndex(), tint = i >= 0 && i < tints.length ? tints[i] : -1;
            List<Vertex> vertices = new ArrayList<>(4);
            for (int c = 0; c < 4; c++) vertices.add(new Vertex(q.x(c), q.y(c), q.z(c), q.u(c), q.v(c), ARGB.multiply(q.color(c), tint)));
            surfaces.add(new Surface(texture, List.copyOf(vertices), foil ? Shapes.FOIL : 0));
        });
        if (!incomplete && !surfaces.isEmpty()) put(shape(surfaces, surfaces), name, poses);
        incomplete |= before;
    }
    private void quads(PoseStack poses, Object[] parts, List<List<BakedQuad>> lists, int[] tints, int name, boolean foil) {
        Geometry g = known.get(new Quads(parts, tints));
        if (g == null) {
            boolean before = incomplete;
            incomplete = false;
            List<Surface> surfaces = new ArrayList<>();
            for (var quads : lists) for (BakedQuad quad : quads) {
                var material = quad.materialInfo();
                PydTexture texture = texture(material.itemRenderType());
                if (texture == null) continue;
                int i = material.tintIndex(), tint = i >= 0 && i < tints.length ? tints[i] : -1;
                List<Vertex> vertices = new ArrayList<>(4);
                for (int c = 0; c < 4; c++) {
                    var p = quad.position(c);
                    long uv = quad.packedUV(c);
                    vertices.add(new Vertex(p.x(), p.y(), p.z(), UVPair.unpackU(uv), UVPair.unpackV(uv), tint));
                }
                String what = material.sprite().contents().name().getPath();
                boolean pearl = what.startsWith("item/ender_") || what.equals("item/amethyst_shard") || what.equals("item/nether_star") || what.contains("nautilus_shell");
                surfaces.add(new Surface(texture, List.copyOf(vertices), foil ? Shapes.FOIL : pearl ? Shapes.PEARL : 0));
            }
            if (!incomplete) g = surfaces.isEmpty() ? new Geometry(0) : shape(surfaces, surfaces);
            if (g != null) known.put(new Quads(parts, tints.clone()), g);
            incomplete |= before;
        }
        put(g, name, poses);
    }

    /** Was sich selbst zeichnet, in seinen eigenen Koordinaten: nur die Bewegung wechselt, nicht das Netz */
    @Override
    public void submitCustomGeometry(PoseStack poses, RenderType type, SubmitNodeCollector.CustomGeometryRenderer renderer) {
        if (type.isOutline() || type.primitiveTopology() != PrimitiveTopology.QUADS) return;
        boolean before = incomplete;
        incomplete = false;
        PydTexture texture = texture(type);
        if (!incomplete) {
            var consumer = new Shapes.SurfaceConsumer(texture);
            consumer.stuff = stuff(type);
            renderer.render(new PoseStack().last(), consumer);
            List<Surface> surfaces = consumer.finish();
            if (!surfaces.isEmpty()) put(shape(surfaces, surfaces), type.hashCode(), poses);
        }
        incomplete |= before;
    }

    // ------------------------------------------------------------ Flammen, Leinen, Schrift

    @Override public void submitShadow(PoseStack poses, float radius, List<EntityRenderState.ShadowPiece> pieces) {}

    @Override
    public void submitFlame(PoseStack poses, EntityRenderState state, Quaternionf rotation) {
        if (aside()) return;
        var atlas = Minecraft.getInstance().getAtlasManager();
        TextureAtlasSprite[] fires = {atlas.get(ModelBakery.FIRE_0), atlas.get(ModelBakery.FIRE_1)};
        PydTexture texture = usable(Minecraft.getInstance().getTextureManager().getTexture(fires[0].atlasLocation()).getTextureView());
        if (texture == null) return;
        poses.pushPose();
        float s = state.boundingBoxWidth * 1.4f, h = state.boundingBoxHeight / s;
        poses.scale(s, s, s);
        poses.rotate(rotation);
        poses.translate(0, 0, .3f - (int)h * .02f);
        float r = 1, y = 0, z = 0;
        for (int i = 0; h > 0; i++, h -= .45f, y += .45f, r *= .9f, z -= .03f) {
            var fire = fires[i % 2];
            boolean turned = i / 2 % 2 == 0;
            float u0 = turned ? fire.getU1() : fire.getU0(), u1 = turned ? fire.getU0() : fire.getU1();
            // das Bild im Atlas läuft: je Takt der Folge ein eigenes Netz
            record Fire(TextureAtlasSprite sprite, boolean turned, int step) {}
            Geometry g = shape(new Fire(fire, turned, Math.floorMod(Crowd.ticks, 32)), List.of(new Surface(texture, List.of(
                new Vertex(-.5f, 0, 0, u1, fire.getV1(), -1), new Vertex(.5f, 0, 0, u0, fire.getV1(), -1),
                new Vertex(.5f, 1.4f, 0, u0, fire.getV0(), -1), new Vertex(-.5f, 1.4f, 0, u1, fire.getV0(), -1)), Shapes.FIRE)));
            poses.pushPose();
            poses.translate(0, y, z);
            poses.scale(r, 1, 1);
            put(g, 0xF1A3E000 + i, poses);
            poses.popPose();
        }
        poses.popPose();
    }

    private static final int ROPE = 24;
    @Override
    public void submitLeash(PoseStack poses, EntityRenderState.LeashState rope) {
        Geometry[] shades = new Geometry[2];
        for (int i = 0; i < 2; i++) {
            record Rope(int shade) {}
            List<Surface> bar = new ArrayList<>();
            float k = i == 0 ? 1 : .7f;
            Shapes.bar(bar, 0, -.5f, -.5f, 1, .5f, .5f, 0, 0xFF000000 | (int)(127 * k) << 16 | (int)(102 * k) << 8 | (int)(76 * k));
            shades[i] = shape(new Rope(i), bar);
        }
        Vec3 way = rope.end.subtract(rope.start);
        Vec3 from = Vec3.ZERO;
        for (int i = 1; i <= ROPE; i++) {
            double k = i / (double)ROPE;
            Vec3 to = new Vec3(way.x * k, !rope.slack ? way.y * k : way.y > 0 ? way.y * k * k : way.y - way.y * (1 - k) * (1 - k), way.z * k);
            Vec3 along = to.subtract(from);
            if (along.lengthSqr() < 1e-8) continue;
            Vec3 side = Math.abs(along.y) < .99 * along.length() ? along.cross(new Vec3(0, 1, 0)).normalize().scale(.04) : new Vec3(.04, 0, 0);
            Vec3 up = side.cross(along).normalize().scale(.04);
            poses.pushPose();
            poses.translate(rope.offset.x + from.x, rope.offset.y + from.y + .025, rope.offset.z + from.z);
            poses.mulPose(new Matrix4f((float)along.x, (float)along.y, (float)along.z, 0, (float)up.x, (float)up.y, (float)up.z, 0,
                (float)side.x, (float)side.y, (float)side.z, 0, 0, 0, 0, 1));
            put(shades[i % 2], 0x1EA50000 + i, poses);
            poses.popPose();
            from = to;
        }
    }

    /** Der Vorrat an Buchstaben gehört dem Hauptfaden */
    private boolean aside() {
        if (!Crowd.aside()) return false;
        return alone = true;
    }
    @Override
    public void submitNameTag(PoseStack poses, Vec3 at, int offset, Component name, boolean seeThrough, int light, CameraRenderState camera) {
        if (at == null || aside()) return;
        poses.pushPose();
        poses.translate(at.x, at.y + .5, at.z);
        poses.rotate(camera.orientation);
        poses.scale(.025f, -.025f, .025f);
        submitText(poses, -Minecraft.getInstance().font.width(name) / 2f, offset, name.getVisualOrderText(), false, Font.DisplayMode.NORMAL, light, -1, 0, 0xFF101010);
        poses.popPose();
    }
    @Override
    public void submitText(PoseStack poses, float x, float y, FormattedCharSequence text, boolean shadow, Font.DisplayMode mode,
        int light, int color, int background, int outline) {
        if (aside()) return;
        Font font = Minecraft.getInstance().font;
        List<Surface> surfaces = new ArrayList<>();
        var visitor = new Font.GlyphVisitor() {
            @Override public void acceptGlyph(TextRenderable.Styled glyph) { acceptRenderable(glyph); }
            @Override public void acceptEffect(TextRenderable effect) { acceptRenderable(effect); }
            @Override public void acceptRenderable(TextRenderable one) {
                PydTexture texture = usable(one.textureView());
                if (texture == null) return;
                var consumer = new Shapes.SurfaceConsumer(texture);
                one.render(new Matrix4f(), consumer, light, false);
                surfaces.addAll(consumer.finish());
            }
        };
        if (outline != 0) font.prepare8xTextOutline(text, x, y, outline).visit(visitor);
        int rim = surfaces.size();
        font.prepareText(text, x, y, color, shadow, false, 0).visit(visitor);
        // vor den Rand, sonst liegen beide in einer Ebene
        if (rim != 0) for (int i = rim; i < surfaces.size(); i++) {
            Surface s = surfaces.get(i);
            surfaces.set(i, new Surface(s.texture(), s.vertices().stream().map(v -> new Vertex(v.x(), v.y(), v.z() + .1f, v.u(), v.v(), v.color())).toList()));
        }
        if (!surfaces.isEmpty()) put(shape(surfaces, surfaces), 0x7E870000 + Float.floatToIntBits(y), poses);
    }
    @Override public void submitTextBackground(PoseStack poses, float x0, float y0, float x1, float y1, int color, Font.DisplayMode mode, int light) {}

    /** Rahmen um den Block, auf den der Spieler zeigt */
    void outline(BlockOutlineRenderState state, PoseStack poses) {
        Geometry g = Shapes.find(state.shape());
        if (g == null) {
            List<Surface> surfaces = new ArrayList<>();
            state.shape().forAllEdges((x0, y0, z0, x1, y1, z1) ->
                Shapes.bar(surfaces, (float)x0, (float)y0, (float)z0, (float)x1, (float)y1, (float)z1, 1 / 256f, 0xFF000000));
            g = shape(state.shape(), surfaces);
        }
        put(g, 1, poses);
    }
}
