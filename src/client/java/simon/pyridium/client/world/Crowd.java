package simon.pyridium.client.world;

import com.mojang.logging.LogUtils;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.util.RandomSource;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.EntityType;
import net.minecraft.world.entity.ExperienceOrb;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.boss.enderdragon.EnderDragon;
import net.minecraft.world.entity.item.ItemEntity;
import net.minecraft.world.entity.item.PrimedTnt;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.level.entity.EntityTickList;
import org.slf4j.Logger;

/**
 * Der Takt der Wesen auf mehreren Fäden. Jedes rechnet unverändert, was das Spiel vorsieht; was
 * über das Wesen hinausgeht (Geräusche, Partikel, Wechsel des Abschnitts), wartet auf den Hauptfaden.
 * Wesen anderer Mods, Reiter und Spieler bleiben ganz bei ihm.
 */
public final class Crowd {
    private static final Logger LOG = LogUtils.getLogger();
    private static final int ENOUGH = Integer.getInteger("pyridium.parallelEntities", 400);
    private static final Set<EntityType<?>> ALONE = ConcurrentHashMap.newKeySet();
    private static final ClassValue<Boolean> SAFE = new ClassValue<>() {
        @Override protected Boolean computeValue(Class<?> c) {
            return c.getName().startsWith("net.minecraft.") && !Player.class.isAssignableFrom(c) && !EnderDragon.class.isAssignableFrom(c)
                && (LivingEntity.class.isAssignableFrom(c) || c == ItemEntity.class || c == ExperienceOrb.class || c == PrimedTnt.class);
        }
    };
    @SuppressWarnings("unchecked")
    private static final List<Runnable>[] LATER = new List[Crew.SIZE];
    static { for (int i = 0; i < LATER.length; i++) LATER[i] = new ArrayList<>(); }
    private static final List<Entity> many = new ArrayList<>(), few = new ArrayList<>();
    private static volatile boolean running;
    /** So oft hat die Welt ihre Wesen bewegt */
    static int ticks;
    /** Zuletzt: so viele auf mehreren Fäden, Zeiten für sie, das Aufgeschobene und den Rest */
    static int shared;
    static final float[] took = new float[4];

    private Crowd() {}

    public static void ticked() { ticks++; }

    /** Auf einem Nebenfaden: was die ganze Welt betrifft, gehört in `later` */
    public static boolean aside() { return Thread.currentThread() instanceof Crew.Worker; }
    /** Gerade lesen andere Fäden die Listen der Welt: sie dürfen sich nicht ändern */
    public static boolean running() { return running; }
    public static void later(Runnable r) {
        LATER[Thread.currentThread() instanceof Crew.Worker w ? w.number : 0].add(r);
    }
    public static RandomSource random() {
        return Thread.currentThread() instanceof Crew.Worker w ? w.random : null;
    }

    /** false: zu wenige, das Spiel soll es wie immer machen */
    public static boolean tick(ClientLevel level, EntityTickList list) {
        long t0 = System.nanoTime();
        many.clear();
        few.clear();
        var rate = level.tickRateManager();
        list.forEach(e -> {
            if (e.isRemoved() || e.isPassenger() || rate.isEntityFrozen(e)) return;
            (SAFE.get(e.getClass()) && !e.isVehicle() && !ALONE.contains(e.getType()) ? many : few).add(e);
        });
        if (many.size() < ENOUGH) return false;
        long t1 = System.nanoTime();
        running = true;
        try {
            Crew.run(many.size(), 32, (worker, from, to) -> {
                for (int i = from; i < to; i++) {
                    Entity e = many.get(i);
                    try {
                        level.tickNonPassenger(e);
                    } catch (Throwable t) {
                        if (ALONE.add(e.getType())) LOG.warn("Pyridium: {} läuft ab jetzt auf dem Hauptfaden", e.getType(), t);
                    }
                }
            });
        } finally {
            running = false;
        }
        long t2 = System.nanoTime();
        for (List<Runnable> later : LATER) {
            for (Runnable r : later) r.run();
            later.clear();
        }
        long t3 = System.nanoTime();
        for (Entity e : few) if (!e.isRemoved() && !e.isPassenger()) level.guardEntityTick(level::tickNonPassenger, e);
        shared = many.size();
        took[0] = (t1 - t0) / 1e6f;
        took[1] = (t2 - t1) / 1e6f;
        took[2] = (t3 - t2) / 1e6f;
        took[3] = (System.nanoTime() - t3) / 1e6f;
        many.clear();
        few.clear();
        return true;
    }
}
