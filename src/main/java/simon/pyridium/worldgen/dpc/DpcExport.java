package simon.pyridium.worldgen.dpc;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.mojang.serialization.Codec;
import com.mojang.serialization.JsonOps;
import java.nio.charset.StandardCharsets;
import net.minecraft.commands.arguments.blocks.BlockStateParser;
import net.minecraft.core.Registry;
import net.minecraft.core.RegistryAccess;
import net.minecraft.core.registries.BuiltInRegistries;
import net.minecraft.resources.RegistryDataLoader;
import net.minecraft.resources.RegistryOps;
import net.minecraft.resources.ResourceKey;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.state.BlockState;

/**
 * Minecraft hook of the datapack compiler: exports the loaded world registries (every registry of {@link RegistryDataLoader#WORLD_REGISTRIES},
 * encoded with Minecraft's own element codecs, i.e. the datapack format including the built-in Vanilla entries), the block state table
 * (state id -> "block[properties]") and the block tags. Everything is interpreted by the Zig compiler; nothing is evaluated here.
 */
public final class DpcExport {
    private DpcExport() {
    }

    public static byte[] export(RegistryAccess access) {
        RegistryOps<JsonElement> ops = RegistryOps.create(JsonOps.INSTANCE, access);
        JsonObject root = new JsonObject();
        JsonObject regs = new JsonObject();
        for (RegistryDataLoader.RegistryData<?> data : RegistryDataLoader.WORLD_REGISTRIES) exportRegistry(access, ops, data, regs);
        root.add("registries", regs);
        JsonArray states = new JsonArray();
        for (BlockState s : Block.BLOCK_STATE_REGISTRY) states.add(BlockStateParser.serialize(s));
        root.add("block_states", states);
        JsonObject tags = new JsonObject();
        BuiltInRegistries.BLOCK.getTags().forEach(named -> {
            JsonArray a = new JsonArray();
            named.forEach(h -> a.add(h.getRegisteredName()));
            tags.add(named.key().location().toString(), a);
        });
        root.add("block_tags", tags);
        return root.toString().getBytes(StandardCharsets.UTF_8);
    }

    private static <T> void exportRegistry(RegistryAccess access, RegistryOps<JsonElement> ops, RegistryDataLoader.RegistryData<T> data, JsonObject regs) {
        ResourceKey<? extends Registry<T>> key = data.key();
        Registry<T> reg = access.lookup(key).orElse(null);
        if (reg == null) return;
        Codec<T> codec = data.elementCodec();
        JsonObject o = new JsonObject();
        for (var e : reg.entrySet()) {
            var r = codec.encodeStart(ops, e.getValue());
            r.result().ifPresent(j -> o.add(e.getKey().identifier().toString(), j));
        }
        regs.add(key.identifier().toString(), o);
    }
}
