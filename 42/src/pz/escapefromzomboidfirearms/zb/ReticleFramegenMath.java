package pz.escapefromzomboidfirearms.zb;

/** Pure geometry and native-history rules for the optional reticle temporal pass. No GL, game or clock. */
public final class ReticleFramegenMath {
    private ReticleFramegenMath() { }

    public record Stamp(Object context, Object scene, long index, Object generation,
                        Object player, Object weapon, Object profile, int width, int height) {
        public Stamp {
            if (context == null || scene == null || generation == null || player == null || weapon == null
                    || profile == null || width <= 0 || height <= 0 || index < 0)
                throw new IllegalArgumentException("Missing reticle frame identity");
        }
    }

    /** Native previousValid authorizes the scene transition; object equality alone never proves history. */
    public static boolean preceding(Stamp current, Stamp previous, boolean nativePreviousValid) {
        return nativePreviousValid && previous != null && previous.index != Long.MAX_VALUE
                && current.index == previous.index + 1 && current.context == previous.context
                && current.generation == previous.generation && current.player == previous.player
                && current.weapon == previous.weapon && current.profile == previous.profile
                && current.width == previous.width && current.height == previous.height;
    }

    /** Actual clip-space ocular centre and radius points define the visible optic-surface depth plane. */
    public record Plane(float x, float y, float depth, float dx, float dy) {
        public Plane {
            finite(x, y, depth, dx, dy);
        }
        public float at(float px, float py) { return depth + (px - x) * dx + (py - y) * dy; }
    }

    public static Plane plane(float[] centre, float[] edgeX, float[] edgeY, int width, int height) {
        float[] a = screen(centre, width, height), b = screen(edgeX, width, height), c = screen(edgeY, width, height);
        float ux = b[0] - a[0], uy = b[1] - a[1], vx = c[0] - a[0], vy = c[1] - a[1];
        float det = ux * vy - uy * vx;
        if (!Float.isFinite(det) || det == 0f) throw new IllegalArgumentException("Degenerate measured optic plane");
        float dzU = b[2] - a[2], dzV = c[2] - a[2];
        return new Plane(a[0], a[1], a[2], (dzU * vy - uy * dzV) / det, (ux * dzV - dzU * vx) / det);
    }

    private static float[] screen(float[] clip, int width, int height) {
        if (clip == null || clip.length != 4 || width <= 0 || height <= 0)
            throw new IllegalArgumentException("Unknown optic projection");
        finite(clip);
        if (clip[3] <= 0f || clip[2] < -clip[3] || clip[2] > clip[3])
            throw new IllegalArgumentException("Clamped or clipped optic depth is unsupported");
        return new float[] {(clip[0] / clip[3] + 1f) * width * .5f,
                (1f - clip[1] / clip[3]) * height * .5f, clip[2] / clip[3] * .5f + .5f};
    }

    public static void finite(float... values) {
        for (float value : values) if (!Float.isFinite(value))
            throw new IllegalArgumentException("Nonfinite reticle geometry");
    }

    public static float[] stream(float[] vertices, int count) {
        if (vertices == null || count <= 0 || count > vertices.length || count % 27 != 0 || count > (1 << 22))
            throw new IllegalArgumentException("Unsupported reticle triangle stream");
        float[] copy = java.util.Arrays.copyOf(vertices, count);
        finite(copy);
        for (int at = 0; at < count; at += 9) if (copy[at + 2] <= 0f)
            throw new IllegalArgumentException("Unknown source inverse-W");
        return copy;
    }

    private static void validate(float[] stream) {
        if (stream.length == 0 || stream.length % 27 != 0 || stream.length > (1 << 22))
            throw new IllegalArgumentException("Unsupported reticle triangle stream");
        finite(stream);
        for (int at = 0; at < stream.length; at += 9) if (stream[at + 2] <= 0f)
            throw new IllegalArgumentException("Unknown source inverse-W");
    }

    /**
     * Preserve the colour stream's nine floats and append previous homogeneous GL UV/W.
     * The vertex shader multiplies this previous clip by current inverse-W. Interpolation
     * then follows the same source triangle through both projections, including perspective.
     */
    public static float[] interleave(float[] current, float[] previous, int width, int height) {
        if (current == null || previous == null || current.length != previous.length || width <= 0 || height <= 0)
            throw new IllegalArgumentException("Reticle topology or viewport changed");
        validate(current); validate(previous);
        float[] out = new float[current.length / 9 * 12];
        for (int from = 0, to = 0; from < current.length; from += 9, to += 12) {
            System.arraycopy(current, from, out, to, 9);
            float w = 1f / previous[from + 2];
            out[to + 9] = previous[from] / width * w;
            out[to + 10] = (1f - previous[from + 1] / height) * w;
            out[to + 11] = w;
        }
        finite(out);
        return out;
    }

    /** Reference oracle: converted consumer motion is previous GL UV minus current GL UV. */
    public static float[] motion(float currentX, float currentY, float previousX, float previousY, int width, int height) {
        finite(currentX, currentY, previousX, previousY);
        if (width <= 0 || height <= 0) throw new IllegalArgumentException("Unknown viewport");
        return new float[] {(previousX - currentX) / width, (currentY - previousY) / height};
    }
}
