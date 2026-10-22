package simon.pyridium.worldgen.dpc;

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
import java.util.Locale;

/**
 * Minecraft-side hook of the datapack compiler (native/pyrit/dpc, Zig): loads libpyridium_dpc and passes the exported registry data in.
 * All compiler logic (IR, optimiser passes, code generation) lives in Zig; this class only moves memory.
 */
public final class Dpc {
    private static final boolean WINDOWS = System.getProperty("os.name", "").toLowerCase(Locale.ROOT).contains("win");
    private static final Linker LINKER = Linker.nativeLinker();
    private static MethodHandle schedule, inventory, densitySource;

    private Dpc() {
    }

    private static synchronized void load() {
        if (schedule != null) return;
        SymbolLookup lib = SymbolLookup.libraryLookup(locate(), Arena.global());
        schedule = LINKER.downcallHandle(lib.find("pyr_dpc_schedule").orElseThrow(),
                FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.ADDRESS, ValueLayout.JAVA_LONG, ValueLayout.ADDRESS, ValueLayout.JAVA_LONG,
                        ValueLayout.ADDRESS));
        densitySource = LINKER.downcallHandle(lib.find("pyr_dpc_density_source").orElseThrow(),
                FunctionDescriptor.of(ValueLayout.JAVA_LONG, ValueLayout.ADDRESS, ValueLayout.JAVA_LONG, ValueLayout.ADDRESS, ValueLayout.JAVA_LONG,
                        ValueLayout.ADDRESS, ValueLayout.JAVA_LONG, ValueLayout.ADDRESS, ValueLayout.JAVA_LONG, ValueLayout.ADDRESS, ValueLayout.JAVA_LONG));
        inventory = LINKER.downcallHandle(lib.find("pyr_dpc_inventory").orElseThrow(),
                FunctionDescriptor.of(ValueLayout.JAVA_LONG, ValueLayout.ADDRESS, ValueLayout.JAVA_LONG, ValueLayout.ADDRESS, ValueLayout.JAVA_LONG));
    }

    /**
     * CUDA source of the fused density task groups (Zig backend, constants of the task table folded). groups: {start, count} per group,
     * points: point kernel per group; templates: wg_exact_task.cu / wg_exact_task_pt.cu from the jar.
     */
    public static String densitySource(int[] tasks, java.util.List<int[]> groups, java.util.List<Boolean> points, String tplTask, String tplPt) {
        load();
        int[] g = new int[groups.size() * 3];
        for (int i = 0; i < groups.size(); i++) {
            g[i * 3] = groups.get(i)[0];
            g[i * 3 + 1] = groups.get(i)[1];
            g[i * 3 + 2] = points.get(i) ? 1 : 0;
        }
        byte[] tt = tplTask.getBytes(java.nio.charset.StandardCharsets.UTF_8), tp = tplPt.getBytes(java.nio.charset.StandardCharsets.UTF_8);
        for (long cap = 1L << 22; ; cap <<= 1) {
            try (Arena a = Arena.ofConfined()) {
                MemorySegment out = a.allocate(cap);
                long n = (long) densitySource.invoke(a.allocateFrom(ValueLayout.JAVA_INT, tasks), (long) tasks.length, a.allocateFrom(ValueLayout.JAVA_INT, g),
                        (long) groups.size(), a.allocateFrom(ValueLayout.JAVA_BYTE, tt), (long) tt.length, a.allocateFrom(ValueLayout.JAVA_BYTE, tp), (long) tp.length,
                        out, cap);
                if (n >= 0) return new String(out.asSlice(0, n).toArray(ValueLayout.JAVA_BYTE), java.nio.charset.StandardCharsets.UTF_8);
            } catch (RuntimeException e) {
                throw e;
            } catch (Throwable e) {
                throw new IllegalStateException(e);
            }
        }
    }

    /** Registry export (DpcExport) -> inventory report of the Zig frontend. */
    public static String inventory(byte[] json) {
        load();
        try (Arena a = Arena.ofConfined()) {
            MemorySegment j = a.allocateFrom(ValueLayout.JAVA_BYTE, json);
            MemorySegment out = a.allocate(1 << 16);
            long n = (long) inventory.invoke(j, (long) json.length, out, (long) (1 << 16));
            if (n < 0) throw new IllegalStateException("pyr_dpc_inventory: " + n);
            return new String(out.asSlice(0, n).toArray(ValueLayout.JAVA_BYTE), java.nio.charset.StandardCharsets.UTF_8);
        } catch (RuntimeException e) {
            throw e;
        } catch (Throwable e) {
            throw new IllegalStateException(e);
        }
    }

    /** Development: -Dpyridium.nativeDir; otherwise extracted from the jar. */
    private static Path locate() {
        String file = WINDOWS ? "pyridium_dpc.dll" : "libpyridium_dpc.so";
        String dir = System.getProperty("pyridium.nativeDir");
        if (dir != null) {
            for (Path p : new Path[]{Path.of(dir, file), Path.of(dir, "bin", file)})
                if (Files.isRegularFile(p)) return p;
        }
        String jarPath = (WINDOWS ? "/natives/windows-x86_64/" : "/natives/linux-x86_64/") + file;
        try (InputStream in = Dpc.class.getResourceAsStream(jarPath)) {
            if (in == null) throw new IllegalStateException(file + " neither in pyridium.nativeDir nor in the jar (" + jarPath + ")");
            Path tmp = Files.createTempFile("libpyridium_dpc", WINDOWS ? ".dll" : ".so");
            Files.copy(in, tmp, StandardCopyOption.REPLACE_EXISTING);
            tmp.toFile().deleteOnExit();
            return tmp;
        } catch (IOException e) {
            throw new IllegalStateException(file + " could not be extracted", e);
        }
    }

    /**
     * Optimiser pass "random schedule" on the feature record table (in place): count loops become lane-parallel or speculative.
     * Returns {count loops, lane-parallel, speculative, 0}.
     */
    public static int[] schedule(int[] table, int[] placed) {
        load();
        try (Arena a = Arena.ofConfined()) {
            MemorySegment t = a.allocateFrom(ValueLayout.JAVA_INT, table);
            MemorySegment p = a.allocateFrom(ValueLayout.JAVA_INT, placed);
            MemorySegment st = a.allocate(ValueLayout.JAVA_INT, 4);
            int r = (int) schedule.invoke(t, (long) table.length, p, (long) placed.length, st);
            if (r != 0) throw new IllegalStateException("pyr_dpc_schedule: " + r);
            MemorySegment.copy(t, ValueLayout.JAVA_INT, 0, table, 0, table.length);
            return st.toArray(ValueLayout.JAVA_INT);
        } catch (RuntimeException e) {
            throw e;
        } catch (Throwable e) {
            throw new IllegalStateException(e);
        }
    }
}
