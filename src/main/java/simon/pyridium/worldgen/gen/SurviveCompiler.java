package simon.pyridium.worldgen.gen;

import java.lang.reflect.InvocationHandler;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import net.minecraft.core.BlockPos;
import net.minecraft.world.level.LevelReader;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.state.BlockState;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Compiles {@code BlockState.canSurvive(level, pos)} of one block state into a decision tree over the block states around the position
 * (device: bpTree in wgf_pred.cuh). Owner: infra.
 *
 * The function is probed as a black box against a stub {@link LevelReader} that records which neighbour positions are read. Nothing about
 * block classes is assumed: a read of an unassigned position branches over ALL block states (grouped by identical behaviour), so any
 * Vanilla/modded/datapack block works. Groups are verified against the leaf contexts of their subtree, and the finished tree is validated
 * against the real function with randomised contexts for every state at every position. Queries the tree cannot model (light, height, block
 * entities, collisions with the world ...) abort with {@link ProviderTable.Unsupported}.
 */
final class SurviveCompiler {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/feature-compiler");
    private static final long BUDGET = 40_000_000L;

    private final FeatureCompiler c;
    private final BlockState self;
    private final int nStates;
    private final BlockState[] states;
    private final BlockPos base = new BlockPos(0, 64, 0);
    private final BlockState air = Blocks.AIR.defaultBlockState();
    private long runs;

    // probe state (single threaded)
    private Map<Long, Integer> assign;
    private List<Long> unassigned;
    private final LevelReader level;

    private abstract static class Node {
    }

    private static final class Leaf extends Node {
        final boolean v;

        Leaf(boolean v) {
            this.v = v;
        }
    }

    private static final class Group {
        BitSet members = new BitSet();
        int rep;
        Node child;
    }

    private static final class Test extends Node {
        final long pos;
        final List<Group> groups = new ArrayList<>();

        Test(long pos) {
            this.pos = pos;
        }
    }

    SurviveCompiler(FeatureCompiler c, BlockState self) {
        this.c = c;
        this.self = self;
        this.nStates = c.nStates;
        this.states = new BlockState[nStates];
        for (int i = 0; i < nStates; i++) states[i] = Block.BLOCK_STATE_REGISTRY.byId(i);
        this.level = (LevelReader) Proxy.newProxyInstance(LevelReader.class.getClassLoader(), new Class<?>[]{LevelReader.class}, new Handler());
    }

    private static long key(int dx, int dy, int dz) {
        if (dx < -127 || dx > 127 || dy < -127 || dy > 127 || dz < -127 || dz > 127) throw new ProviderTable.Unsupported("would_survive: far read");
        return (long) (dx + 128) | ((long) (dy + 128) << 8) | ((long) (dz + 128) << 16);
    }

    private static int kx(long k) {
        return (int) (k & 255) - 128;
    }

    private static int ky(long k) {
        return (int) ((k >> 8) & 255) - 128;
    }

    private static int kz(long k) {
        return (int) ((k >> 16) & 255) - 128;
    }

    private final class Handler implements InvocationHandler {
        @Override
        public Object invoke(Object proxy, Method m, Object[] args) throws Throwable {
            if (m.getDeclaringClass() == Object.class) {
                return switch (m.getName()) {
                    case "hashCode" -> System.identityHashCode(proxy);
                    case "equals" -> proxy == args[0];
                    default -> "SurviveProbe";
                };
            }
            switch (m.getName()) {
                case "getBlockState":
                    if (m.getParameterCount() == 1 && args[0] instanceof BlockPos p) return stateAt(p);
                    break;
                case "getFluidState":
                    if (m.getParameterCount() == 1 && args[0] instanceof BlockPos p) return stateAt(p).getFluidState();
                    break;
                case "getBlockEntity":
                    return null;
                default:
                    break;
            }
            if (m.isDefault()) {
                try {
                    return InvocationHandler.invokeDefault(proxy, m, args);
                } catch (InvocationTargetException e) {
                    throw e.getCause();
                }
            }
            throw new ProviderTable.Unsupported("would_survive: level." + m.getName());
        }
    }

    private BlockState stateAt(BlockPos p) {
        long k = key(p.getX() - base.getX(), p.getY() - base.getY(), p.getZ() - base.getZ());
        Integer id = assign.get(k);
        if (id != null) return states[id];
        if (!unassigned.contains(k)) unassigned.add(k);
        return air;
    }

    /** Runs canSurvive under the assignment; unassigned reads are appended to {@code unassignedOut} (in first-read order). */
    private boolean run(Map<Long, Integer> a, List<Long> unassignedOut) {
        if (++runs > BUDGET) throw new ProviderTable.Unsupported("would_survive: too complex (" + self + ")");
        this.assign = a;
        this.unassigned = unassignedOut;
        try {
            return self.canSurvive(level, base);
        } catch (ProviderTable.Unsupported e) {
            throw e;
        } catch (Throwable t) {
            throw new ProviderTable.Unsupported("would_survive: probe failed " + t);
        } finally {
            this.assign = null;
            this.unassigned = null;
        }
    }

    /** Root word offset of the compiled tree. */
    int compile() {
        Node root = build(new HashMap<>());
        validate(root);
        int off = encode(root);
        LOG.info("would_survive {}: decision tree compiled ({} state probes)", self, runs);
        return off;
    }

    private Node build(Map<Long, Integer> a) {
        List<Long> un = new ArrayList<>();
        boolean v0 = run(a, un);
        if (un.isEmpty()) return new Leaf(v0);
        long o = un.get(0);
        // group all states at o by the outcome of the run with the other unassigned positions at their default (air)
        Map<String, BitSet> sig = new LinkedHashMap<>();
        for (int s = 0; s < nStates; s++) {
            if (states[s] == null) continue;
            Map<Long, Integer> a2 = new HashMap<>(a);
            a2.put(o, s);
            List<Long> un2 = new ArrayList<>();
            boolean v = run(a2, un2);
            String sg = un2.isEmpty() ? (v ? "L1" : "L0") : "C" + un2.get(0);
            sig.computeIfAbsent(sg, k -> new BitSet()).set(s);
        }
        Test t = new Test(o);
        for (Map.Entry<String, BitSet> e : sig.entrySet()) {
            BitSet pending = e.getValue();
            if (e.getKey().startsWith("L")) {
                Group g = new Group();
                g.members = pending;
                g.rep = pending.nextSetBit(0);
                g.child = new Leaf(e.getKey().equals("L1"));
                t.groups.add(g);
                continue;
            }
            while (!pending.isEmpty()) {
                int rep = pending.nextSetBit(0);
                Map<Long, Integer> a2 = new HashMap<>(a);
                a2.put(o, rep);
                Node child = build(a2);
                List<Object[]> ctxs = new ArrayList<>();
                contexts(child, new HashMap<>(), ctxs);
                Group g = new Group();
                g.rep = rep;
                g.child = child;
                g.members.set(rep);
                pending.clear(rep);
                for (int s = pending.nextSetBit(0); s >= 0; s = pending.nextSetBit(s + 1)) {
                    boolean same = true;
                    for (Object[] cx : ctxs) {
                        @SuppressWarnings("unchecked")
                        Map<Long, Integer> ctx = (Map<Long, Integer>) cx[0];
                        Map<Long, Integer> a3 = new HashMap<>(a);
                        a3.putAll(ctx);
                        a3.put(o, s);
                        List<Long> un3 = new ArrayList<>();
                        boolean v = run(a3, un3);
                        if (!un3.isEmpty() || v != (Boolean) cx[1]) {
                            same = false;
                            break;
                        }
                    }
                    if (same) g.members.set(s);
                }
                pending.andNot(g.members);
                t.groups.add(g);
            }
        }
        if (t.groups.size() == 1) return t.groups.get(0).child;
        return t;
    }

    private void contexts(Node n, Map<Long, Integer> prefix, List<Object[]> out) {
        if (n instanceof Leaf l) {
            out.add(new Object[]{new HashMap<>(prefix), l.v});
            return;
        }
        Test t = (Test) n;
        for (Group g : t.groups) {
            Map<Long, Integer> p2 = new HashMap<>(prefix);
            p2.put(t.pos, g.rep);
            contexts(g.child, p2, out);
        }
    }

    private boolean evalTree(Node n, Map<Long, Integer> a) {
        while (n instanceof Test t) {
            Integer s = a.get(t.pos);
            Group hit = null;
            for (Group g : t.groups) if (s != null && g.members.get(s)) { hit = g; break; }
            if (hit == null) hit = t.groups.get(0);
            n = hit.child;
        }
        return ((Leaf) n).v;
    }

    private void positions(Node n, java.util.Set<Long> out) {
        if (n instanceof Test t) {
            out.add(t.pos);
            for (Group g : t.groups) positions(g.child, out);
        }
    }

    /** Every state at every read position against random contexts for the other positions: tree == function. */
    private void validate(Node root) {
        java.util.Set<Long> pos = new java.util.LinkedHashSet<>();
        positions(root, pos);
        if (pos.isEmpty()) return;
        Random rnd = new Random(0x5EEDL);
        for (long p : pos) {
            for (int s = 0; s < nStates; s++) {
                if (states[s] == null) continue;
                for (int rep = 0; rep < 2; rep++) {
                    Map<Long, Integer> a = new HashMap<>();
                    for (long q : pos) {
                        int r;
                        do {
                            r = rnd.nextInt(nStates);
                        } while (states[r] == null);
                        a.put(q, r);
                    }
                    a.put(p, s);
                    List<Long> un = new ArrayList<>();
                    boolean v = run(a, un);
                    if (!un.isEmpty() || v != evalTree(root, a))
                        throw new ProviderTable.Unsupported("would_survive: not decomposable (" + self + ")");
                }
            }
        }
    }

    private int encode(Node n) {
        if (n instanceof Leaf l) return c.pt.appendWords(new int[]{0, l.v ? 1 : 0});
        Test t = (Test) n;
        List<Group> gs = new ArrayList<>(t.groups);
        // the largest group is the final "else" (no set test)
        Group last = gs.get(0);
        for (Group g : gs) if (g.members.cardinality() > last.members.cardinality()) last = g;
        gs.remove(last);
        int next = encode(last.child);
        for (int i = gs.size() - 1; i >= 0; i--) {
            Group g = gs.get(i);
            int child = encode(g.child);
            final BitSet mem = g.members;
            int set = c.setOf(st -> mem.get(Block.BLOCK_STATE_REGISTRY.getId(st)));
            next = c.pt.appendWords(new int[]{1, kx(t.pos), ky(t.pos), kz(t.pos), set, child, next});
        }
        return next;
    }
}
