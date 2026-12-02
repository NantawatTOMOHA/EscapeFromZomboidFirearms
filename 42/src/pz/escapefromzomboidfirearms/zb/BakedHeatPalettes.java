package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import org.lwjgl.opengl.GL11;
import org.lwjgl.opengl.GL15;
import org.lwjgl.opengl.GL30;
import org.lwjgl.opengl.GL32;
import org.lwjgl.opengl.GL43;

/** Viewpoint 0.1.7 expands distant model poses into its frame stream on the GPU. */
final class BakedHeatPalettes implements AutoCloseable {
    private static final Field FLAG = field("ModelDraws", "BAKED", "I", "static");
    private static final Field MAIN = field("WorldRenderer", "models", "Lviewpoint/render/ModelPass;", "static");
    private static final Field DRAWS = field("ModelPass", "draws", "Lviewpoint/render/ModelDraws;", "");
    private static final Field UPLOADS = field("ModelPass", "uploads", "Lviewpoint/render/ModelUploads;", "");
    private static final Field PALETTES = field("ModelUploads", "palettes", "Lviewpoint/render/ModelUploads$Range;", "");
    private static final Field BUFFER = field("ModelUploads$Range", "buffer", "I", "");
    private static final Field AT = field("ModelUploads$Range", "at", "J", "");
    private static final Field BYTES = field("ModelUploads$Range", "bytes", "J", "");

    private static final int SLOT = 8;
    final Object records;
    final int flag;
    private final int buffer;
    private final long offset, bytes;
    private int previousBuffer, previousGeneric;
    private long previousOffset, previousBytes;
    private boolean bound;

    private static Field field(String type, String name, String descriptor, String modifiers) {
        return (Field) ViewpointBridge.resolve(new String[] {"viewpoint.render." + type, name, descriptor, modifiers},
                BakedHeatPalettes.class.getClassLoader());
    }

    static BakedHeatPalettes find(boolean scope) throws IllegalAccessException {
        if (FLAG == null || MAIN == null || DRAWS == null || UPLOADS == null || PALETTES == null
                || BUFFER == null || AT == null || BYTES == null) return null;
        Object pass = scope ? ViewpointPipBridge.scopeModels() : MAIN.get(null);
        if (pass == null) return null;
        Object records = DRAWS.get(pass);
        if (records == null) return null;
        Object range = PALETTES.get(UPLOADS.get(pass));
        return new BakedHeatPalettes(records, FLAG.getInt(null), range);
    }

    private BakedHeatPalettes(Object records, int flag, Object range) throws IllegalAccessException {
        this.records = records;
        this.flag = flag;
        buffer = range == null ? 0 : BUFFER.getInt(range);
        offset = range == null ? 0 : AT.getLong(range);
        bytes = range == null ? 0 : BYTES.getLong(range);
    }

    /** Three vec4 rows per affine transform, relative to this draw list's range. */
    int row(int palette, int count) {
        if (buffer == 0 || palette < 0 || count <= 0 || ((long) palette + count) * 48 > bytes
                || offset < 0 || !GLCompat.storageBuffers() || GLCompat.metalPath() || !GLCompat.indexedReads()) return -1;
        return palette * 3;
    }

    void bind() {
        if (bound) return;
        previousGeneric = GL11.glGetInteger(GL43.GL_SHADER_STORAGE_BUFFER_BINDING);
        previousBuffer = GLCompat.indexed(GL43.GL_SHADER_STORAGE_BUFFER_BINDING, SLOT);
        if (previousBuffer != 0) {
            previousOffset = GL32.glGetInteger64i(GL43.GL_SHADER_STORAGE_BUFFER_START, SLOT);
            previousBytes = GL32.glGetInteger64i(GL43.GL_SHADER_STORAGE_BUFFER_SIZE, SLOT);
        }
        bound = true;
        GL30.glBindBufferRange(GL43.GL_SHADER_STORAGE_BUFFER, SLOT, buffer, offset, bytes);
    }

    @Override public void close() {
        if (!bound) return;
        if (previousBuffer != 0 && previousBytes > 0)
            GL30.glBindBufferRange(GL43.GL_SHADER_STORAGE_BUFFER, SLOT, previousBuffer, previousOffset, previousBytes);
        else
            GL30.glBindBufferBase(GL43.GL_SHADER_STORAGE_BUFFER, SLOT, previousBuffer);
        GL15.glBindBuffer(GL43.GL_SHADER_STORAGE_BUFFER, previousGeneric);
    }
}
