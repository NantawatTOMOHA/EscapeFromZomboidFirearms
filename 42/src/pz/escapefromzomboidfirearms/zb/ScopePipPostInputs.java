package pz.escapefromzomboidfirearms.zb;

import java.nio.FloatBuffer;
import java.util.Arrays;
import java.util.Locale;

import org.lwjgl.opengl.GL11;
import org.lwjgl.opengl.GL12;
import org.lwjgl.opengl.GL13;
import org.lwjgl.opengl.GL14;
import org.lwjgl.opengl.GL20;
import org.lwjgl.opengl.GL30;
import org.lwjgl.opengl.GL33;

/** Opt-in observation at the exit of native PostPass.inputs, before its single native draw.
 * No program activation, uniform setter, producer, metering, image rewrite or separate fence. */
public final class ScopePipPostInputs {
    static final int SIDE = 16, PIXELS = SIDE * SIDE, VALUES = PIXELS * 4, BYTES = VALUES * Float.BYTES;
    static final int FIRST_BLOCK = 4;
    static final int INPUTS = 10, BLOCKS = FIRST_BLOCK + INPUTS;
    private static final class Names {
        static final String[] TEXTURES = {"uColor", "uBloom", "uVolume", "uLayerAir", "uTranslucentReveal",
                "uTranslucentSum", "uTranslucentDistance", "uFarDepth", "uDepth", "uSunShafts"};
    }
    private static Request request;
    private static String unavailable;
    private static volatile Pixels published;

    private ScopePipPostInputs() { }

    /** CPU-owned immutable grids; published only after the existing PBO fence has signalled. */
    private record Plane(String name, int width, int height, int channels, float[] values) { }
    private record Pixels(long frame, String metadata, Plane[] planes) { }

    @me.zed_0xff.zombie_buddy.Exposer.LuaClass(name = "TWPipPostInputQA")
    public static final class QA {
        private QA() { }
        /** Debug consumer writes this bounded raw float32 witness to its own QA evidence file. */
        public static String pixels() {
            return zombie.Lua.LuaManager.GlobalObject.getDebug() ? pixelJson() : null;
        }
    }

    private static final class Input {
        final String name;
        final int block;
        int unit = -1, texture, sampler = -1, width, height, format, level, pixels;
        int minFilter, magFilter, wrapS, wrapT, maxLevel, compareMode, compareFunc;
        float minLod, maxLod, lodBias;
        boolean depth, stencil;
        String status = "ABSENT";
        Input(String name, int block) { this.name = name; this.block = block; }
    }

    private static final class Request {
        final Object post, context;
        final long frame;
        final int hdr, depth, pbo, readFbo;
        final String lifetime;
        final Input[] inputs = new Input[INPUTS];
        String status = "ARMED", uniforms = "unmeasured";
        int program, drawFbo, nativeReadFbo;
        boolean srgb, blend, depthTest;
        int[] viewport;
        boolean captured;
        Request(Object post, Object context, long frame, int hdr, int depth, int pbo, int readFbo, String lifetime) {
            this.post = post; this.context = context; this.frame = frame; this.hdr = hdr; this.depth = depth;
            this.pbo = pbo; this.readFbo = readFbo;
            this.lifetime = lifetime == null ? "" : lifetime.substring(0, Math.min(lifetime.length(), 12 * 1024));
            for (int i = 0; i < inputs.length; i++) inputs[i] = new Input(Names.TEXTURES[i], FIRST_BLOCK + i);
        }
    }

    /** Render thread. Disabled path allocates nothing and does not inspect GL or copy metadata. */
    static void arm(boolean enabled, Object post, Object context, long frame, int hdr, int depth,
                    int pbo, int readFbo, String lifetime) {
        if (!enabled) return;
        request = new Request(post, context, frame, hdr, depth, pbo, readFbo, lifetime);
        unavailable = null;
    }

    static void reset() { request = null; unavailable = null; }

    static void unavailable(Throwable failure) {
        request = null;
        unavailable = failure.getClass().getSimpleName();
    }

    /** Root's native advice calls this only after the original inputs method has returned.
     * A failed observation belongs to QA; it must never change or fail the native draw. */
    public static void afterInputs(Object post, Object context) {
        if (!ScopePip.Probe.active()) return;
        Request r = request;
        if (r == null || r.post != post || r.context != context || r.captured) return;
        try {
            capture(post, context, (long) ViewpointPipBridge.get("FrameContext.index", context));
        } catch (Throwable failure) {
            r.status = "ERROR:" + failure.getClass().getSimpleName();
        }
    }

    /** Same observer entry for the synthetic GL fixture; a foreign or stale pass makes no GL calls. */
    static void capture(Object post, Object context, long frame) {
        Request r = request;
        if (r == null || r.post != post || r.context != context || r.frame != frame || r.captured) return;
        r.captured = true;
        int active = GL11.glGetInteger(GL13.GL_ACTIVE_TEXTURE);
        try {
            r.program = GL11.glGetInteger(GL20.GL_CURRENT_PROGRAM);
            if (r.program == 0 || GL20.glGetUniformLocation(r.program, "uColor") < 0
                    || GL20.glGetUniformLocation(r.program, "uExposure") < 0) {
                r.status = "WRONG_STAGE";
                return;
            }
            r.viewport = new int[4];
            GL11.glGetIntegerv(GL11.GL_VIEWPORT, r.viewport);
            r.drawFbo = GL11.glGetInteger(GL30.GL_DRAW_FRAMEBUFFER_BINDING);
            r.nativeReadFbo = GL11.glGetInteger(GL30.GL_READ_FRAMEBUFFER_BINDING);
            r.srgb = GL11.glIsEnabled(GL30.GL_FRAMEBUFFER_SRGB);
            r.blend = GL11.glIsEnabled(GL11.GL_BLEND);
            r.depthTest = GL11.glIsEnabled(GL11.GL_DEPTH_TEST);
            r.uniforms = uniforms(r.program);
            int units = GL11.glGetInteger(GL20.GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS);
            for (Input input : r.inputs) inspect(r.program, input, units);
            if (r.inputs[0].texture != r.hdr || r.inputs[8].texture != r.depth) {
                r.status = "WRONG_TARGET";
                return;
            }
            r.status = "CAPTURED";
            for (Input input : r.inputs) {
                if (!input.status.equals("BOUND")) continue;
                try {
                    input.pixels = ScopePipGL.readProbeTexture(r.readFbo, input.texture, input.level,
                            input.width, input.height, input.depth, input.stencil, r.pbo, (long) input.block * BYTES);
                    input.status = "QUEUED";
                } catch (Throwable failure) {
                    input.status = "UNAVAILABLE:" + failure.getClass().getSimpleName();
                    input.pixels = 0;
                }
            }
        } catch (Throwable failure) {
            r.status = "ERROR:" + failure.getClass().getSimpleName();
        } finally {
            GL13.glActiveTexture(active);
        }
    }

    private static void inspect(int program, Input input, int units) {
        int location = GL20.glGetUniformLocation(program, input.name);
        if (location < 0) return;
        int[] values = new int[16];
        GL20.glGetUniformiv(program, location, values);
        input.unit = values[0];
        if (input.unit < 0 || input.unit >= units) { input.status = "INVALID_UNIT"; return; }
        GL13.glActiveTexture(GL13.GL_TEXTURE0 + input.unit);
        input.texture = GL11.glGetInteger(GL11.GL_TEXTURE_BINDING_2D);
        input.sampler = GLCompat.sampler(input.unit);
        if (input.texture == 0) { input.status = "UNBOUND"; return; }
        input.level = GL11.glGetTexParameteri(GL11.GL_TEXTURE_2D, GL12.GL_TEXTURE_BASE_LEVEL);
        input.width = GL11.glGetTexLevelParameteri(GL11.GL_TEXTURE_2D, input.level, GL11.GL_TEXTURE_WIDTH);
        input.height = GL11.glGetTexLevelParameteri(GL11.GL_TEXTURE_2D, input.level, GL11.GL_TEXTURE_HEIGHT);
        input.format = GL11.glGetTexLevelParameteri(GL11.GL_TEXTURE_2D, input.level, GL11.GL_TEXTURE_INTERNAL_FORMAT);
        input.depth = GL11.glGetTexLevelParameteri(GL11.GL_TEXTURE_2D, input.level, GL14.GL_TEXTURE_DEPTH_SIZE) > 0;
        input.stencil = GL11.glGetTexLevelParameteri(GL11.GL_TEXTURE_2D, input.level, GL30.GL_TEXTURE_STENCIL_SIZE) > 0;
        input.minFilter = parameter(input, GL11.GL_TEXTURE_MIN_FILTER);
        input.magFilter = parameter(input, GL11.GL_TEXTURE_MAG_FILTER);
        input.wrapS = parameter(input, GL11.GL_TEXTURE_WRAP_S);
        input.wrapT = parameter(input, GL11.GL_TEXTURE_WRAP_T);
        input.maxLevel = GL11.glGetTexParameteri(GL11.GL_TEXTURE_2D, GL12.GL_TEXTURE_MAX_LEVEL);
        input.compareMode = parameter(input, GL14.GL_TEXTURE_COMPARE_MODE);
        input.compareFunc = parameter(input, GL14.GL_TEXTURE_COMPARE_FUNC);
        input.minLod = parameterFloat(input, GL12.GL_TEXTURE_MIN_LOD);
        input.maxLod = parameterFloat(input, GL12.GL_TEXTURE_MAX_LOD);
        input.lodBias = parameterFloat(input, GL14.GL_TEXTURE_LOD_BIAS);
        input.status = input.width > 0 && input.height > 0 ? "BOUND" : "INCOMPLETE";
    }

    private static int parameter(Input input, int name) {
        return input.sampler > 0 ? GL33.glGetSamplerParameteri(input.sampler, name)
                : GL11.glGetTexParameteri(GL11.GL_TEXTURE_2D, name);
    }

    private static float parameterFloat(Input input, int name) {
        return input.sampler > 0 ? GL33.glGetSamplerParameterf(input.sampler, name)
                : GL11.glGetTexParameterf(GL11.GL_TEXTURE_2D, name);
    }

    private static String uniforms(int program) {
        StringBuilder out = new StringBuilder();
        String[] names = {"uExposure", "uMeter", "uBloomStrength", "uVolumeOn", "uShaftStrength",
                "uHalfSize", "uCamera", "uEye", "uInvViewProjection", "uFogColor", "uFogRange", "uHaze", "uFarOn", "uNight", "uDebugView",
                "uDesaturation", "uEyeSky", "uInside", "uAdapted", "uDarkAdapted", "uDarkSight"};
        int[] counts = {1, 1, 1, 1, 1, 2, 4, 3, 16, 3, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1};
        for (int i = 0; i < names.length; i++) out.append(ScopePipSceneState.uniform(program, names[i], counts[i]));
        return out.toString();
    }

    /** Called only after the existing shared PBO fence signalled; these are raw texels, not shader-filtered samples. */
    static String report(FloatBuffer data) {
        Request r = request;
        if (r == null) return "schema=TW_POST_INPUT_V1 status=" + (unavailable == null ? "NOT_ARMED" : "UNAVAILABLE:" + unavailable);
        StringBuilder out = new StringBuilder("schema=TW_POST_INPUT_V1 status=").append(r.status)
                .append(" frame=").append(r.frame).append(" program=").append(r.program)
                .append(" post=").append(System.identityHashCode(r.post)).append(" context=").append(System.identityHashCode(r.context))
                .append(" viewport=").append(Arrays.toString(r.viewport).replace(" ", ""))
                .append(" framebuffer=").append(r.drawFbo).append('/').append(r.nativeReadFbo)
                .append(" srgb=").append(r.srgb).append(" blend=").append(r.blend).append(" depthTest=").append(r.depthTest)
                .append(" lifetime={").append(r.lifetime).append("} uniforms={").append(r.uniforms).append("} inputs=[");
        for (Input input : r.inputs) {
            out.append('{').append(input.name).append(" status=").append(input.status).append(" unit=").append(input.unit)
                    .append(" texture=").append(input.texture).append(" sampler=").append(input.sampler)
                    .append(" size=").append(input.width).append('x').append(input.height).append(" level=").append(input.level)
                    .append(" format=").append(input.format).append(" depth=").append(input.depth)
                    .append(" filters=").append(input.minFilter).append(',').append(input.magFilter)
                    .append(" wrap=").append(input.wrapS).append(',').append(input.wrapT)
                    .append(" maxLevel=").append(input.maxLevel).append(" lod=").append(input.minLod).append(',').append(input.maxLod).append(',').append(input.lodBias)
                    .append(" compare=").append(input.compareMode).append(',').append(input.compareFunc).append(" pixels=").append(input.pixels);
            if (data != null && input.pixels > 0 && input.status.equals("QUEUED")) {
                out.append(" raw=").append(statistics(data, input.block * VALUES, input.pixels, input.depth ? 1 : 4));
            }
            out.append('}');
        }
        return out.append(']').toString();
    }

    static void publish(FloatBuffer data, String metadata) {
        Request r = request;
        if (r == null || !r.status.equals("CAPTURED") || data == null) { published = null; return; }
        Plane[] planes = new Plane[BLOCKS];
        String[] stages = {"light", "output", "image", "mainLight"};
        for (int i = 0; i < FIRST_BLOCK; i++) planes[i] = plane(stages[i], SIDE, SIDE, 4, data, i * VALUES, VALUES);
        for (int i = 0; i < r.inputs.length; i++) {
            Input input = r.inputs[i];
            if (input.pixels <= 0 || !input.status.equals("QUEUED")) continue;
            int channels = input.depth ? 1 : 4;
            planes[input.block] = plane(input.name, Math.min(SIDE, input.width), Math.min(SIDE, input.height),
                    channels, data, input.block * VALUES, input.pixels * channels);
        }
        String bounded = metadata.substring(0, Math.min(metadata.length(), 32 * 1024));
        published = new Pixels(r.frame, bounded, planes);
    }

    private static Plane plane(String name, int width, int height, int channels, FloatBuffer data, int offset, int count) {
        float[] values = new float[count];
        for (int i = 0; i < count; i++) values[i] = data.get(offset + i);
        return new Plane(name, width, height, channels, values);
    }

    /** Fixed maximum of 14 grids, each at most 16x16x4. No unwritten PBO padding is exposed. */
    static String pixelJson() {
        Pixels p = published;
        if (p == null) return null;
        StringBuilder out = new StringBuilder(128 * 1024);
        out.append("{\"schema\":\"TW_POST_INPUT_PIXELS_V1\",\"frame\":").append(p.frame)
                .append(",\"encoding\":\"float32-hex-big-endian-words\",\"order\":\"GL-bottom-row-first\",\"metadata\":\"")
                .append(p.metadata.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t").replace("\b", "\\b").replace("\f", "\\f"))
                .append("\",\"planes\":[");
        boolean first = true;
        for (Plane plane : p.planes) {
            if (plane == null) continue;
            if (!first) out.append(',');
            first = false;
            out.append("{\"name\":\"").append(plane.name).append("\",\"width\":").append(plane.width)
                    .append(",\"height\":").append(plane.height).append(",\"channels\":").append(plane.channels).append(",\"words\":\"");
            for (float value : plane.values) {
                String hex = Integer.toHexString(Float.floatToRawIntBits(value));
                for (int pad = hex.length(); pad < 8; pad++) out.append('0');
                out.append(hex);
            }
            out.append("\"}");
        }
        return out.append("]}").toString();
    }

    /** Fixed 16x16 maximum. Keep spatial variation visible instead of equating nonlinear outputs by their means. */
    static String statistics(FloatBuffer data, int offset, int pixels, int channels) {
        if (data == null || pixels < 1 || pixels > PIXELS || channels < 1 || channels > 4
                || offset < 0 || offset + pixels * channels > data.limit()) return "UNAVAILABLE";
        StringBuilder out = new StringBuilder("[");
        for (int c = 0; c < channels; c++) {
            float[] sorted = new float[pixels];
            double mean = 0;
            int finite = 0;
            for (int p = 0; p < pixels; p++) {
                float value = data.get(offset + p * channels + c);
                if (Float.isFinite(value)) { sorted[finite++] = value; mean += value; }
            }
            if (c != 0) out.append(';');
            if (finite != pixels) { out.append("NONFINITE:").append(finite).append('/').append(pixels); continue; }
            Arrays.sort(sorted);
            out.append(String.format(Locale.ROOT, "mean:%.6f,min:%.6f,p50:%.6f,p90:%.6f,max:%.6f",
                    mean / pixels, sorted[0], sorted[(pixels - 1) / 2], sorted[(int) Math.floor((pixels - 1) * .9)], sorted[pixels - 1]));
        }
        return out.append(']').toString();
    }
}
