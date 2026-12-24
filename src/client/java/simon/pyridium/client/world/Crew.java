package simon.pyridium.client.world;

import java.util.concurrent.atomic.AtomicInteger;
import net.minecraft.util.RandomSource;

/** Fäden, die bereitstehen. Der Rufer arbeitet als Nummer 0 mit und kehrt zurück, wenn alles fertig ist. */
final class Crew {
    /** Die Hälfte der Kerne bleibt Spiel, Treiber und Server */
    static final int SIZE = Math.clamp(Runtime.getRuntime().availableProcessors() / 2, 1, 10);
    interface Work { void some(int worker, int from, int to); }
    static final class Worker extends Thread {
        final int number;
        /** Der Zufall der Welt gehört dem Hauptfaden */
        final RandomSource random = RandomSource.create();
        Worker(int number) {
            super("Pyridium-Wesen-" + number);
            this.number = number;
            setDaemon(true);
        }
        @Override public void run() { serve(this); }
    }

    private static final Object LOCK = new Object();
    private static final AtomicInteger next = new AtomicInteger();
    private static boolean started;
    private static Work work;
    private static int count, grain, turn, busy;
    private static volatile Throwable failure;

    private Crew() {}

    static void run(int count, int grain, Work work) {
        if (count <= grain || SIZE == 1) {
            if (count > 0) work.some(0, 0, count);
            return;
        }
        synchronized (LOCK) {
            if (!started) {
                started = true;
                for (int i = 1; i < SIZE; i++) new Worker(i).start();
            }
            Crew.work = work;
            Crew.count = count;
            Crew.grain = grain;
            failure = null;
            next.set(0);
            turn++;
            LOCK.notifyAll();
        }
        try {
            share(work, 0, count, grain);
        } finally {
            boolean interrupted = false;
            synchronized (LOCK) {
                Crew.work = null; // wer jetzt erst aufwacht, findet nichts mehr
                while (busy != 0) try { LOCK.wait(); } catch (InterruptedException e) { interrupted = true; }
            }
            if (interrupted) Thread.currentThread().interrupt();
        }
        if (failure != null) throw new IllegalStateException("Faden für Wesen", failure);
    }

    private static void share(Work work, int worker, int count, int grain) {
        for (int from; (from = next.getAndAdd(grain)) < count; ) work.some(worker, from, Math.min(from + grain, count));
    }

    private static void serve(Worker me) {
        int seen = 0;
        while (true) {
            Work mine;
            int n, g;
            synchronized (LOCK) {
                while (work == null || turn == seen) try { LOCK.wait(); } catch (InterruptedException e) { return; }
                seen = turn;
                mine = work;
                n = count;
                g = grain;
                busy++;
            }
            try {
                share(mine, me.number, n, g);
            } catch (Throwable t) {
                failure = t;
            } finally {
                synchronized (LOCK) { if (--busy == 0) LOCK.notifyAll(); }
            }
        }
    }
}
