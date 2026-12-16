package pz.escapefromzomboidfirearms.zb;

import java.io.InputStream;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.security.MessageDigest;
import java.util.HexFormat;

import me.zed_0xff.zombie_buddy.Patch;
import org.joml.Matrix4f;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.ModelMesh;
import zombie.core.textures.Texture;
import zombie.iso.Vector2;

/** Compensate logical/HW texture size in stock rc4's EFZ model capture only.
 * Stock PZ applies Texture.getUVScale when binding a model texture; rc4's capture
 * starts with a unit rectangle and binds the texture without that compensation.
 * No texture, model, shader, pose or shared asset is changed here. */
public final class ViewpointUvScaleCompat {
    static final String[][] MEMBERS = {
        {"viewpoint.render.ModelDraws", "add", "(Lzombie/core/skinnedmodel/model/ModelMesh;Lzombie/core/skinnedmodel/model/ModelInstance;Lzombie/core/textures/Texture;Lorg/joml/Matrix4f;IIII)I", ""},
        {"viewpoint.render.ModelDraws", "uv", "(IFFFF)V", ""},
        {"viewpoint.render.ModelDraws", "VALUES", "I", "static"},
        {"viewpoint.render.ModelDraws", "UV", "I", "static"},
        {"viewpoint.render.ModelDraws", "values", "[F", ""},
        {"viewpoint.render.ModelDraws", "instances", "[Lzombie/core/skinnedmodel/model/ModelInstance;", ""},
        {"viewpoint.render.ModelDraws", "textures", "[Lzombie/core/textures/Texture;", ""},
        {"viewpoint.render.ModelDraws", "count", "I", ""},
    };
    // Original ModelDraws.class in stock rc4 JAR d1c95a9a...; old 0.1.6.2 has
    // the same member signatures, so signatures alone cannot preserve its path.
    // Read the original class resource, not an instrumented class or a JAR path.
    private static final String RC4_CLASS_SHA256 = "3998d735ad886ecb6f821603f54beae3c44ce148ccdd4a1fc9cbfe4c216928af";
    private static volatile boolean checked;
    private static Class<?> owner;
    private static Field values, instances, textures, count;
    private static Method uv;
    private static int stride, offset;

    private ViewpointUvScaleCompat() { }

    private static Field field(Class<?> type, String name, Class<?> valueType, boolean constant)
            throws ReflectiveOperationException {
        Field f = type.getDeclaredField(name);
        int modifiers = f.getModifiers();
        if (f.getType() != valueType || Modifier.isStatic(modifiers) != constant
                || (constant && !Modifier.isFinal(modifiers)) || !f.trySetAccessible())
            throw new NoSuchFieldException(name);
        return f;
    }

    private static synchronized boolean qualify(Class<?> type) {
        if (checked) return owner == type;
        try {
            if (!type.getName().equals("viewpoint.render.ModelDraws")) return false;
            try (InputStream in = type.getResourceAsStream("ModelDraws.class")) {
                if (in == null || !RC4_CLASS_SHA256.equals(HexFormat.of().formatHex(
                        MessageDigest.getInstance("SHA-256").digest(in.readAllBytes())))) return false;
            }
            Method add = type.getDeclaredMethod("add", ModelMesh.class, ModelInstance.class,
                    Texture.class, Matrix4f.class, int.class, int.class, int.class, int.class);
            Method writer = type.getDeclaredMethod("uv", int.class, float.class, float.class, float.class, float.class);
            if (add.getReturnType() != int.class || writer.getReturnType() != void.class
                    || !Modifier.isPublic(add.getModifiers()) || Modifier.isStatic(add.getModifiers())
                    || !Modifier.isPublic(writer.getModifiers()) || Modifier.isStatic(writer.getModifiers())) return false;
            int recordStride = field(type, "VALUES", int.class, true).getInt(null);
            int uvOffset = field(type, "UV", int.class, true).getInt(null);
            if (recordStride < 4 || uvOffset < 0 || uvOffset > recordStride - 4) return false;
            values = field(type, "values", float[].class, false);
            instances = field(type, "instances", ModelInstance[].class, false);
            textures = field(type, "textures", Texture[].class, false);
            count = field(type, "count", int.class, false);
            stride = recordStride;
            offset = uvOffset;
            uv = writer;
            owner = type;
            return true;
        } catch (Exception | LinkageError ignored) {
            return false;
        } finally {
            checked = true;
        }
    }

    /** Called by inlined ZombieBuddy advice; keep this entry public. The texture
     * is argument 2 of this draw, never a parent weapon's or an inventory atlas. */
    public static void added(Object draws, ModelInstance instance, Texture actualTexture, int index) {
        try {
            if (draws == null || instance == null || actualTexture == null || index < 0
                    || instance.modelScript == null || instance.textureInitializer != null
                    || instance.hasTextureCreator() || actualTexture.getClass() != Texture.class) return;
            String name = instance.modelScript.getScriptObjectFullType();
            String mesh = instance.modelScript.getMeshName();
            String texture = instance.modelScript.getTextureName();
            if (name == null || !name.startsWith("EscapeFromZomboidFirearms.")
                    || mesh == null || !mesh.startsWith("TW/")
                    || texture == null || !texture.startsWith("TW/")) return;
            if (!qualify(draws.getClass())) return;
            ModelInstance[] models = (ModelInstance[]) instances.get(draws);
            Texture[] images = (Texture[]) textures.get(draws);
            float[] record = (float[]) values.get(draws);
            if (models == null || images == null || record == null || index >= count.getInt(draws)
                    || index >= models.length || index >= images.length || models[index] != instance
                    || images[index] != actualTexture) return;
            long start = (long) index * stride + offset;
            if (start < 0 || start > record.length - 4L) return;
            int at = (int) start;
            // Exact identity only: already scaled, custom, offset and non-finite
            // rectangles remain owned by their producer. Never multiply twice.
            if (record[at] != 0 || record[at + 1] != 0 || record[at + 2] != 1 || record[at + 3] != 1) return;
            Vector2 scale = actualTexture.getUVScale(new Vector2());
            if (scale == null || !Float.isFinite(scale.x) || !Float.isFinite(scale.y)
                    || scale.x <= 0 || scale.y <= 0 || scale.x > 1 || scale.y > 1
                    || (scale.x == 1 && scale.y == 1)) return;
            // Subtextures and texture creators have their own addressing. Only
            // a complete, unshifted image matches the stock model-texture path.
            if (actualTexture.getXStart() != 0 || actualTexture.getYStart() != 0
                    || actualTexture.getXEnd() != scale.x || actualTexture.getYEnd() != scale.y) return;
            uv.invoke(draws, index, 0f, 0f, scale.x, scale.y);
        } catch (Exception | LinkageError ignored) {
            // Missing/changed optional API must not take down model capture.
        }
    }

    @Patch(className = "viewpoint.render.ModelDraws", methodName = "add", strictMatch = true)
    public static class Add {
        @Patch.OnExit
        public static void exit(@Patch.This Object draws,
                                @Patch.Argument(0) ModelMesh mesh, @Patch.Argument(1) ModelInstance instance,
                                @Patch.Argument(2) Texture actualTexture, @Patch.Argument(3) Matrix4f transform,
                                @Patch.Argument(4) int palette, @Patch.Argument(5) int bones,
                                @Patch.Argument(6) int material, @Patch.Argument(7) int flags,
                                @Patch.Return int index) {
            ViewpointUvScaleCompat.added(draws, instance, actualTexture, index);
        }
    }
}
