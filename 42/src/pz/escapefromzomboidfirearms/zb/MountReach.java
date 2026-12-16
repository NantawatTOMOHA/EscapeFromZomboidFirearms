package pz.escapefromzomboidfirearms.zb;

import java.util.Collections;
import java.util.Map;
import java.util.WeakHashMap;

import se.krka.kahlua.vm.KahluaTable;
import zombie.characters.IsoGameCharacter;
import zombie.core.skinnedmodel.animation.AnimationPlayer;

/**
 * Natural reach of a support, asked before a mount begins.
 *
 * The solver of the mounted pose runs on the pose the actor holds right now, on a request of its own:
 * nothing is written to the skeleton and no mount starts. What the planted body cannot give stays in the
 * stock-to-shoulder remainder of MountBody, and that remainder is the answer. A support is in reach when
 * the body that will be drawn on it keeps the stock in the shoulder; the limits are those of the solver
 * itself and hold for whatever pose, sex and weapon the game supplies, the same in every view.
 *
 * Lua arms the actor every tick it could mount (TW_MountPose); the mount model hook then keeps the last
 * unmounted pose of that actor, so a probe has the pose of the current frame without waiting for one.
 */
final class MountReach {
    private MountReach() { }

    /** Stock left beside the shoulder across the ground: the pelvis shift is exact, so this is numerical slack. */
    static final double FLAT_MM = 10.0;
    /** A butt plate is about 12 cm tall; the stock may sit this much higher or lower and still be in the shoulder. */
    static final double RIDE_MM = 32.0;
    /** A stock riding high over a trunk hinged this far is a support out of reach, not a tall one. */
    static final double FAR_FLEX_DEG = 15.0;
    /** Both held grips must be reached by the rigid clavicle + two-bone arm chain without socket stretch. */
    static final double GRIP_MISS_MM = 5.0;

    static final String STATE_OFF = "off", STATE_WAIT = "wait", STATE_UPPER = "upper", STATE_WHOLE = "whole";
    static final String VERDICT_INVALID = "invalid";

    private static final class Armed {
        Object item;
        long frame;
        Pose pose;
    }

    private record Pose(FpPose.Skeleton s, double[][] base, boolean female,
                        double x, double y, double z, double angle, long frame) { }

    private static final Map<IsoGameCharacter, Armed> armed = Collections.synchronizedMap(new WeakHashMap<>());

    /** True while nobody asks: the model hook of every other animation player returns at once. */
    static boolean idle() { return armed.isEmpty(); }

    /** Renewed by Lua every tick the actor aims an unmounted weapon it could mount. */
    static void arm(IsoGameCharacter c, Object item) {
        Armed a = armed.computeIfAbsent(c, k -> new Armed());
        if (a.item != item) {
            a.item = item;
            a.pose = null;
        }
        a.frame = FpRecoil.worldFrame();
    }

    static void off(IsoGameCharacter c) {
        if (c != null) {
            armed.remove(c);
        }
    }

    /** Mount model hook of an actor without a mount request: the pose every later layer starts from. */
    static void capture(IsoGameCharacter c, AnimationPlayer ap) {
        Armed a = armed.get(c);
        if (a == null) {
            return;
        }
        long now = FpRecoil.worldFrame();
        if (!FpPose.freshFrame(a.frame, now) || c.getPrimaryHandItem() != a.item) {
            armed.remove(c);
            return;
        }
        if (ap != c.getAnimationPlayer() || ap.parentPlayer != null) {
            return;
        }
        try {
            double[][][] holder = new double[1][][];
            FpPose.Skeleton s = FpPose.readSkeletonAndModel(ap, holder);
            double x = c.getX(), y = c.getY(), z = c.getZ(), angle = ap.getRenderedAngle();
            boolean ok = Double.isFinite(x) && Double.isFinite(y) && Double.isFinite(z) && Double.isFinite(angle)
                    && MountPose.validPoseSkeleton(s, holder[0]);
            a.pose = ok ? new Pose(s, holder[0], c.isFemale(), x, y, z, angle, now) : null;
        } catch (RuntimeException | LinkageError unavailable) {
            a.pose = null;
        }
    }

    /**
     * Fills `out` for the mount described by `r` (a request of its own, never a registered one):
     *   state    off: the mounted pose is not drawn by this layer, nothing to ask
     *            wait: no pose of this frame yet (or malformed / non-finite input)
     *            upper: prone, ground bipod or a skeleton without legs - MountBody does not carry it
     *            whole: the numbers below are those of the planted whole body
     *   verdict  ok, close, far, aside, high, low
     * `out.turnDeg` asks for the same mount after the actor has turned that far with its feet planted as
     * they stand now (the look limits of the mount are probed this way).
     */
    static void probe(IsoGameCharacter c, Object item, MountPose.Request r, KahluaTable out) {
        out.rawset("state", STATE_WAIT);
        if (!MountPose.enabled || AnimOptOut.blocks(c)) {
            out.rawset("state", STATE_OFF);
            return;
        }
        Armed a = armed.get(c);
        Pose p = a == null ? null : a.pose;
        if (p == null || a.item != item || c.getPrimaryHandItem() != item
                || !FpPose.freshFrame(p.frame(), FpRecoil.worldFrame())) {
            return;
        }
        try {
            Object turn = out.rawget("turnDeg");
            if (turn != null && (!(turn instanceof Double d) || !Double.isFinite(d))) {
                return;
            }
            double turnDeg = turn instanceof Double d ? d : 0.0;
            answer(p.s(), p.base(), p.female(), p.x(), p.y(), p.z(), p.angle(), turnDeg, r, out, c);
        } catch (RuntimeException unavailable) {
            out.rawset("state", STATE_WAIT);
        }
    }

    /** The answer itself: the fully mounted pose of `r` solved on this pose (tools/check_mount_body.py runs it too). */
    static void answer(FpPose.Skeleton s, double[][] base, boolean female, double x, double y, double z, double angle,
            double turnDeg, MountPose.Request r, KahluaTable out) {
        answer(s, base, female, x, y, z, angle, turnDeg, r, out, null);
    }

    static void answer(FpPose.Skeleton s, double[][] base, boolean female, double x, double y, double z, double angle,
            double turnDeg, MountPose.Request r, KahluaTable out, IsoGameCharacter character) {
        if (out == null) {
            return;
        }
        out.rawset("state", STATE_WAIT);
        if (!MountPose.validPoseSkeleton(s, base) || r == null
                || !Double.isFinite(x) || !Double.isFinite(y) || !Double.isFinite(z)
                || !Double.isFinite(angle) || !Double.isFinite(turnDeg)) {
            return;
        }
        r.weight = 1.0;
        r.phase = MountPose.PHASE_MOUNTED;
        r.u = 1.0;
        if (!MountPose.validRequestInputs(r)) {
            return;
        }
        r.body.plant(x, y, angle);
        double turnedAngle = angle + Math.toRadians(turnDeg);
        if (!Double.isFinite(turnedAngle)) {
            return;
        }
        double[] metrics = new double[4];
        double[][] solved = MountPose.solveCore(base, s.parent, s.chain, s.head, s.lc, s.ua, s.fa, s.lh,
                s.rc, s.rua, s.rfa, s.rh, s.prop, s.prop2, s.lf0, s.lf1, s.rf0, s.rf1, female,
                x, y, z, turnedAngle, r, -1.0, new boolean[s.n], metrics, true, character);
        if (solved == null || !MountPose.validPoseMatrices(solved, s.parent)
                || !MountPose.finiteArray(metrics, 4) || metrics[0] < 0.0 || metrics[1] < 0.0 || metrics[2] < 0.0) {
            return;
        }
        if (!r.wholeBody) {
            boolean upperExpected = r.steadyProne || r.kind == MountPose.KIND_BIPOD_GROUND
                    || MountBody.legs(s.parent, s.chain) == null || s.parent[s.chain[0]] < 0;
            if (upperExpected) {
                out.rawset("state", STATE_UPPER);
            }
            return;
        }
        MountBody.State b = r.body;
        if (!finiteAnswer(r, b, metrics)) {
            return;
        }
        String v = verdict(b, metrics[1], metrics[2]);
        if (VERDICT_INVALID.equals(v)) {
            return;
        }
        out.rawset("state", STATE_WHOLE);
        out.rawset("lockYawDeg", b.lockYawDeg);
        out.rawset("verdict", v);
        out.rawset("residualMm", b.residualMm);
        out.rawset("farMm", b.farMm);
        out.rawset("asideMm", b.asideMm);
        out.rawset("rideMm", b.rideMm);
        out.rawset("flexDeg", b.flexDeg);
        out.rawset("sideDeg", b.sideDeg);
        out.rawset("dropMm", b.dropMm);
        out.rawset("kneeMinDeg", b.kneeMinDeg);
        out.rawset("restSlideMm", r.restSlideMm);
        out.rawset("restX", r.restX);
        out.rawset("restY", r.restY);
        out.rawset("leftMissMm", metrics[1]);
        out.rawset("rightMissMm", metrics[2]);
    }

    static boolean finiteBody(MountBody.State b) {
        return b != null && b.hasFiniteMetrics();
    }

    static boolean finiteAnswer(MountPose.Request r, MountBody.State b, double[] metrics) {
        return r != null && finiteBody(b)
                && MountPose.finiteArray(metrics, 4)
                && metrics[0] >= 0.0 && metrics[1] >= 0.0 && metrics[2] >= 0.0
                && Double.isFinite(r.restSlideMm) && r.restSlideMm >= 0.0
                && Double.isFinite(r.restX) && Double.isFinite(r.restY);
    }

    /** Height is named first: it is the part a step back or forward changes least. */
    static String verdict(MountBody.State b) {
        return verdict(b, 0.0, 0.0);
    }

    static String verdict(MountBody.State b, double leftMissMm, double rightMissMm) {
        if (!finiteBody(b) || !Double.isFinite(leftMissMm) || !Double.isFinite(rightMissMm)
                || leftMissMm < 0.0 || rightMissMm < 0.0) {
            return VERDICT_INVALID;
        }
        if (b.rideMm > RIDE_MM) {
            return b.flexDeg > FAR_FLEX_DEG ? "far" : "high";
        }
        if (b.rideMm < -RIDE_MM) {
            return "low";
        }
        if (b.unreachedTurnDeg > 5.0) {
            return "aside";
        }
        if (b.residualMm > FLAT_MM) {
            if (Math.abs(b.asideMm) > Math.abs(b.farMm)) {
                return "aside";
            }
            return b.farMm > 0.0 ? "far" : "close";
        }
        if (leftMissMm > GRIP_MISS_MM || rightMissMm > GRIP_MISS_MM) {
            if (Math.abs(b.twistDeg) > 20.0 || Math.abs(b.sideDeg) > 8.0) {
                return "aside";
            }
            return b.farMm < -2.0 ? "close" : "far";
        }
        boolean withinReach = b.rideMm >= -RIDE_MM && b.rideMm <= RIDE_MM
                && b.unreachedTurnDeg <= 5.0
                && b.residualMm <= FLAT_MM
                && leftMissMm <= GRIP_MISS_MM && rightMissMm <= GRIP_MISS_MM;
        return withinReach ? "ok" : VERDICT_INVALID;
    }
}
