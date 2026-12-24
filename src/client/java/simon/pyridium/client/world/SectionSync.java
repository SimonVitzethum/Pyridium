package simon.pyridium.client.world;

import it.unimi.dsi.fastutil.longs.LongLinkedOpenHashSet;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.ConcurrentMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import net.minecraft.client.Minecraft;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.core.SectionPos;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.chunk.LevelChunk;
import net.minecraft.world.level.chunk.LevelChunkSection;
import net.minecraft.world.level.chunk.PalettedContainer;
import org.lwjgl.system.MemoryUtil;
import simon.pyridium.client.gpu.WorldNative;

/** Hält das Feld mit den geladenen Chunks gleich: neue Chunks, geänderte Blöcke, entladene Chunks. */
public final class SectionSync {
	private static final LongLinkedOpenHashSet DIRTY = new LongLinkedOpenHashSet();
	private static final ConcurrentMap<Long, LevelChunk> LOADED = new ConcurrentHashMap<>();
	private static final ConcurrentLinkedQueue<Long> GONE = new ConcurrentLinkedQueue<>();
	/** Boden des Felds in Abschnitten */
	private static final int FLOOR = -4;

	/** Kopie eines Abschnitts für den Nebenfaden */
	private record Job(int epoch, long pos, PalettedContainer<BlockState> states) {
	}

	/** data != 0: 4096 Zustände (der Empfänger gibt frei), sonst alles `one` */
	private record Result(int epoch, long pos, long data, int one) {
	}

	private static final ConcurrentLinkedQueue<Result> DONE = new ConcurrentLinkedQueue<>();
	/** Einer, damit die Reihenfolge bleibt */
	private static final ExecutorService WORKER = Executors.newSingleThreadExecutor(r -> {
		Thread t = new Thread(r, "Pyridium Abschnitte");
		t.setDaemon(true);
		return t;
	});
	private static volatile int epoch;

	private SectionSync() {
	}

	public static Iterable<LevelChunk> loadedChunks() {
		return LOADED.values();
	}

	/** Neue Welt */
	public static void reset() {
		LOADED.clear();
		GONE.clear();
		synchronized (DIRTY) {
			DIRTY.clear();
		}
		epoch++;
	}

	/** Alles noch einmal übergeben, nach neuen Ressourcen */
	static void again(ClientLevel level) {
		epoch++;
		for (LevelChunk chunk : LOADED.values()) markAll(level, chunk);
	}

	public static void markDirty(int sx, int sy, int sz) {
		synchronized (DIRTY) {
			DIRTY.add(SectionPos.asLong(sx, sy, sz));
		}
	}

	private static void markAll(ClientLevel level, LevelChunk chunk) {
		// von oben nach unten: was ein Spieler sieht, zuerst; die Wasseroberfläche kennt dann schon, was darüber liegt
		for (int sy = level.getMaxSectionY(); sy >= level.getMinSectionY(); sy--) markDirty(chunk.getPos().x(), sy, chunk.getPos().z());
	}

	public static void chunkLoaded(ClientLevel level, LevelChunk chunk) {
		LOADED.put(ChunkPos.pack(chunk.getPos().x(), chunk.getPos().z()), chunk);
		markAll(level, chunk);
	}

	public static void chunkUnloaded(ClientLevel level, LevelChunk chunk) {
		long at = ChunkPos.pack(chunk.getPos().x(), chunk.getPos().z());
		ChunkStore.unloaded(level, chunk);
		if (LOADED.remove(at, chunk)) GONE.add(at);
	}

	/** Render-Thread, vor dem Bild: Abschnitte kopieren, Fertiges übergeben. Höchstens `nanos` */
	static void tick(long nanos) {
		ClientLevel level = Minecraft.getInstance().level;
		if (level == null) return;
		long start = System.nanoTime();
		int now = epoch;
		for (Long at; (at = GONE.poll()) != null; ) if (!LOADED.containsKey(at)) WorldNative.leave(ChunkPos.getX(at), ChunkPos.getZ(at));
		Result r;
		while (System.nanoTime() - start < nanos && (r = DONE.poll()) != null) {
			int x = SectionPos.x(r.pos), y = SectionPos.y(r.pos), z = SectionPos.z(r.pos);
			if (r.epoch == now && LOADED.containsKey(ChunkPos.pack(x, z))) WorldNative.section(x, y - FLOOR, z, r.data, r.one);
			if (r.data != 0) MemoryUtil.nmemFree(r.data);
		}
		while (System.nanoTime() - start < nanos) {
			long p;
			synchronized (DIRTY) {
				if (DIRTY.isEmpty()) break;
				p = DIRTY.removeFirstLong();
			}
			int x = SectionPos.x(p), y = SectionPos.y(p), z = SectionPos.z(p);
			LevelChunk chunk = LOADED.get(ChunkPos.pack(x, z));
			if (chunk == null) continue;
			LevelChunkSection[] sections = chunk.getSections();
			int i = y - level.getMinSectionY();
			if (i < 0 || i >= sections.length || sections[i].hasOnlyAir()) {
				WORKER.execute(() -> DONE.add(new Result(now, p, 0L, 0)));
				continue;
			}
			Job j = new Job(now, p, sections[i].getStates().copy());
			WORKER.execute(() -> DONE.add(encode(j)));
		}
	}

	private static Result encode(Job j) {
		int[] single = {0, 0};
		j.states.forEachInPalette(s -> {
			single[0]++;
			single[1] = Block.getId(s);
		});
		if (single[0] == 1) return new Result(j.epoch, j.pos, 0L, single[1]);
		long data = MemoryUtil.nmemAlloc(8192);
		BlockState last = null;
		short id = 0;
		long at = data;
		for (int y = 0; y < 16; y++) for (int z = 0; z < 16; z++) for (int x = 0; x < 16; x++, at += 2) {
			BlockState s = j.states.get(x, y, z);
			if (s != last) {
				last = s;
				id = (short)Block.getId(s);
			}
			MemoryUtil.memPutShort(at, id);
		}
		return new Result(j.epoch, j.pos, data, 0);
	}
}
