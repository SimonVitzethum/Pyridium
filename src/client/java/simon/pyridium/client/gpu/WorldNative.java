package simon.pyridium.client.gpu;

import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.SymbolLookup;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.lang.invoke.MethodHandles;
import java.nio.charset.StandardCharsets;

/**
 * libpyridium_world (native/world): Pyrit und das Feld der Welt. Alle Aufrufe vom Render-Thread;
 * Zeiger als long. Aufbau der Strukturen: native/world/world.zig.
 */
public final class WorldNative {
	private static final ValueLayout.OfInt I = ValueLayout.JAVA_INT;
	private static final ValueLayout.OfLong L = ValueLayout.JAVA_LONG;
	private static SymbolLookup lib;
	private static MethodHandle error, paint, around, land, prepare, create, destroy, resize, scale, reach, source, haze, order, enter, section, leave, frame, aside, image, stats, mesh, freeMesh, crowdRoom, dropCrowd, clearCrowd, pose, showCrowd, particles, sprite, pictureBytes, press, offerPicture, takePicture, showPicture;

	private WorldNative() {
	}

	private static void load() {
		if (lib != null) return;
		lib = SymbolLookup.libraryLookup(Native.locate("pyridium_world"), Arena.global());
		error = fn("pmc_error", FunctionDescriptor.of(ValueLayout.ADDRESS));
		create = fn("pmc_create", FunctionDescriptor.of(I, I, I, L));
		destroy = fn("pmc_destroy", FunctionDescriptor.ofVoid());
		resize = fn("pmc_resize", FunctionDescriptor.of(I, I, I));
		source = fn("pmc_source", FunctionDescriptor.of(I, L, L, L, L, I));
		haze = fn("pmc_haze", FunctionDescriptor.of(I, ValueLayout.JAVA_FLOAT, ValueLayout.JAVA_FLOAT, ValueLayout.JAVA_FLOAT));
		scale = fn("pmc_scale", FunctionDescriptor.of(I, ValueLayout.JAVA_FLOAT));
		reach = fn("pmc_reach", FunctionDescriptor.of(I, I));
		order = fn("pmc_order", FunctionDescriptor.of(I, L));
		enter = fn("pmc_enter", FunctionDescriptor.of(I, L, L, L, L, I, L));
		section = fn("pmc_section", FunctionDescriptor.of(I, I, I, I, L, I));
		prepare = fn("pmc_prepare", FunctionDescriptor.of(I, L, L));
		paint = fn("pmc_paint", FunctionDescriptor.ofVoid(I, I, L, L, L, L));
		land = fn("pmc_land", FunctionDescriptor.of(I, I, I, I));
		around = fn("pmc_around", FunctionDescriptor.of(L, I));
		leave = fn("pmc_leave", FunctionDescriptor.of(I, I, I));
		frame = fn("pmc_frame", FunctionDescriptor.of(I, L));
		aside = fn("pmc_aside", FunctionDescriptor.of(I));
		image = fn("pmc_image", FunctionDescriptor.of(L));
		stats = fn("pmc_stats", FunctionDescriptor.ofVoid(L));
		mesh = fn("pmc_mesh", FunctionDescriptor.of(I, L, I));
		freeMesh = fn("pmc_free_mesh", FunctionDescriptor.of(I, I));
		crowdRoom = fn("pmc_crowd_room", FunctionDescriptor.of(L, I));
		dropCrowd = fn("pmc_crowd_drop", FunctionDescriptor.of(I, I));
		clearCrowd = fn("pmc_crowd_clear", FunctionDescriptor.ofVoid());
		pose = fn("pmc_crowd_pose", FunctionDescriptor.of(ValueLayout.JAVA_FLOAT, I, I, I, L, I));
		showCrowd = fn("pmc_crowd_show", FunctionDescriptor.of(I, I, ValueLayout.JAVA_FLOAT));
		particles = fn("pmc_particles", FunctionDescriptor.of(I, L, I, L));
		pictureBytes = fn("pmc_picture_bytes", FunctionDescriptor.of(L, I));
		press = fn("pmc_press", FunctionDescriptor.of(I, I, L, L, L));
		offerPicture = fn("pmc_offer_picture", FunctionDescriptor.of(I, L, L));
		takePicture = fn("pmc_take_picture", FunctionDescriptor.of(I, I));
		showPicture = fn("pmc_show_picture", FunctionDescriptor.of(I, I, I));
		sprite = fn("pmc_sprite", FunctionDescriptor.of(I, I, I, L));
	}

	/** Aufruf aus native/world, ohne Ausnahmen; gilt bis zum Ende des Spiels */
	public static MemorySegment callback(MethodHandles.Lookup lookup, Class<?> owner, String name, FunctionDescriptor d) {
		try {
			return Linker.nativeLinker().upcallStub(lookup.findStatic(owner, name, d.toMethodType()), d, Arena.global());
		} catch (ReflectiveOperationException e) {
			throw new IllegalStateException(e);
		}
	}

	private static MethodHandle fn(String name, FunctionDescriptor d) {
		return Linker.nativeLinker().downcallHandle(lib.find(name).orElseThrow(() -> new IllegalStateException("libpyridium_world: " + name + " fehlt")), d);
	}

	private static RuntimeException wrap(Throwable t) {
		return t instanceof RuntimeException r ? r : new RuntimeException(t);
	}

	private static void check(int r, String what) {
		if (r != 0) throw new IllegalStateException("Pyrit " + what + ": " + error());
	}

	public static String error() {
		try {
			return ((MemorySegment)error.invokeExact()).reinterpret(512).getString(0);
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void create(int width, int height, long look) {
		load();
		try {
			check((int)create.invokeExact(width, height, look), "anlegen");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Kachel für die GPU packen, aus jedem Faden; Länge des Ergebnisses: pictureBytes */
	public static boolean press(int size, long color, long surface, long out) {
		try {
			return (int)press.invokeExact(size, color, surface, out) == 0;
		} catch (Throwable t) { throw wrap(t); }
	}

	public static long pictureBytes(int size) {
		try {
			return (long)pictureBytes.invokeExact(size);
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Ein Bild soll nebenher auf die Karte: Nummer des Auftrags, 0: ging nicht */
	public static int offerPicture(long data, long bytes) {
		try {
			return (int)offerPicture.invokeExact(data, bytes);
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Nummer des Bilds, 0: noch nicht da, -1: ging nicht */
	public static int takePicture(int ticket) {
		try {
			return (int)takePicture.invokeExact(ticket);
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void showPicture(int tile, int id) {
		try {
			check((int)showPicture.invokeExact(tile, id), "Bild einer Kachel");
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void destroy() {
		if (lib == null) return;
		try {
			destroy.invokeExact();
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void resize(int width, int height) {
		try {
			check((int)resize.invokeExact(width, height), "Bildgröße");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Was in diesem CUDA-Strom folgt, wartet auf der Karte auf das Bild */
	public static void order(long stream) {
		try {
			check((int)order.invokeExact(stream), "Reihenfolge");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Anteil der Strahlen je Bildkante; 0 = nach Rechenzeit */
	public static void scale(float share) {
		try {
			check((int)scale.invokeExact(share), "Strahlen je Bildpunkt");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** So weit reicht die Ferne, in Chunks */
	public static void reach(int chunks) {
		try {
			check((int)reach.invokeExact(chunks), "Fernsicht");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Weltgenerierung für Chunks, die es noch nicht gibt. blocks 0: keine; floor: Schichten zwischen -64 und ihrem Boden */
	public static void source(long blocks, long land, long handle, long mark, int floor) {
		try {
			check((int)source.invokeExact(blocks, land, handle, mark, floor), "Fernsicht");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Licht von überall in Dimensionen ohne Himmel */
	public static void haze(float r, float g, float b) {
		try {
			check((int)haze.invokeExact(r, g, b), "Licht");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Neue Dimension. folder: Regionsdateien (nur gelesen), cache: fertiges Feld; leer = nicht. light: null = Himmel */
	public static void enter(String folder, String cache, boolean roof, float[] light) {
		try (Arena a = Arena.ofConfined()) {
			byte[] f = folder.getBytes(StandardCharsets.UTF_8), c = cache.getBytes(StandardCharsets.UTF_8);
			long h = light == null ? 0L : a.allocateFrom(ValueLayout.JAVA_FLOAT, light).address();
			check((int)enter.invokeExact(a.allocateFrom(ValueLayout.JAVA_BYTE, f).address(), (long)f.length, a.allocateFrom(ValueLayout.JAVA_BYTE, c).address(), (long)c.length,
				roof ? 1 : 0, h), "Dimension");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** y in Abschnitten ab -64; states: 4096 u16, x + 16 (z + 16 y), oder 0: alles one */
	public static void section(int x, int y, int z, long states, int one) {
		try {
			check((int)section.invokeExact(x, y, z, states, one), "Abschnitt");
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void leave(int x, int z) {
		try {
			check((int)leave.invokeExact(x, z), "Chunk");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Ohne Bild schon laden, was `eye` umgibt; je Aufruf ein Stück. view: der Blick, falls bekannt. false: gerade nichts zu tun */
	public static boolean prepare(double[] eye, byte[] view) {
		try (Arena a = Arena.ofConfined()) {
			long v = view == null ? 0 : a.allocate(view.length, 8).copyFrom(MemorySegment.ofArray(view)).address();
			int rc = (int)prepare.invokeExact(a.allocateFrom(ValueLayout.JAVA_DOUBLE, eye).address(), v);
			check(rc < 0 ? 0 : rc, "Vorbereitung");
			return rc < 0;
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Malt Kacheln, siehe paint.zig; aus jedem Faden */
	public static void paint(int size, int count, long tiles, long layers, long color, long surface) {
		try {
			paint.invokeExact(size, count, tiles, layers, color, surface);
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Ist ringsum alles da, was die Ferne (`around`) und das Spiel (`close`) liefern? */
	public static boolean land(int around, int close, boolean anyway) {
		try {
			return (int)land.invokeExact(around, close, anyway ? 1 : 0) != 0;
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Wie viele Chunks im Umkreis noch fehlen: untere Hälfte aus der Ferne, obere kann nur das Spiel liefern */
	public static long around(int chunks) {
		try {
			return (long)around.invokeExact(chunks);
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void frame(long view) {
		try {
			check((int)frame.invokeExact(view), "Bild");
		} catch (Throwable t) { throw wrap(t); }
	}
	/** Nach dem Bild: die Welt führt es neben dem Spiel zu Ende. Alles andere hier wartet darauf */
	public static void aside() {
		try {
			check((int)aside.invokeExact(), "Feld");
		} catch (Throwable t) { throw wrap(t); }
	}


	public static long image() {
		try {
			return (long)image.invokeExact();
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void stats(long out) {
		try {
			stats.invokeExact(out);
		} catch (Throwable t) { throw wrap(t); }
	}

	/** 0 = Fehler */
	public static int mesh(long facets, int count) {
		try {
			return (int)mesh.invokeExact(facets, count);
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void freeMesh(int mesh) {
		try {
			check((int)freeMesh.invokeExact(mesh), "Netz freigeben");
		} catch (Throwable t) { throw wrap(t); }
	}

	/** Platz für so viele Wesen; Adresse des Feldes ihrer Stellen, gültig bis zum nächsten Mal */
	public static long crowdRoom(int count) {
		try {
			long at = (long)crowdRoom.invokeExact(count);
			if (at == 0) throw new IllegalStateException("Pyrit Wesen: " + error());
			return at;
		} catch (Throwable t) { throw wrap(t); }
	}
	public static void dropCrowd(int slot) {
		try {
			check((int)dropCrowd.invokeExact(slot), "Wesen");
		} catch (Throwable t) { throw wrap(t); }
	}
	public static void clearCrowd() {
		try {
			if (clearCrowd != null) clearCrowd.invokeExact();
		} catch (Throwable t) { throw wrap(t); }
	}
	/** Aus jedem Faden, für verschiedene Wesen zugleich */
	public static float pose(int slot, int tick, int span, long rows, int count) {
		try {
			return (float)pose.invokeExact(slot, tick, span, rows, count);
		} catch (Throwable t) { throw wrap(t); }
	}
	public static void showCrowd(int tick, float partial) {
		try {
			check((int)showCrowd.invokeExact(tick, partial), "Körper");
		} catch (Throwable t) { throw wrap(t); }
	}
	public static void particles(long list, int count, long origin) {
		try {
			check((int)particles.invokeExact(list, count, origin), "Teilchen");
		} catch (Throwable t) { throw wrap(t); }
	}

	public static void sprite(int index, int size, long rgba) {
		try {
			check((int)sprite.invokeExact(index, size, rgba), "Teilchenbild");
		} catch (Throwable t) { throw wrap(t); }
	}
}
