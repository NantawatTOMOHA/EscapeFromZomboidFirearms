package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import me.zed_0xff.zombie_buddy.Patch;
import zombie.GameWindow;
import zombie.core.textures.Texture;
import zombie.inventory.InventoryItem;
import zombie.scripting.objects.Item;

public final class InventoryIconRecovery {
    static final String[][] MEMBERS = {
        {"viewpoint.assets.MissingTextures", "gameLoaded", "()V", "static"},
        {"viewpoint.assets.MissingTextures", "frame", "()V", "static"},
        {"viewpoint.assets.MissingTextures", "marked", "Z", "static"}
    };
    private static final String PREFIX = "Item_TW_";
    private static final String PACK = "EFZ_Icons";
    private static boolean pending;
    private static Field marked;

    private InventoryIconRecovery() {}

    private static boolean packedIcon(String key) {
        if (key == null || !key.startsWith(PREFIX)) return false;
        var sub = GameWindow.texturePackTextures.get(key);
        return sub != null && PACK.equals(sub.packName);
    }

    public static void beginReplay() {
        pending = true;
    }

    /** Viewpoint confirms its persisted list asynchronously, then applies it once on the game thread. */
    public static void afterReplay() {
        if (!pending) return;
        try {
            if (marked == null) {
                ClassLoader loader = InventoryIconRecovery.class.getClassLoader();
                if (ViewpointBridge.resolve(MEMBERS[0], loader) == null
                        || ViewpointBridge.resolve(MEMBERS[1], loader) == null
                        || !(ViewpointBridge.resolve(MEMBERS[2], loader) instanceof Field field)) {
                    throw new NoSuchFieldException("MissingTextures replay members");
                }
                marked = field;
            }
            if (!marked.getBoolean(null)) return;
            pending = false;
            if (!ModLua.present()) return;
            Texture.nullTextures.removeIf(InventoryIconRecovery::packedIcon);
        } catch (ReflectiveOperationException | RuntimeException e) {
            pending = false;
            System.out.println("[TW] Viewpoint icon-cache replay check unavailable: " + e);
        }
    }

    /** An instance created before replay finished may already hold the game's question-mark texture. */
    public static Texture recover(InventoryItem item, Texture current) {
        if (current == null || !"Question_On".equals(current.getName())) return current;
        Item script = item.getScriptItem();
        if (script == null || !"EscapeFromZomboidFirearms".equals(script.getModuleName())) return current;
        String icon = script.getIcon();
        if (icon == null || !icon.startsWith("TW_")) return current;
        if (item.hasModData() && item.getModData().rawget("customInventoryIcon") instanceof String) return current;
        String key = "Item_" + icon;
        if (!packedIcon(key)) return current;
        Texture texture = script.getNormalTexture();
        if (texture == null || !key.equals(texture.getName())) texture = Texture.getSharedTexture(key);
        if (texture != null && key.equals(texture.getName())) {
            item.setTexture(texture);
            return texture;
        }
        return current;
    }

    @Patch(className = "viewpoint.assets.MissingTextures", methodName = "gameLoaded")
    public static class ReplayStart {
        @Patch.OnExit public static void exit() {
            InventoryIconRecovery.beginReplay();
        }
    }

    @Patch(className = "viewpoint.assets.MissingTextures", methodName = "frame")
    public static class ReplayFrame {
        @Patch.OnExit public static void exit() {
            InventoryIconRecovery.afterReplay();
        }
    }

    @Patch(className = "zombie.inventory.InventoryItem", methodName = "getTexture")
    public static class InstanceTexture {
        @Patch.OnExit public static void exit(@Patch.This InventoryItem item,
                @Patch.Return(readOnly = false) Texture result) {
            result = InventoryIconRecovery.recover(item, result);
        }
    }
}
