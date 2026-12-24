package simon.pyridium.client.mixin;

import java.util.Map;
import java.util.function.Supplier;
import net.minecraft.client.gui.Font;
import net.minecraft.client.model.geom.EntityModelSet;
import net.minecraft.client.renderer.MapRenderer;
import net.minecraft.client.renderer.PlayerSkinRenderCache;
import net.minecraft.client.renderer.block.BlockModelResolver;
import net.minecraft.client.renderer.entity.EntityRenderDispatcher;
import net.minecraft.client.renderer.entity.EntityRenderer;
import net.minecraft.client.renderer.item.ItemModelResolver;
import net.minecraft.client.resources.model.EquipmentAssetManager;
import net.minecraft.client.resources.model.sprite.AtlasManager;
import net.minecraft.client.resources.palette.PalettedTextureManager;
import net.minecraft.world.entity.EntityType;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.gen.Accessor;

@Mixin(EntityRenderDispatcher.class)
public interface EntityRenderDispatcherAccessor {
    @Accessor("renderers") Map<EntityType<?>, EntityRenderer<?, ?>> pyridium$renderers();
    @Accessor("blockModelResolver") BlockModelResolver pyridium$blocks();
    @Accessor("itemModelResolver") ItemModelResolver pyridium$items();
    @Accessor("mapRenderer") MapRenderer pyridium$maps();
    @Accessor("atlasManager") AtlasManager pyridium$atlas();
    @Accessor("font") Font pyridium$font();
    @Accessor("entityModels") Supplier<EntityModelSet> pyridium$models();
    @Accessor("equipmentAssets") EquipmentAssetManager pyridium$equipment();
    @Accessor("playerSkinRenderCache") PlayerSkinRenderCache pyridium$skins();
    @Accessor("palettedTextures") PalettedTextureManager pyridium$palettes();
}
