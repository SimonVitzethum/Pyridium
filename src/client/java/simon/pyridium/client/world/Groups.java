package simon.pyridium.client.world;

import com.mojang.logging.LogUtils;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Set;
import java.util.TreeSet;
import java.util.function.Predicate;
import net.minecraft.core.registries.BuiltInRegistries;
import net.minecraft.tags.BlockTags;
import net.minecraft.tags.FluidTags;
import net.minecraft.world.level.block.BarrierBlock;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.LeavesBlock;
import net.minecraft.world.level.block.TransparentBlock;
import net.minecraft.world.level.block.WaterloggedTransparentBlock;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.material.Fluid;
import net.minecraft.world.level.material.FluidState;
import net.minecraft.world.level.material.LavaFluid;
import net.minecraft.world.level.material.WaterFluid;
import org.slf4j.Logger;

/**
 * Welche Blöcke Laub oder Glas sind und was Wasser und was Lava ist. Das sagen die Tags, aber die gibt es erst,
 * wenn ein Server läuft, und die Welt wird schon vorher gebaut: bis dahin gilt, was beim letzten Mal galt.
 */
final class Groups {
	private static final Logger LOGGER = LogUtils.getLogger();
	private static Set<String> members = Set.of(); // Buchstabe der Gruppe und Name

	private Groups() {
	}

	static int hash() {
		return members.hashCode();
	}

	static boolean leaves(BlockState s) {
		return members.contains(name('b', s.getBlock()));
	}

	static boolean glass(BlockState s) {
		return members.contains(name('g', s.getBlock()));
	}

	static boolean water(FluidState f) {
		return members.contains(name('w', f.getType()));
	}

	static boolean lava(FluidState f) {
		return members.contains(name('l', f.getType()));
	}

	private static String name(char group, Block b) {
		return group + " " + BuiltInRegistries.BLOCK.getKey(b);
	}

	private static String name(char group, Fluid f) {
		return group + " " + BuiltInRegistries.FLUID.getKey(f);
	}

	private static Path file() {
		return ChunkStore.cache().resolveSibling("gruppen.txt");
	}

	private static Set<String> collect(Predicate<Block> leaves, Predicate<Block> glass, Predicate<Fluid> water, Predicate<Fluid> lava) {
		Set<String> all = new TreeSet<>();
		for (Block b : BuiltInRegistries.BLOCK) {
			if (leaves.test(b)) all.add(name('b', b));
			if (glass.test(b)) all.add(name('g', b));
		}
		for (Fluid f : BuiltInRegistries.FLUID) {
			if (water.test(f)) all.add(name('w', f));
			if (lava.test(f)) all.add(name('l', f));
		}
		return all;
	}

	/** null: noch keine Tags */
	private static Set<String> now() {
		Set<String> all = collect(b -> b.defaultBlockState().is(BlockTags.LEAVES), b -> b.defaultBlockState().is(BlockTags.IMPERMEABLE),
			f -> f.defaultFluidState().is(FluidTags.WATER), f -> f.defaultFluidState().is(FluidTags.LAVA));
		return all.isEmpty() ? null : all;
	}

	/** Bevor die Blöcke ausgewertet werden */
	static void load() {
		Set<String> all = now();
		if (all == null) try {
			if (Files.isRegularFile(file())) all = Set.copyOf(Files.readAllLines(file()));
		} catch (IOException | RuntimeException e) {
			LOGGER.warn("Pyridium: {}", e.toString());
		}
		if (all == null) all = collect(b -> b instanceof LeavesBlock, b -> b instanceof TransparentBlock && !(b instanceof WaterloggedTransparentBlock) || b instanceof BarrierBlock, f -> f instanceof WaterFluid, f -> f instanceof LavaFluid);
		members = Set.copyOf(all);
	}

	/** In der Welt: galt das Richtige? Merkt es sich fürs nächste Mal */
	static boolean fit() {
		Set<String> all = now();
		if (all == null) return true;
		try {
			List<String> lines = List.copyOf(all);
			if (!Files.isRegularFile(file()) || !Files.readAllLines(file()).equals(lines)) Files.write(file(), lines);
		} catch (IOException | RuntimeException e) {
			LOGGER.warn("Pyridium: {}", e.toString());
		}
		if (members.equals(all)) return true;
		Set<String> more = new TreeSet<>(all), less = new TreeSet<>(members);
		more.removeAll(members);
		less.removeAll(all);
		LOGGER.info("Pyridium: Tags, neu {}, weg {}", more, less);
		return false;
	}
}
