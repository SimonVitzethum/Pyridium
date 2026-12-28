package simon.pyridgen;

import java.io.IOException;
import java.io.InputStream;
import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.SymbolLookup;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Locale;

/** libpyridgen (native/dienst.zig). Alle Aufrufe sind von jedem Faden aus erlaubt. */
public final class Zig {
	private static final ValueLayout.OfInt I = ValueLayout.JAVA_INT;
	private static final ValueLayout.OfLong L = ValueLayout.JAVA_LONG;
	private static final SymbolLookup LIB = SymbolLookup.libraryLookup(locate(), Arena.global());
	private static final MethodHandle ERROR = fn("pg_error", FunctionDescriptor.of(ValueLayout.ADDRESS)),
		OPEN = fn("pg_open", FunctionDescriptor.of(L, ValueLayout.ADDRESS, ValueLayout.ADDRESS, L, I, I, I, L)),
		CLOSE = fn("pg_close", FunctionDescriptor.ofVoid(L)),
		WANT = fn("pg_want", FunctionDescriptor.ofVoid(L, I, I)),
		NEXT = fn("pg_next", FunctionDescriptor.of(I, L, ValueLayout.ADDRESS)),
		TAKE = fn("pg_take", FunctionDescriptor.of(L, L, I, I, ValueLayout.ADDRESS)),
		DROP = fn("pg_drop", FunctionDescriptor.ofVoid(L, L)),
		START = fn("pg_start", FunctionDescriptor.of(I, L, ValueLayout.ADDRESS, I, I, ValueLayout.ADDRESS));
	/** Seitenlänge einer Kachel in Chunks: so viel wird auf einmal fertig */
	static final int TILE = 8;

	private Zig() {
	}

	private static MethodHandle fn(String name, FunctionDescriptor d) {
		return Linker.nativeLinker().downcallHandle(LIB.find(name).orElseThrow(), d);
	}

	private static Path locate() {
		boolean windows = System.getProperty("os.name").toLowerCase(Locale.ROOT).startsWith("windows");
		String file = windows ? "pyridgen.dll" : "libpyridgen.so";
		String own = System.getProperty("pyridgen.nativeDir");
		if (own != null) return Path.of(own, file);
		try (InputStream in = Zig.class.getResourceAsStream("/natives/" + (windows ? "windows" : "linux") + "-x86_64/" + file)) {
			if (in == null) throw new IllegalStateException("Pyridgen: " + file + " fehlt im Jar");
			Path dir = Files.createTempDirectory("pyridgen"), to = dir.resolve(file);
			Files.copy(in, to);
			to.toFile().deleteOnExit();
			dir.toFile().deleteOnExit();
			return to;
		} catch (IOException e) {
			throw new IllegalStateException("Pyridgen: " + file + " ließ sich nicht auspacken", e);
		}
	}

	private static RuntimeException wrong(Throwable e) {
		return e instanceof RuntimeException r ? r : new IllegalStateException(e);
	}

	/** Adresse von pg_blocks für andere native Bibliotheken */
	static long blocks() {
		return LIB.find("pg_blocks").orElseThrow().address();
	}

	/** Adresse von pg_land */
	static long land() {
		return LIB.find("pg_land").orElseThrow().address();
	}

	static long open(Path own, Path all, long seed, boolean structures, int sections, int threads, long bytes) {
		try (Arena a = Arena.ofConfined()) {
			long h = (long)OPEN.invokeExact(a.allocateFrom(own.toString()), a.allocateFrom(all.toString()), seed, (structures ? 1 : 0) | (Boolean.getBoolean("pyridgen.exact") ? 2 : 0), sections, threads, bytes);
			if (h == 0) throw new IllegalStateException(((MemorySegment)ERROR.invokeExact()).reinterpret(256).getString(0));
			return h;
		} catch (Throwable e) {
			throw wrong(e);
		}
	}

	static void close(long h) {
		try {
			CLOSE.invokeExact(h);
		} catch (Throwable e) {
			throw wrong(e);
		}
	}

	static void want(long h, int tx, int tz) {
		try {
			WANT.invokeExact(h, tx, tz);
		} catch (Throwable e) {
			throw wrong(e);
		}
	}

	/** wartet auf die nächste fertige Kachel (x, z in `out`); false beim Schließen */
	static boolean next(long h, MemorySegment out) {
		try {
			return (int)NEXT.invokeExact(h, out) != 0;
		} catch (Throwable e) {
			throw wrong(e);
		}
	}

	/** fertig verpackter Chunk, einmal; null, wenn er nicht (mehr) da ist */
	static byte[] take(long h, int cx, int cz) {
		try (Arena a = Arena.ofConfined()) {
			MemorySegment n = a.allocate(L);
			long p = (long)TAKE.invokeExact(h, cx, cz, n);
			if (p == 0) return null;
			long len = n.get(L, 0);
			byte[] b = MemorySegment.ofAddress(p).reinterpret(len).toArray(ValueLayout.JAVA_BYTE);
			DROP.invokeExact(p, len);
			return b;
		} catch (Throwable e) {
			throw wrong(e);
		}
	}

	/** Fassung und Höhen (je Teil) eines aufgenommenen Bauwerks an dieser Stelle; null: dort steht keines */
	static int[] start(long h, String name, int cx, int cz) {
		try (Arena a = Arena.ofConfined()) {
			MemorySegment o = a.allocate(I, 16);
			if ((int)START.invokeExact(h, a.allocateFrom(name), cx, cz, o) == 0) return null;
			return o.toArray(I);
		} catch (Throwable e) {
			throw wrong(e);
		}
	}
}
