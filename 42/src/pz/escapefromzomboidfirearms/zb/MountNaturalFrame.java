package pz.escapefromzomboidfirearms.zb;

import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.TreeMap;
import java.util.WeakHashMap;

/**
 * State of an explicitly armed, completed, unmounted physical pose publication.
 * No SDK, clock, camera, solver, or read-time fallback. The SDK producer must supply an
 * independently completed pose marker and actual raw WORLD_PZ axes at its existing boundary.
 */
public final class MountNaturalFrame {
    public static final String SPACE = "WORLD_PZ_UNLATCHED";

    /** Temporary input only; the store retains weak identities, never this strong binding. */
    public record Binding(Object actor, Object world, Object item, Object animation, Object primary,
                          Object model, Object skinning, int parentBone, int view,
                          String stance, String treeToken, String modelToken) { }

    /** Exact immutable native bone/placement witness; equality never applies a tolerance or current-angle transform. */
    public record Pose(String boneToken, double x, double y, double z, float renderedAngle) { }

    public record Completion(Binding binding, Object producerToken, Pose pose, long producerWorld, long observedWorld,
                             boolean completedPass, boolean mountModifiedPass, double[] rawWorld) { }

    public static final class Snapshot {
        private final double[] world;
        private final long producerWorld;
        private final int view;
        private final Pose pose;
        private final String stance, treeToken, modelToken;

        private Snapshot(Completion source, double[] validatedWorld) {
            world = validatedWorld; producerWorld = source.producerWorld(); pose = source.pose();
            Binding b = source.binding(); view = b.view(); stance = b.stance();
            treeToken = b.treeToken(); modelToken = b.modelToken();
        }

        public double[] world() { return world.clone(); }
        public long producerWorld() { return producerWorld; }
        public Pose pose() { return pose; }
        public int view() { return view; }
        public String stance() { return stance; }
        public String treeToken() { return treeToken; }
        public String modelToken() { return modelToken; }
    }

    private static final class Entry {
        final WeakReference<Object> actor, world, item, animation, primary, model, skinning;
        final int parentBone, view;
        final String stance, treeToken, modelToken;
        WeakReference<Object> producerToken;
        Snapshot snapshot;

        Entry(Binding b) {
            actor = new WeakReference<>(b.actor()); world = new WeakReference<>(b.world());
            item = new WeakReference<>(b.item()); animation = new WeakReference<>(b.animation());
            primary = new WeakReference<>(b.primary()); model = new WeakReference<>(b.model());
            skinning = new WeakReference<>(b.skinning()); parentBone = b.parentBone();
            view = b.view(); stance = b.stance();
            treeToken = b.treeToken(); modelToken = b.modelToken();
        }

        boolean matches(Binding b) {
            return actor.get() == b.actor() && world.get() == b.world() && item.get() == b.item()
                    && animation.get() == b.animation() && primary.get() == b.primary()
                    && model.get() == b.model() && skinning.get() == b.skinning() && parentBone == b.parentBone()
                    && view == b.view()
                    && stance.equals(b.stance()) && treeToken.equals(b.treeToken()) && modelToken.equals(b.modelToken());
        }
    }

    private final Map<Object, Entry> entries = new WeakHashMap<>();

    private static boolean valid(Binding b) {
        return b != null && b.actor() != null && b.world() != null && b.item() != null && b.animation() != null
                && b.primary() != null && b.model() != null && b.skinning() != null && b.parentBone() >= 0
                && b.view() >= 0 && b.view() <= 2
                && b.stance() != null && !b.stance().isEmpty() && b.treeToken() != null && !b.treeToken().isEmpty()
                && b.modelToken() != null && !b.modelToken().isEmpty();
    }

    /** Identical re-arming preserves producer time; it never makes an old snapshot fresh. */
    public synchronized void arm(Binding b) {
        if (!valid(b)) {
            if (b != null && b.actor() != null) entries.remove(b.actor());
            return;
        }
        Entry old = entries.get(b.actor());
        if (old == null || !old.matches(b)) entries.put(b.actor(), new Entry(b));
    }

    public synchronized void disarm(Object actor) { if (actor != null) entries.remove(actor); }

    /** A failed/incomplete new producer invalidates the value while retaining explicit arming. */
    public synchronized void invalidate(Object actor) {
        Entry entry = actor == null ? null : entries.get(actor);
        if (entry != null) { entry.snapshot = null; entry.producerToken = null; }
    }

    /** The only publication path. Invalid/mounted/reset producer input invalidates any earlier publication. */
    public synchronized boolean publish(Completion source) {
        Binding b = source == null ? null : source.binding();
        if (b == null || b.actor() == null) return false;
        Entry entry = entries.get(b.actor());
        if (entry == null) return false;
        entry.snapshot = null;
        entry.producerToken = null;
        if (!valid(b) || !entry.matches(b) || source.producerToken() == null || !valid(source.pose())
                || !source.completedPass() || source.mountModifiedPass()
                || source.producerWorld() < 0 || source.producerWorld() != source.observedWorld()
                || source.rawWorld() == null || source.rawWorld().length != 12) return false;
        double[] copy = source.rawWorld().clone();
        if (!validAxes(copy)) return false;
        entry.snapshot = new Snapshot(source, copy);
        entry.producerToken = new WeakReference<>(source.producerToken());
        return true;
    }

    private static boolean valid(Pose pose) {
        return pose != null && pose.boneToken() != null && !pose.boneToken().isEmpty()
                && Double.isFinite(pose.x()) && Double.isFinite(pose.y()) && Double.isFinite(pose.z())
                && Float.isFinite(pose.renderedAngle());
    }

    private static boolean validAxes(double[] frame) {
        for (double value : frame) if (!Double.isFinite(value)) return false;
        double[][] unit = new double[3][3];
        for (int axis = 0; axis < 3; axis++) {
            int offset = 3 + axis * 3;
            double norm = Math.hypot(Math.hypot(frame[offset], frame[offset + 1]), frame[offset + 2]);
            if (!Double.isFinite(norm) || norm <= 0) return false;
            for (int i = 0; i < 3; i++) unit[axis][i] = frame[offset + i] / norm;
        }
        double determinant = unit[0][0] * (unit[1][1] * unit[2][2] - unit[1][2] * unit[2][1])
                - unit[0][1] * (unit[1][0] * unit[2][2] - unit[1][2] * unit[2][0])
                + unit[0][2] * (unit[1][0] * unit[2][1] - unit[1][1] * unit[2][0]);
        // Relative volume only: no world/model-unit scale or gameplay tolerance is assumed.
        return Math.abs(determinant) > 1e-9;
    }

    /** Pure nullable read: no arming, expiry refresh, fallback, or mutation. Root policy is age 0 or 1. */
    public synchronized Snapshot read(Binding b, Object currentProducerToken, Pose currentPose,
                                      long observedWorld, boolean mountPresent) {
        if (!valid(b) || currentProducerToken == null || !valid(currentPose) || mountPresent || observedWorld < 0) return null;
        Entry entry = entries.get(b.actor());
        if (entry == null || !entry.matches(b) || entry.snapshot == null || entry.producerToken == null
                || entry.producerToken.get() != currentProducerToken || !entry.snapshot.pose().equals(currentPose)) return null;
        long producer = entry.snapshot.producerWorld();
        if (producer != observedWorld && !(observedWorld > 0 && producer == observedWorld - 1)) return null;
        return entry.snapshot;
    }

    private static String part(String value) {
        if (value == null) throw new IllegalArgumentException("null assembly component");
        return value.getBytes(StandardCharsets.UTF_8).length + ":" + value;
    }

    /** Exact deterministic semantic token: UTF-8 byte lengths, sorted path/template entries; not a clock or revision. */
    public static String assemblyToken(String weapon, String rootTemplate, Map<String, String> tree) {
        if (tree == null) throw new IllegalArgumentException("null assembly tree");
        StringBuilder out = new StringBuilder(part(weapon)).append(part(rootTemplate)).append(tree.size()).append(':');
        for (var entry : new TreeMap<>(tree).entrySet()) out.append(part(entry.getKey())).append(part(entry.getValue()));
        return out.toString();
    }
}
