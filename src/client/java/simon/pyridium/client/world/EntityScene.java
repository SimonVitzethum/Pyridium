package simon.pyridium.client.world;

import com.mojang.blaze3d.vertex.PoseStack;
import com.mojang.logging.LogUtils;
import it.unimi.dsi.fastutil.ints.IntArrayList;
import it.unimi.dsi.fastutil.longs.Long2ObjectOpenHashMap;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import net.minecraft.client.Camera;
import net.minecraft.client.Minecraft;
import net.minecraft.client.player.LocalPlayer;
import net.minecraft.client.renderer.culling.Frustum;
import net.minecraft.client.renderer.entity.EntityRenderDispatcher;
import net.minecraft.client.renderer.entity.EntityRenderer;
import net.minecraft.client.renderer.state.level.CameraRenderState;
import net.minecraft.client.renderer.state.level.PlayerRenderState;
import net.minecraft.client.renderer.state.level.QuadParticleRenderState;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.EntityType;
import net.minecraft.world.entity.EntityTypes;
import net.minecraft.world.entity.EquipmentSlot;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.block.entity.BlockEntity;
import net.minecraft.world.phys.AABB;
import net.minecraft.world.phys.Vec3;
import org.joml.Matrix4f;
import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.MemoryUtil;
import org.slf4j.Logger;
import simon.pyridium.client.gpu.WorldNative;
import simon.pyridium.client.mixin.EntityRenderDispatcherAccessor;

/**
 * Wesen, Blöcke mit eigenem Modell, Gegenstände. Das Spiel wird nur in seinem eigenen Takt nach
 * Haltungen gefragt, bei ruhigen oder fernen Wesen noch seltener, und das auf mehreren Fäden.
 * Was dazwischen liegt, rechnet native/world/crowd.zig für jedes Bild.
 */
public final class EntityScene {
    private static final Logger LOG = LogUtils.getLogger();
    private static final int PLACE = 56, LONGEST = 8;
    private static final int HIDDEN = 0, MOVING = 1, FIXED = 2;

    /** Was wir uns zu einem Wesen oder Block merken */
    private static final class Track {
        final int slot, epoch;
        Object subject; // Entity oder BlockEntity
        int seen, last, next;
        boolean posed, shown;
        float rate; // Blöcke je Takt, um die sich seine Teile zuletzt bewegt haben
        long sign;
        Track(int slot) { this.slot = slot; this.epoch = EntityScene.epoch; }
    }

    private static final List<Track> tracks = new ArrayList<>(), again = new ArrayList<>(), alone = new ArrayList<>();
    private static final Long2ObjectOpenHashMap<Track> BLOCKS = new Long2ObjectOpenHashMap<>();
    private static final IntArrayList freeSlots = new IntArrayList();
    private static final Poser[] posers = new Poser[Crew.SIZE];
    private static final EntityRenderDispatcher[] dispatchers = new EntityRenderDispatcher[Crew.SIZE];
    private static Map<EntityType<?>, EntityRenderer<?, ?>> built;
    /** Arten, die nur auf dem Hauptfaden gehen: Karten und Schrift legen Bilder an */
    private static final Set<EntityType<?>> ALONE = ConcurrentHashMap.newKeySet(), BROKEN = ConcurrentHashMap.newKeySet();
    private static final Frustum EVERYWHERE = new Frustum(new Matrix4f(), new Matrix4f()) {
        @Override public boolean isVisible(AABB box) { return true; }
    };
    private static Track hand, outline, self;
    private static int epoch, slots, room, tick, shown, captured;
    private static boolean fresh = true;
    private static long places, nextLog, spent;

    private EntityScene() {}

    public static int shown() { return shown; }

    public static void reset() {
        epoch++;
        tracks.clear();
        BLOCKS.clear();
        freeSlots.clear();
        again.clear();
        alone.clear();
        slots = room = shown = 0;
        places = nextLog = 0;
        hand = outline = self = null;
        fresh = true;
        for (Poser p : posers) if (p != null) p.reset();
        Poser.forget();
        Shapes.reset();
        WorldNative.clearCrowd();
    }

    private static Track track(Object subject) {
        int slot = freeSlots.isEmpty() ? slots++ : freeSlots.popInt();
        if (slot >= room) places = WorldNative.crowdRoom(room = Math.max(256, 2 * room));
        Track t = new Track(slot);
        t.subject = subject;
        t.next = tick;
        return t;
    }
    private static void place(Track t, int state, double ox, double oy, double oz, double x, double y, double z) {
        long o = places + (long)PLACE * t.slot;
        MemoryUtil.memPutDouble(o, ox);
        MemoryUtil.memPutDouble(o + 8, oy);
        MemoryUtil.memPutDouble(o + 16, oz);
        MemoryUtil.memPutDouble(o + 24, x);
        MemoryUtil.memPutDouble(o + 32, y);
        MemoryUtil.memPutDouble(o + 40, z);
        MemoryUtil.memPutInt(o + 48, state);
    }
    private static void hide(Track t) {
        if (t == null || !t.shown) return;
        t.shown = t.posed = false;
        MemoryUtil.memPutInt(places + (long)PLACE * t.slot + 48, HIDDEN);
    }

    public static void render(CameraRenderState camera, Vec3 eye) {
        Minecraft mc = Minecraft.getInstance();
        var state = mc.gameRenderer.gameRenderState().levelRenderState;
        if (posers[0] == null) for (int i = 0; i < posers.length; i++) posers[i] = new Poser();
        for (Poser p : posers) p.camera = camera;
        if (fresh || tick != Crowd.ticks) {
            long t0 = System.nanoTime();
            tick = Crowd.ticks;
            fresh = false;
            Shapes.begin();
            Poser.refresh();
            capture(mc, camera, eye);
            spent = System.nanoTime() - t0;
        }
        PoseStack poses = new PoseStack();
        self(mc, camera, poses);
        Poser poser = posers[0];
        if (state.blockOutlineRenderState != null) {
            if (outline == null) outline = track(null);
            var o = state.blockOutlineRenderState;
            poser.begin();
            poser.direct = true;
            poser.outline(o, poses);
            poser.direct = false;
            now(outline, poser, new Vec3(o.pos().getX(), o.pos().getY(), o.pos().getZ()));
        } else hide(outline);
        poser.begin();
        hand(mc, state.playerRenderState, camera, poser);
        if (poser.count() > 0) {
            if (hand == null) hand = track(null);
            now(hand, poser, eye);
        } else hide(hand);

        ParticleScene.begin();
        for (var group : state.particlesRenderState.particles) if (group instanceof QuadParticleRenderState quads) ParticleScene.add(quads);
        ParticleScene.weather(state.weatherRenderState, camera.pos, state.gameTime % 72000 + state.worldPartialTicks);
        WorldNative.showCrowd(tick, mc.getDeltaTracker().getGameTimeDeltaPartialTick(true));
        try (var stack = MemoryStack.stackPush()) {
            var origin = stack.mallocDouble(3).put(0, camera.pos.x).put(1, camera.pos.y).put(2, camera.pos.z);
            ParticleScene.show(MemoryUtil.memAddress(origin));
        }
        if (System.currentTimeMillis() >= nextLog) {
            nextLog = System.currentTimeMillis() + 10000;
            LOG.info("Pyridium: {} Wesen und Blöcke, {} neue Haltungen im letzten Takt in {} ms auf {} Fäden; {} Netze; Takt: {} geteilt, {} ms",
                shown, captured, Math.round(spent / 1e4) / 100f, Crew.SIZE, Shapes.count(), Crowd.shared, java.util.Arrays.toString(Crowd.took));
        }
        state.entityRenderStates.clear();
        state.blockEntityRenderStates.clear();
    }

    /** Eine Haltung nur für dieses Bild */
    private static void now(Track t, Poser poser, Vec3 at) {
        poser.end(t.slot, tick, 0);
        place(t, FIXED, at.x, at.y, at.z, at.x, at.y, at.z);
        t.shown = t.posed = true;
    }

    /** Sich selbst sieht der Spieler ohne den kleinsten Verzug */
    private static void self(Minecraft mc, CameraRenderState camera, PoseStack poses) {
        Camera cam = mc.gameRenderer.mainCamera();
        LocalPlayer me = mc.player;
        if (me == null || !visible(me, cam, me)) {
            hide(self);
            return;
        }
        float partial = mc.getDeltaTracker().getGameTimeDeltaPartialTick(!me.level().tickRateManager().isEntityFrozen(me));
        if (self == null) self = track(null);
        Poser poser = posers[0];
        EntityRenderDispatcher d = mc.getEntityRenderDispatcher();
        poser.begin();
        poser.body = Shapes.SKIN;
        d.submit(d.extractEntity(me, partial), camera, 0, 0, 0, poses, poser);
        now(self, poser, me.getPosition(partial));
    }
    private static boolean visible(Entity e, Camera cam, LocalPlayer me) {
        return (e != cam.entity() || cam.isDetached() || e instanceof LivingEntity l && l.isSleeping()) && (!(e instanceof LocalPlayer) || cam.entity() == e);
    }

    // ------------------------------------------------------------ im Takt des Spiels

    private static void capture(Minecraft mc, CameraRenderState camera, Vec3 eye) {
        dispatchers(mc);
        List<Track> all = tracks;
        int before = all.size();
        for (Entity e : mc.level.entitiesForRendering()) {
            Weather.meet(e, eye, tick);
            if (e instanceof LocalPlayer) continue;
            Tracked own = (Tracked)e;
            Track t = (Track)own.pyridium$track();
            if (t == null || t.epoch != epoch || t.subject != e) {
                own.pyridium$track(t = track(e));
                all.add(t);
            }
            t.seen = tick;
        }
        for (var chunk : SectionSync.loadedChunks()) for (BlockEntity b : chunk.getBlockEntities().values()) block(b, eye);
        for (BlockEntity b : mc.level.getGloballyRenderedBlockEntities()) block(b, null);
        // wer nicht mehr da ist, gibt seinen Platz frei
        int kept = 0;
        for (int i = 0; i < all.size(); i++) {
            Track t = all.get(i);
            if (t.seen == tick) {
                all.set(kept++, t);
                continue;
            }
            WorldNative.dropCrowd(t.slot);
            freeSlots.add(t.slot);
            if (t.subject instanceof BlockEntity b) BLOCKS.remove(b.getBlockPos().asLong(), t);
            else ((Tracked)t.subject).pyridium$track(null);
        }
        all.subList(kept, all.size()).clear();

        float pixel = 2 / (Math.max(Math.abs(camera.projectionMatrix.m11()), .1f) * Math.max(mc.getWindow().getHeight(), 1));
        captured = shown = 0;
        List<Track> todo = all;
        for (int pass = 0; !todo.isEmpty(); pass++) {
            List<Track> now = todo;
            boolean first = pass == 0, end = pass == 3;
            if (dispatchers[dispatchers.length - 1] == null) some(now, 0, 0, now.size(), first, end, mc, camera, eye, pixel); // die übrigen entstehen noch
            else Crew.run(now.size(), 32, (worker, from, to) -> some(now, worker, from, to, first, end, mc, camera, eye, pixel));
            for (Poser p : posers) p.serve();
            todo = new ArrayList<>(again);
            again.clear();
        }
        PoseStack poses = new PoseStack();
        for (Track t : alone) pose(t, 0, true, true, camera, poses, pixel, eye);
        alone.clear();
        if (tick % 50 == 0) {
            Shapes.clean();
            for (Poser p : posers) p.clean();
        }
    }
    private static void block(BlockEntity b, Vec3 eye) {
        if (b.isRemoved() || eye != null && b.getBlockPos().distToCenterSqr(eye) > 256.0 * 256) return;
        Track t = BLOCKS.get(b.getBlockPos().asLong());
        if (t == null || t.subject != b) {
            BLOCKS.put(b.getBlockPos().asLong(), t = track(b));
            tracks.add(t);
        }
        t.seen = tick;
    }

    private static void some(List<Track> list, int worker, int from, int to, boolean first, boolean end, Minecraft mc, CameraRenderState camera, Vec3 eye, float pixel) {
        PoseStack poses = new PoseStack();
        Camera cam = mc.gameRenderer.mainCamera();
        int seen = 0, done = 0;
        for (int i = from; i < to; i++) {
            Track t = list.get(i);
            if (first && !due(t, dispatchers[worker], cam, mc.player, camera, eye, pixel)) {
                if (t.shown) seen++;
                continue;
            }
            if (first) seen++;
            done++;
            boolean single = t.subject instanceof BlockEntity || ALONE.contains(((Entity)t.subject).getType());
            if (single) synchronized (alone) { alone.add(t); }
            else pose(t, worker, end, false, camera, poses, pixel, eye);
        }
        synchronized (tracks) {
            shown += seen;
            if (first) captured += done;
        }
    }

    /** Stelle fortschreiben; true: braucht jetzt eine neue Haltung */
    private static boolean due(Track t, EntityRenderDispatcher d, Camera cam, LocalPlayer me, CameraRenderState camera, Vec3 eye, float pixel) {
        long sign = 0;
        if (t.subject instanceof Entity e) {
            if (BROKEN.contains(e.getType()) || !visible(e, cam, me)
                || !d.shouldRender(e, EVERYWHERE, eye.x, eye.y, eye.z, 1) && !(me != null && e.hasIndirectPassenger(me))) {
                hide(t);
                return false;
            }
            if (e.tickCount == 0) {
                e.xOld = e.getX();
                e.yOld = e.getY();
                e.zOld = e.getZ();
            }
            place(t, e.level().tickRateManager().isEntityFrozen(e) ? FIXED : MOVING, e.xOld, e.yOld, e.zOld, e.getX(), e.getY(), e.getZ());
            sign = sign(e);
            if (((Tracked)e).pyridium$changed()) t.next = tick;
        } else {
            var at = ((BlockEntity)t.subject).getBlockPos();
            place(t, FIXED, at.getX(), at.getY(), at.getZ(), at.getX(), at.getY(), at.getZ());
        }
        t.shown = true;
        if (sign != t.sign) {
            t.sign = sign;
            // stand still und rührt sich jetzt: nicht erst beim nächsten Rundgang nachsehen
            if (t.rate < .1f) t.next = Math.min(t.next, t.last + span(t, .2f, camera, eye, pixel));
        }
        return !t.posed || tick - t.next >= 0;
    }
    /** Alles, was ein Wesen von einem Takt zum nächsten anders aussehen lässt und schnell zu lesen ist */
    private static long sign(Entity e) {
        long s = Float.floatToRawIntBits(e.getXRot()) * 31L + Float.floatToRawIntBits(e.getYRot());
        s = s * 31 + e.getPose().ordinal();
        if (e instanceof LivingEntity l) {
            s = s * 31 + Float.floatToRawIntBits(l.yBodyRot);
            s = s * 31 + Float.floatToRawIntBits(l.yHeadRot);
            s = s * 31 + Float.floatToRawIntBits(l.walkAnimation.position());
            s = s * 31 + Float.floatToRawIntBits(l.walkAnimation.speed());
            s = s * 31 + Float.floatToRawIntBits(l.getSwingAnimation(1));
            s = s * 31 + l.hurtTime * 64 + l.deathTime;
            s = s * 31 + l.getTicksUsingItem();
            for (EquipmentSlot slot : SLOTS) s = s * 31 + System.identityHashCode(l.getItemBySlot(slot));
        }
        return s;
    }
    private static final EquipmentSlot[] SLOTS = EquipmentSlot.values();

    /**
     * So viele Takte darf die nächste Haltung auf sich warten lassen. Zwischen zwei Haltungen geht es
     * geradeaus; der Fehler wächst mit dem Quadrat der Zeit und soll unter einem Bildpunkt bleiben.
     */
    private static int span(Track t, float rate, CameraRenderState camera, Vec3 eye, float pixel) {
        double x, y, z, wide;
        boolean inside = true;
        if (t.subject instanceof Entity e) {
            x = e.getX(); y = e.getY(); z = e.getZ();
            wide = Math.max(e.getBbWidth(), e.getBbHeight());
            inside = camera.cullFrustum.isVisible(e.getBoundingBox().inflate(1));
        } else {
            var at = ((BlockEntity)t.subject).getBlockPos();
            x = at.getX() + .5; y = at.getY() + .5; z = at.getZ() + .5;
            wide = 1;
            inside = camera.cullFrustum.isVisible(new AABB(at));
            rate = Math.max(rate, .05f); // Truhen melden nicht, dass sie aufgehen
        }
        double far = Math.max(Math.sqrt(eye.distanceToSqr(x, y, z)) - wide, .1);
        double error = far * pixel * (inside ? 1 : 6); // sonst nur in Schatten und Spiegelungen
        return rate < 1e-4f ? LONGEST : Math.clamp((long)Math.sqrt(4 * error / rate), 1, LONGEST);
    }

    private static int body(Entity e) {
        if (e instanceof net.minecraft.world.entity.player.Player || e instanceof net.minecraft.world.entity.npc.villager.AbstractVillager) return Shapes.SKIN;
        EntityType<?> t = e.getType();
        return t == EntityTypes.PIG ? Shapes.SKIN : t == EntityTypes.SLIME ? Shapes.JELLY : 0;
    }
    private static void pose(Track t, int worker, boolean end, boolean main, CameraRenderState camera, PoseStack poses, float pixel, Vec3 eye) {
        Poser poser = posers[worker];
        poser.begin();
        try {
            if (t.subject instanceof Entity e) {
                EntityRenderDispatcher d = dispatchers[worker];
                poser.body = body(e);
                d.submit(d.extractEntity(e, 1), camera, 0, 0, 0, poses, poser);
            } else {
                var d = Minecraft.getInstance().getBlockEntityRenderDispatcher();
                var state = d.tryExtractRenderState((BlockEntity)t.subject, 1, null, false);
                if (state == null) state = d.tryExtractRenderState((BlockEntity)t.subject, 1, null, true); // Leuchtfeuer und andere Weitsichtige
                if (state != null) d.submit(state, poses, poser, camera);
            }
        } catch (Throwable x) {
            while (!poses.isEmpty()) poses.popPose();
            if (!(t.subject instanceof Entity e)) throw x;
            if ((main ? BROKEN : ALONE).add(e.getType())) LOG.warn("Pyridium: {} {}", e.getType(), main ? "lässt sich nicht zeigen" : "geht nur auf dem Hauptfaden", x);
            if (main) hide(t); else poser.alone = true;
        }
        if (poser.alone) {
            synchronized (alone) { alone.add(t); }
            return;
        }
        if (poser.incomplete) {
            if (!end) {
                synchronized (again) { again.add(t); }
                return;
            }
            t.next = tick + 1; // bis dahin die alte Haltung, falls es eine gibt
            if (t.posed) return;
        }
        int since = Math.max(tick - t.last, 1);
        boolean known = t.posed;
        int span = known ? span(t, t.rate, camera, eye, pixel) : 1;
        // langsam länger werden: was eben noch lief, läuft oft weiter
        span = Math.min(span, 2 * since);
        float change = poser.end(t.slot, tick, span);
        if (change < 0) throw new IllegalStateException("Haltung: kein Speicher");
        t.rate = known ? change / since : 0;
        if (known && change > 1e-4f) span = Math.min(span, span(t, t.rate, camera, eye, pixel));
        t.last = tick;
        // die Ruhigen auf die Takte verteilen
        if (!poser.incomplete) t.next = tick + (span == LONGEST ? LONGEST - t.slot % 4 : span);
        t.posed = true;
    }

    /** Jeder Faden hat eigene Modelle: eine Haltung entsteht, indem ein Modell sie einnimmt */
    private static void dispatchers(Minecraft mc) {
        EntityRenderDispatcher main = mc.getEntityRenderDispatcher();
        var a = (EntityRenderDispatcherAccessor)main;
        if (built != a.pyridium$renderers()) {
            built = a.pyridium$renderers();
            ALONE.clear();
            BROKEN.clear();
            for (EntityType<?> t : List.of(EntityTypes.ITEM_FRAME, EntityTypes.GLOW_ITEM_FRAME, EntityTypes.TEXT_DISPLAY, EntityTypes.PLAYER, EntityTypes.MANNEQUIN)) ALONE.add(t);
            dispatchers[0] = main;
            for (int i = 1; i < dispatchers.length; i++) dispatchers[i] = null;
            for (Poser p : posers) p.reset();
            // Alle Modelle für jeden Faden: zusammen 300 ms, so lange darf kein Bild warten
            Object mine = built;
            var beside = new Thread(() -> {
                var made = new EntityRenderDispatcher[dispatchers.length];
                try {
                    for (int i = 1; i < made.length; i++) made[i] = copy(mc, main);
                } catch (Throwable x) { // manche Mod verlangt dafür den Hauptfaden
                    LOG.warn("Pyridium: Wesen lassen sich nicht nebenher vorbereiten", x);
                    made = null;
                }
                ready = new Ready(mine, made);
            }, "Pyridium-Modelle");
            beside.setDaemon(true);
            beside.start();
        }
        Ready r = ready;
        if (r != null && r.of == built && dispatchers[dispatchers.length - 1] == null) {
            if (r.made != null) System.arraycopy(r.made, 1, dispatchers, 1, dispatchers.length - 1);
            else for (int i = 1; i < dispatchers.length; i++) if (dispatchers[i] == null) { // dann je Takt einer
                dispatchers[i] = copy(mc, main);
                break;
            }
            if (dispatchers[dispatchers.length - 1] != null) ready = null;
        }
        Camera camera = mc.gameRenderer.mainCamera();
        for (var d : dispatchers) if (d != null) d.prepare(camera, mc.crosshairPickEntity);
    }
    private record Ready(Object of, EntityRenderDispatcher[] made) {}
    private static volatile Ready ready;
    private static EntityRenderDispatcher copy(Minecraft mc, EntityRenderDispatcher main) {
        var a = (EntityRenderDispatcherAccessor)main;
        var d = new EntityRenderDispatcher(main.textureManager, a.pyridium$blocks(), a.pyridium$items(), a.pyridium$maps(), a.pyridium$atlas(),
            a.pyridium$font(), main.options, a.pyridium$models(), a.pyridium$equipment(), a.pyridium$skins(), a.pyridium$palettes());
        d.onResourceManagerReload(mc.getResourceManager());
        return d;
    }

    /**
     * Die Hand hat ein eigenes Sichtfeld und wird zum Auge hin verkleinert: Im Bild ändert das
     * nichts, aber sie bleibt innerhalb des Spielers und steckt nie in einer Wand.
     */
    private static final float HAND_SIZE = .35f;
    private static void hand(Minecraft mc, PlayerRenderState player, CameraRenderState camera, Poser poser) {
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
        poser.direct = true;
        poser.body = Shapes.SKIN;
        mc.gameRenderer.firstPersonHandsAndItemsRenderer.submitHandsWithItems(camera.cameraEntityPartialTicks, poses, poser,
            player, player.firstPersonHandsAndItems);
        poser.direct = false;
    }
}
