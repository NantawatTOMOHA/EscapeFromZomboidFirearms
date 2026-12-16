package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.nio.ByteBuffer;
import java.util.Locale;

import org.lwjgl.opengl.GL11;
import org.lwjgl.opengl.GLCapabilities;
import org.lwjglx.opengl.Display;

import me.zed_0xff.zombie_buddy.Patch;
import zombie.core.textures.ImageData;
import zombie.core.textures.MipMapLevel;
import zombie.core.textures.TextureID;

/**
 * Selects BC1/DXT1 (GL_COMPRESSED_RGB_S3TC_DXT1_EXT, 0.5 bytes/pixel) for strictly opaque
 * EFZ weapon and attachment textures under textures/TW/*.png during TextureID GPU upload.
 *
 * When PZ's texture compression flag is active, opaque EFZ atlases upgrade from GL_COMPRESSED_RGBA
 * (BC3/DXT5, 1 byte/pixel) to BC1 with identical RGB block precision and half the compressed VRAM.
 * When forceOpaqueCompression is enabled (default true; toggled via
 * TWZB.setOpaqueTextureCompression(boolean)), opaque EFZ atlases also upload as BC1 even when PZ's
 * global texture compression option is off. Any texture containing even one pixel with alpha < 255
 * is left untouched.
 */
public final class OpaqueTextureCompression {
    /** GL_EXT_texture_compression_s3tc: 4x4 RGB BC1/DXT1 block format (0.5 B/px, opaque alpha 1.0). */
    static final int GL_COMPRESSED_RGB_S3TC_DXT1_EXT = 0x83F0;
    private static final int FLAG_COMPRESS = 4;
    private static final int FLAG_DEPTH = 512;

    private static volatile boolean forceOpaqueCompression = true;
    private static volatile boolean fieldChecked, fieldFailed;
    private static Field internalFormatField, assetFlagsField;

    private static volatile boolean s3tcObserved;
    private static volatile long upgradedFromBc3, compressedFromRgba, skippedAlpha, skippedOther;
    private static volatile long savedBytesEstimate;

    private OpaqueTextureCompression() {
    }

    public static void setEnabled(boolean on) {
        forceOpaqueCompression = on;
    }

    public static boolean enabled() {
        return forceOpaqueCompression;
    }

    public static void setForceOpaqueCompression(boolean on) {
        forceOpaqueCompression = on;
    }

    public static boolean forceOpaqueCompression() {
        return forceOpaqueCompression;
    }

    public static String stats() {
        return String.format(Locale.ROOT,
                "force=%b s3tc=%b upgradedBc3=%d forcedBc1=%d skippedAlpha=%d skippedOther=%d savedMiB=%.2f",
                forceOpaqueCompression, s3tcObserved, upgradedFromBc3, compressedFromRgba,
                skippedAlpha, skippedOther, savedBytesEstimate / (1024.0 * 1024.0));
    }

    private static Field resolveInternalFormat() {
        if (fieldChecked) {
            return internalFormatField;
        }
        synchronized (OpaqueTextureCompression.class) {
            if (fieldChecked) {
                return internalFormatField;
            }
            try {
                Field f = TextureID.class.getDeclaredField("internalFormat");
                f.setAccessible(true);
                Field af = TextureID.TextureIDAssetParams.class.getDeclaredField("flags");
                af.setAccessible(true);
                assetFlagsField = af;
                internalFormatField = f;
            } catch (Throwable t) {
                fieldFailed = true;
                System.out.println("[TWZB] opaque texture compression disabled: " + t);
            } finally {
                fieldChecked = true;
            }
            return internalFormatField;
        }
    }

    /** Matches strictly EFZ weapon/attachment atlas PNGs under textures/TW/, excluding FX and UI folders. */
    static boolean isCandidatePath(String path) {
        if (path == null || path.length() < 17) {
            return false;
        }
        String norm = path.indexOf('\\') >= 0 ? path.replace('\\', '/').toLowerCase(Locale.ROOT)
                : path.toLowerCase(Locale.ROOT);
        if (!norm.endsWith(".png")) {
            return false;
        }
        int at = norm.indexOf("/textures/tw/");
        if (at < 0 && !norm.startsWith("textures/tw/")) {
            return false;
        }
        if (norm.contains("/textures/tw/fx/") || norm.startsWith("textures/tw/fx/")) {
            return false;
        }
        return true;
    }

    /** True iff every pixel in the RGBA byte buffer has alpha == 255. */
    static boolean isAllOpaqueRgba(ByteBuffer buf, int pixelCount) {
        if (buf == null || pixelCount <= 0) {
            return false;
        }
        int base = buf.position();
        int bytes = pixelCount * 4;
        if (buf.limit() - base < bytes) {
            return false;
        }
        int end = base + bytes;
        for (int i = base + 3; i < end; i += 4) {
            if (buf.get(i) != (byte) 0xFF) {
                return false;
            }
        }
        return true;
    }

    /** Called right before TextureID.generateHwId inspects internalFormat and calls glTexImage2D. */
    public static void beforeGenerateHwId(TextureID tex, boolean hasData) {
        if (tex == null || !hasData || fieldFailed || GLCompat.metalPath()) {
            return;
        }
        String path = tex.getPathFileName();
        if (path == null && tex.getPath() != null) {
            path = tex.getPath().getPath();
        }
        if (!isCandidatePath(path)) {
            return;
        }
        Field field = resolveInternalFormat();
        Field flagsField = assetFlagsField;
        if (field == null || flagsField == null) {
            return;
        }
        try {
            TextureID.TextureIDAssetParams params = tex.assetParams;
            int flags = params == null ? (TextureID.useCompressionOption ? FLAG_COMPRESS : 0) : flagsField.getInt(params);
            if ((flags & FLAG_DEPTH) != 0) {
                skippedOther++;
                return;
            }
            boolean pzCompress = (flags & FLAG_COMPRESS) != 0;
            if (!pzCompress && !forceOpaqueCompression) {
                return;
            }
            GLCapabilities caps = Display.capabilities;
            if (caps == null || !caps.GL_EXT_texture_compression_s3tc) {
                skippedOther++;
                return;
            }
            s3tcObserved = true;
            if (field.getInt(tex) != GL11.GL_RGBA) {
                skippedOther++;
                return;
            }
            ImageData data = tex.getImageData();
            if (data == null) {
                skippedOther++;
                return;
            }
            int w = data.getWidthHW(), h = data.getHeightHW();
            if (w < 4 || h < 4 || (w & 3) != 0 || (h & 3) != 0) {
                skippedOther++;
                return;
            }
            MipMapLevel level = data.getData();
            if (level == null || !isAllOpaqueRgba(level.getBuffer(), w * h)) {
                skippedAlpha++;
                return;
            }
            field.setInt(tex, GL_COMPRESSED_RGB_S3TC_DXT1_EXT);
            long pixels = (long) w * (long) h;
            if (pzCompress) {
                upgradedFromBc3++;
                savedBytesEstimate += pixels / 2L;
            } else {
                compressedFromRgba++;
                savedBytesEstimate += (pixels * 7L) / 2L;
            }
        } catch (Throwable t) {
            fieldFailed = true;
            System.out.println("[TWZB] opaque texture compression failed: " + t);
        }
    }

    @Patch(className = "zombie.core.textures.TextureID", methodName = "generateHwId")
    public static class GenerateHwId {
        @Patch.OnEnter
        public static void enter(@Patch.This TextureID self, @Patch.Argument(0) boolean hasData) {
            if (!ModLua.present()) return;
            OpaqueTextureCompression.beforeGenerateHwId(self, hasData);
        }
    }
}
