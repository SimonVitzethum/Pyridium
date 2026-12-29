package simon.pyridium.client.gpu;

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
import java.nio.file.StandardCopyOption;

/**
 * FFM-Anbindung an libpyridium.so / pyridium.dll (native/gui). Zeiger werden als
 * long übergeben (x86-64: gleiche Aufrufkonvention wie Adressen).
 */
public final class Native {
	private static final ValueLayout.OfLong L = ValueLayout.JAVA_LONG;
	private static final ValueLayout.OfInt I = ValueLayout.JAVA_INT;
	/** true auf Windows (pyridium.dll statt libpyridium.so, GDI- statt Wayland-Ausgabe). */
	public static final boolean WINDOWS = System.getProperty("os.name", "").toLowerCase(java.util.Locale.ROOT).contains("win");

    private static SymbolLookup lib;
	private static final Linker LINKER = Linker.nativeLinker();

	private static MethodHandle hInit, hError, hAlloc, hFree, hUpload, hUpload2d, hDownload2d, hCopy, hCopy2d, hSync, hFill,
		hComposite, hPresentInit, hPresent, hPresentWindow, hMemInfo, hDeviceName, hWorldImage, hStream, hMark, hGuiTime, hEvRecord, hEvWait, hEvFree;

	private Native() {
	}

	public static synchronized void load() {
		if (lib != null) {
			return;
		}
		Path path = locate("pyridium");
		lib = SymbolLookup.libraryLookup(path, Arena.global());
        hInit = fn("pyd_init", FunctionDescriptor.of(I));
		hError = fn("pyd_error", FunctionDescriptor.of(ValueLayout.ADDRESS));
		hAlloc = fn("pyd_alloc", FunctionDescriptor.of(L, L));
		hFree = fn("pyd_free", FunctionDescriptor.ofVoid(L));
		hUpload = fn("pyd_upload", FunctionDescriptor.of(I, L, L, L));
		hUpload2d = fn("pyd_upload2d", FunctionDescriptor.of(I, L, L, L, L, L, L));
		hDownload2d = fn("pyd_download2d", FunctionDescriptor.of(I, L, L, L, L, L, L));
		hCopy = fn("pyd_copy", FunctionDescriptor.of(I, L, L, L));
		hCopy2d = fn("pyd_copy2d", FunctionDescriptor.of(I, L, L, L, L, L, L));
		hSync = fn("pyd_sync", FunctionDescriptor.of(I));
		hFill = fn("pyd_fill", FunctionDescriptor.of(I, L, I, I, I, I, I, I, L));
		hComposite = fn("pyd_composite", FunctionDescriptor.of(I, L, I, I, L, I, L, I, L, L, I));
		hPresentInit = fn("pyd_present_init", FunctionDescriptor.of(I, L, L));
		hPresent = fn("pyd_present", FunctionDescriptor.of(I, L, I, I, I, I, I));
		hPresentWindow = fn("pyd_present_window", FunctionDescriptor.of(I, L, L, I, I, I, I, I));
		hGuiTime = fn("pyd_gui_time", FunctionDescriptor.ofVoid(L));
		hMark = fn("pyd_mark", FunctionDescriptor.ofVoid());
		hStream = fn("pyd_stream", FunctionDescriptor.of(L));
		hWorldImage = fn("pyd_world_image", FunctionDescriptor.of(I, L, L, I, I));
		hEvRecord = fn("pyd_event_record", FunctionDescriptor.of(L));
		hEvWait = fn("pyd_event_wait", FunctionDescriptor.of(I, L, I));
		hEvFree = fn("pyd_event_free", FunctionDescriptor.ofVoid(L));
		hMemInfo = fn("pyd_mem_info", FunctionDescriptor.ofVoid(L, L));
		hDeviceName = fn("pyd_device_name", FunctionDescriptor.of(I, L, I));
	}

    private static MethodHandle fn(String name, FunctionDescriptor d) {
		MemorySegment s = lib.find(name).orElseThrow(() -> new IllegalStateException("libpyridium: " + name + " fehlt"));
		// CUDA calls can block, and worldFrame can call the Java LOD generator
		// on this thread. Critical downcalls forbid upcalls and caused a fatal
		// JVM thread-state assertion in the synchronous headless test path.
		return LINKER.downcallHandle(s, d);
    }

	/** Entwicklung: -Dpyridium.nativeDir; sonst aus dem Jar entpacken. OS-Weiche: .dll / windows-x86_64. */
	static Path locate(String name) {
		String file = WINDOWS ? name + ".dll" : "lib" + name + ".so";
		String jarPath = (WINDOWS ? "/natives/windows-x86_64/" : "/natives/linux-x86_64/") + file;
		String dir = System.getProperty("pyridium.nativeDir");
		if (dir != null) {
			Path p = Path.of(dir, file);
			if (Files.isRegularFile(p)) {
				return p;
			}
			Path alt = Path.of(dir, "bin", file);
			if (Files.isRegularFile(alt)) {
				return alt;
			}
		}
		try (InputStream in = Native.class.getResourceAsStream(jarPath)) {
			if (in == null) {
				throw new IllegalStateException(file + " weder in pyridium.nativeDir noch im Jar (" + jarPath + ")");
			}
			Path tmp = Files.createTempFile("lib" + name, WINDOWS ? ".dll" : ".so");
			Files.copy(in, tmp, StandardCopyOption.REPLACE_EXISTING);
			tmp.toFile().deleteOnExit();
			return tmp;
		} catch (IOException e) {
			throw new IllegalStateException(file + " nicht entpackbar", e);
		}
	}

	private static RuntimeException wrap(Throwable t) {
		return t instanceof RuntimeException r ? r : new RuntimeException(t);
	}

	public static String error() {
		try {
			MemorySegment s = (MemorySegment)hError.invokeExact();
			return s.reinterpret(4096).getString(0);
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	private static void check(int r, String what) {
		if (r != 0) {
			throw new IllegalStateException("Pyridium " + what + ": " + error());
		}
	}

	public static void init() {
		try {
			check((int)hInit.invokeExact(), "init");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static long alloc(long bytes) {
		try {
			long p = (long)hAlloc.invokeExact(bytes);
			if (p == 0L) {
				throw new IllegalStateException("Pyridium: kein Grafikspeicher fuer " + bytes + " Bytes: " + error());
			}
			return p;
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void free(long p) {
		try {
			hFree.invokeExact(p);
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void upload(long dst, long src, long n) {
		try {
			check((int)hUpload.invokeExact(dst, src, n), "upload");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void upload2d(long dst, long dpitch, long src, long spitch, long wbytes, long rows) {
		try {
			check((int)hUpload2d.invokeExact(dst, dpitch, src, spitch, wbytes, rows), "upload2d");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	/** Gleich kommt das Bild der Welt: spätere Rücklesungen warten nicht mehr auf Früheres */
	public static void mark() {
		try {
			hMark.invokeExact();
		} catch (Throwable t) {
			throw new IllegalStateException(t);
		}
	}

	public static void download2d(long dst, long dpitch, long src, long spitch, long wbytes, long rows) {
		try {
			check((int)hDownload2d.invokeExact(dst, dpitch, src, spitch, wbytes, rows), "download2d");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void copy(long dst, long src, long n) {
		try {
			check((int)hCopy.invokeExact(dst, src, n), "copy");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void copy2d(long dst, long dpitch, long src, long spitch, long wbytes, long rows) {
		try {
			check((int)hCopy2d.invokeExact(dst, dpitch, src, spitch, wbytes, rows), "copy2d");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void sync() {
		try {
			check((int)hSync.invokeExact(), "sync");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void fill(long dst, int w, int bpp, int x0, int y0, int rw, int rh, long value4) {
		try {
			check((int)hFill.invokeExact(dst, w, bpp, x0, y0, rw, rh, value4), "fill");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	/** Pyrits Bild (BGRA, oben zuerst) in ein Ziel des Spiels (RGBA, unten zuerst) */
	/** Zwei float: ms auf der Karte für GUI und Ausgabe, Zeichenaufrufe */
	public static void guiTime(long out) {
		try {
			hGuiTime.invokeExact(out);
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	/** Der CUDA-Strom, in dem GUI und Ausgabe laufen */
	public static long stream() {
		try {
			return (long)hStream.invokeExact();
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void worldImage(long src, long dst, int w, int h) {
		try {
			check((int)hWorldImage.invokeExact(src, dst, w, h), "Weltbild");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void composite(long target, int tw, int th, long sprites, int count, long texs, int ntex, long region, long depth, int depthStep) {
		try {
			check((int)hComposite.invokeExact(target, tw, th, sprites, count, texs, ntex, region, depth, depthStep), "composite");
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static int presentInit(long display, long surface) {
		try {
			return (int)hPresentInit.invokeExact(display, surface);
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static int present(long src, int sw, int sh, int dw, int dh, boolean vsync) {
		try {
			return (int)hPresent.invokeExact(src, sw, sh, dw, dh, vsync ? 1 : 0);
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	/** Windows: wie present, in das Fenster mit diesem HWND */
	public static int presentWindow(long window, long src, int sw, int sh, int dw, int dh, boolean vsync) {
		try {
			return (int)hPresentWindow.invokeExact(window, src, sw, sh, dw, dh, vsync ? 1 : 0);
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	/** Ereignis am Ende der eingereihten Arbeit (0 = Fehler) */
	public static long eventRecord() {
		try {
			return (long)hEvRecord.invokeExact();
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	/** true = fertig; block = false nur nachsehen */
	public static boolean eventWait(long ev, boolean block) {
		try {
			return (int)hEvWait.invokeExact(ev, block ? 1 : 0) != 0;
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static void eventFree(long ev) {
		try {
			hEvFree.invokeExact(ev);
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static long[] memInfo() {
		try (Arena a = Arena.ofConfined()) {
			MemorySegment f = a.allocate(8), tt = a.allocate(8);
			hMemInfo.invokeExact(f.address(), tt.address());
			return new long[]{f.get(L, 0), tt.get(L, 0)};
		} catch (Throwable t) {
			throw wrap(t);
		}
	}

	public static String deviceName() {
		try (Arena a = Arena.ofConfined()) {
			MemorySegment b = a.allocate(256);
			int r = (int)hDeviceName.invokeExact(b.address(), 256);
			return r == 0 ? b.getString(0) : "CUDA";
		} catch (Throwable t) {
			throw wrap(t);
		}
	}
}
