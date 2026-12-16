package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Method;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.WeakHashMap;
import java.util.concurrent.ConcurrentHashMap;

import se.krka.kahlua.vm.KahluaTable;
import zombie.ZomboidFileSystem;
import zombie.characters.IsoGameCharacter;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.SkinningData;
import zombie.core.skinnedmodel.visual.HumanVisual;
import zombie.core.skinnedmodel.visual.IHumanVisual;
import zombie.inventory.InventoryItem;

/**
 * Runtime hand, finger, foregrip, drum, stocked-pistol, and handheld-torch fitting for Tomb's Player Body
 * and class-wide grip refinements across Isometric and Viewpoint FP/TP views.
 *
 * Runs as a single delegate layer in GripIK.onModel (immediately before ArmNatural.onModel so any shifted
 * hands receive hinged-elbow and forearm-twist rebuild) and via a body-gated delegate in GripIK.wrapFingers.
 * When Tomb's Player Body is inactive, body-specific skin/palm/handgun calibration stays untouched so vanilla
 * and DesireNaturalHD bodies keep their existing calibration byte for byte.
 */
public final class TombHandFit {
    private static final double CM = GripIK.CM;

    /** Global enable switch for diagnostics and negative-control testing. */
    public static volatile boolean enabled = true;
    /** Test/QA override: -1 = automatic runtime detection, 0 = vanilla/non-Tomb, 1 = TombM, 2 = TombF. */
    public static volatile int forceBody = -1;
    public static volatile long calls, applied, errors, nanos;
    public static volatile long tombWrapFits, rightWrapFits, pistolFits, drumAdjusts, stockAdjusts, torchAdjusts;
    public static volatile String lastError = "";

    private static final ThreadLocal<Integer> ACTIVE_TOMB = ThreadLocal.withInitial(() -> 0);
    private static final ConcurrentHashMap<SkinningData, Integer> BODY_CACHE = new ConcurrentHashMap<>();
    private static final Map<GripIK.Request, TombExtra> EXTRAS = Collections.synchronizedMap(new WeakHashMap<>());
    private static final long MOD_ACTIVE_TTL_NS = 2_000_000_000L;
    private static volatile boolean modActiveValue;
    private static volatile long modActiveAt;

    // Wider curl/thumb bounds matching tools/finger_wrap.py (WRAP_F1_TOMB, WRAP_F0_TOMB) for TombBody's
    // separated 4-finger geometry and laterally shifted male thumb (prevents backward finger hyperextension).
    static final double[] WRAP_F1_A_TOMB = {-15.0, 95.0};
    static final double WRAP_F1_B_TOMB = 24.0;
    static final double[] WRAP_F0_A_TOMB = {-45.0, 55.0};
    static final double WRAP_F0_B_TOMB = 35.0;
    private static final double[] WRAP_F1_A_RIGHT = {-15.0, 95.0};
    private static final double WRAP_F1_B_RIGHT = 20.0;
    private static final double[] WRAP_F0_A_RIGHT = {-45.0, 55.0};
    private static final double WRAP_F0_B_RIGHT = 32.0;
    private static final double[] WRAP_F0_A_RIGHT_NECK = {-105.0, 55.0};
    private static final double WRAP_F0_B_RIGHT_NECK = 45.0;

    // Measured skin samples from Tomb's Player Body 42.13 MaleBody.fbx and FemaleBody.fbx (assets/finger_wrap.json).
    // Shape: [body=1][lane][sample]{x, y, z, isTip} in bone space (cm; left hand; mirrored on Y for right hand).
    static final double[][][][] TOMB_SKIN_FINGERS_M = {{
        {{3.9186, -4.4610, -0.8268, 1.0}, {4.1957, -4.1101, -0.7357, 1.0}, {4.4064, -4.9006, -0.4494, 1.0},
         {4.6032, -4.5010, 0.6524, 1.0}, {4.7251, -4.0373, 0.4455, 1.0}, {4.9488, -4.3457, 0.0845, 1.0},
         {1.5584, -4.1549, 0.2224, 0.0}, {2.6410, -4.4134, 0.5891, 0.0}, {3.5653, -4.3114, 0.9531, 0.0}},
        {{4.8456, -1.4038, 1.8612, 1.0}, {5.1180, -0.3308, 1.3896, 1.0}, {5.3809, -0.7365, 0.4935, 1.0},
         {5.6526, -0.7678, 0.6661, 1.0}, {5.7676, -1.1015, 0.5525, 1.0}, {5.9893, -1.1033, 0.6978, 1.0},
         {2.3995, -1.1064, 0.9784, 0.0}, {3.3387, -1.0851, 1.3623, 0.0}, {4.6512, -1.3014, 1.9621, 0.0}},
        {{3.9834, 1.1597, 1.0413, 1.0}, {4.2653, 2.6497, 1.3014, 1.0}, {4.4896, 1.2949, 1.6780, 1.0},
         {4.6941, 2.0974, 2.0802, 1.0}, {4.8237, 1.5702, 1.5760, 1.0}, {5.0129, 1.9093, 1.7675, 1.0},
         {1.6814, 1.7593, 1.8071, 0.0}, {2.7713, 1.9477, 2.1522, 0.0}, {3.2777, 1.6613, 2.3903, 0.0}},
        {{2.6546, 4.0355, 3.9949, 1.0}, {2.8406, 3.1614, 3.0068, 1.0}, {2.9194, 4.1814, 3.8872, 1.0},
         {3.0155, 4.0782, 2.9375, 1.0}, {3.1244, 4.1669, 3.1951, 1.0}, {3.3577, 3.9838, 3.0456, 1.0},
         {1.0911, 3.7272, 3.6978, 0.0}, {1.6399, 3.6828, 4.0193, 0.0}, {1.9421, 3.6775, 4.0574, 0.0}}
    }};

    static final double[][][][] TOMB_SKIN_THUMB_M = {{
        {{4.8122, -4.9882, 1.5980, 1.0}, {5.1401, -4.4489, 0.9265, 1.0}, {5.4893, -3.9300, 0.6436, 1.0},
         {5.7261, -4.3641, 1.6164, 1.0}, {5.8605, -3.2952, 1.1661, 1.0}, {5.9977, -3.7657, 1.3901, 1.0},
         {1.8213, -3.8036, 1.8497, 0.0}, {3.4787, -3.6157, 2.1375, 0.0}, {4.1779, -4.0721, 2.2524, 0.0}}
    }};

    static final double[][][][] TOMB_SKIN_FINGERS_F = {{
        {{3.0811, -3.1222, 1.0275, 1.0}, {3.3174, -2.8621, -0.0263, 1.0}, {3.4713, -2.9995, 0.0566, 1.0},
         {3.6510, -3.2676, 0.3345, 1.0}, {3.7200, -3.3394, 0.6321, 1.0}, {3.9347, -3.0019, 0.5360, 1.0},
         {1.3596, -2.9872, 0.7376, 0.0}, {2.0473, -2.8108, 0.8548, 0.0}, {2.3755, -3.0501, 1.0340, 0.0}},
        {{4.0453, -1.3288, 0.4134, 1.0}, {4.2514, -0.0337, 0.6789, 1.0}, {4.4904, -1.1893, 0.3261, 1.0},
         {4.6641, -0.1600, 0.9330, 1.0}, {4.8179, -0.4048, 0.4490, 1.0}, {5.1070, -0.6908, 0.8616, 1.0},
         {1.8103, -0.5814, 0.7549, 0.0}, {2.9420, -0.8142, 1.0041, 0.0}, {3.6489, -0.5122, 1.1686, 0.0}},
        {{3.2929, 1.1326, 1.9699, 1.0}, {3.4414, 1.9758, 1.4622, 1.0}, {3.6701, 1.2637, 2.2147, 1.0},
         {3.7984, 1.7528, 2.0340, 1.0}, {3.9494, 1.6331, 1.7021, 1.0}, {4.1675, 1.3084, 1.8402, 1.0},
         {1.4152, 1.4603, 1.3774, 0.0}, {2.3963, 1.4396, 1.6941, 0.0}, {3.2356, 1.5070, 1.9789, 0.0}},
        {{2.1730, 3.6369, 2.7598, 1.0}, {2.2500, 3.5757, 2.7340, 1.0}, {2.3113, 2.5815, 2.5789, 1.0},
         {2.4278, 3.0323, 3.1240, 1.0}, {2.5638, 2.7808, 2.8446, 1.0}, {2.7796, 3.0027, 2.9726, 1.0},
         {0.9426, 3.0674, 2.7804, 0.0}, {1.5528, 3.1684, 2.9598, 0.0}, {2.0347, 2.9513, 3.1949, 0.0}}
    }};

    static final double[][][][] TOMB_SKIN_THUMB_F = {{
        {{3.1472, -1.0323, 1.0371, 1.0}, {3.4480, -1.1456, -0.3583, 1.0}, {3.6946, -0.8278, 0.8358, 1.0},
         {3.8936, -0.7566, 0.6031, 1.0}, {4.1876, -1.4955, 0.6515, 1.0}, {4.3947, -1.1891, 0.0229, 1.0},
         {-0.2743, -1.9013, 1.4261, 0.0}, {0.6687, -1.8720, 1.2339, 0.0}, {2.3607, -1.2413, 1.2553, 0.0}}
    }};

    // Bind-pose local rotations for left/right finger fallback when FpPose family rests are absent.
    private static final double[] BIND_LF0 = FpPose.HARRIES_BIND_LF0.clone();
    private static final double[] BIND_LF1 = FpPose.HARRIES_BIND_LF1.clone();
    private static final double[] BIND_RF0 = mirrorBone3(FpPose.HARRIES_BIND_LF0);
    private static final double[] BIND_RF1 = mirrorBone3(FpPose.HARRIES_BIND_LF1);

    private TombHandFit() {
    }

    /** Cached per-request Tomb and class-wide geometry extensions parsed lazily from GripIK.Request.source. */
    static final class TombExtra {
        final double[][] tombHg, tombHgShift, tombFpFingers, tombFpHands;
        final GripIK.Wrap rWrap, lWrap;
        final boolean rNeck;
        final double[] rFrameInv;
        final double[] drumBox;
        final double[] stockButt;
        final boolean noButt;
        final double[] rWrapState = new double[GripIK.WRAP_STATE];
        final double[] lWrapState = new double[GripIK.WRAP_STATE];

        TombExtra(KahluaTable src) {
            if (src == null) {
                this.tombHg = null;
                this.tombHgShift = null;
                this.tombFpFingers = null;
                this.tombFpHands = null;
                this.rWrap = null;
                this.lWrap = null;
                this.rNeck = false;
                this.rFrameInv = null;
                this.drumBox = null;
                this.stockButt = null;
                this.noButt = false;
                return;
            }
            this.tombHg = GripIK.handgunFingers(src.rawget("tombFingers"));
            this.tombHgShift = GripIK.handgunRows(src.rawget("tombShift"), 2, 3);
            this.tombFpFingers = GripIK.handgunFingers(src.rawget("tombFpFingers"));
            this.tombFpHands = parseHands24(src.rawget("tombFpHands"));
            this.drumBox = GripIK.obstacle(src.rawget("drumBox"));
            this.stockButt = GripIK.vec3(src.rawget("stockButt"));
            this.noButt = Boolean.TRUE.equals(src.rawget("noButt"));
            this.lWrap = GripIK.wrap(src.rawget("lWrap"));
            GripIK.Wrap rw = null;
            boolean neck = false;
            double[] fi = null;
            Object rwo = src.rawget("rWrap");
            if (rwo instanceof KahluaTable rt) {
                rw = GripIK.wrap(rt.rawget("sections"));
                neck = Boolean.TRUE.equals(rt.rawget("neck"));
                double[] fr = parseMat12(rt.rawget("frame"));
                if (fr != null) {
                    fi = GripIK.inverse(fr);
                }
            }
            this.rWrap = rw;
            this.rNeck = neck;
            this.rFrameInv = fi;
        }
    }

    static TombExtra extraOf(GripIK.Request r) {
        if (r == null) {
            return null;
        }
        TombExtra e = EXTRAS.get(r);
        if (e == null) {
            e = new TombExtra(r.source);
            EXTRAS.put(r, e);
        }
        return e;
    }

    private static double[] parseMat12(Object value) {
        if (!(value instanceof KahluaTable t) || t.len() != 12) {
            return null;
        }
        double[] out = new double[16];
        for (int i = 0; i < 12; i++) {
            if (!(t.rawget(i + 1) instanceof Number n) || !Double.isFinite(n.doubleValue())) {
                return null;
            }
            out[i] = n.doubleValue();
        }
        out[15] = 1.0;
        return out;
    }

    private static double[][] parseHands24(Object value) {
        if (!(value instanceof KahluaTable t) || t.len() != 24) {
            return null;
        }
        double[][] out = new double[2][16];
        for (int side = 0; side < 2; side++) {
            for (int i = 0; i < 12; i++) {
                if (!(t.rawget(side * 12 + i + 1) instanceof Number n) || !Double.isFinite(n.doubleValue())) {
                    return null;
                }
                out[side][i] = n.doubleValue();
            }
            out[side][15] = 1.0;
        }
        return out;
    }

    private static double[] mirrorBone3(double[] r) {
        // Mirror left-hand bone local rotation onto right hand (negate Y axis: S = diag(1, -1, 1)).
        return new double[] {
            r[0], -r[1], r[2],
            -r[3], r[4], -r[5],
            r[6], -r[7], r[8]
        };
    }

    /** Detects whether Tomb's Player Body is active on this character: 0 = non-Tomb, 1 = TombM, 2 = TombF. */
    public static int detectBody(IsoGameCharacter c, AnimationPlayer ap, SkinningData sd) {
        int forced = forceBody;
        if (forced >= 0 && forced <= 2) {
            return forced;
        }
        boolean female = c != null && c.isFemale();
        if (hasTombMeshPath(c, ap)) {
            return female ? 2 : 1;
        }
        if (sd != null) {
            Integer cached = BODY_CACHE.get(sd);
            if (cached == null) {
                int bones = sd.numBones();
                boolean noBackpack = GripIK.index(sd, "Bip01_BackPack") < 0;
                boolean hasToes = GripIK.index(sd, "Bip01_L_Toe0") >= 0 && GripIK.index(sd, "Bip01_R_Toe0") >= 0;
                // Tomb 42.13 MaleBody.fbx has 27 bones omitting Bip01_BackPack; FemaleBody.fbx has 30 bones with Toe0.
                int det = (bones == 27 && noBackpack) ? 1 : ((bones == 30 && hasToes) ? 2 : 0);
                BODY_CACHE.put(sd, det);
                cached = det;
            }
            if (cached > 0) {
                return female ? 2 : 1;
            }
        }
        if (isTombModActive()) {
            return female ? 2 : 1;
        }
        return 0;
    }

    private static boolean isTombModActive() {
        long now = System.nanoTime();
        if (modActiveAt != 0L && now - modActiveAt < MOD_ACTIVE_TTL_NS) {
            return modActiveValue;
        }
        boolean found = false;
        try {
            ZomboidFileSystem zfs = ZomboidFileSystem.instance;
            if (zfs != null) {
                List<String> mods = zfs.getModIDs();
                if (mods != null && !mods.isEmpty()) {
                    for (String id : mods) {
                        if (id != null && id.toLowerCase(java.util.Locale.ROOT).contains("tombbody")) {
                            found = true;
                            break;
                        }
                    }
                }
            }
        } catch (Throwable ignored) {
        }
        modActiveValue = found;
        modActiveAt = now;
        return found;
    }

    private static boolean hasTombMeshPath(IsoGameCharacter c, AnimationPlayer ap) {
        try {
            if (c instanceof IHumanVisual ihv) {
                HumanVisual hv = ihv.getHumanVisual();
                if (hv != null && hv.getModel() != null && hv.getModel().mesh != null) {
                    String p = hv.getModel().mesh.fullPath;
                    if (p != null) {
                        String lp = p.toLowerCase(java.util.Locale.ROOT);
                        if (lp.contains("tomb") || lp.contains("3429790870")) {
                            return true;
                        }
                    }
                }
            }
        } catch (Throwable ignored) {
        }
        try {
            if (ap != null) {
                Method m = ap.getClass().getMethod("getModelInstance");
                Object mi = m.invoke(ap);
                if (mi instanceof ModelInstance inst && inst.model != null && inst.model.mesh != null) {
                    String p = inst.model.mesh.fullPath;
                    if (p != null) {
                        String lp = p.toLowerCase(java.util.Locale.ROOT);
                        return lp.contains("tomb") || lp.contains("3429790870");
                    }
                }
            }
        } catch (Throwable ignored) {
        }
        return false;
    }

    /** Sets the thread-local TombBody state for nested GripIK.wrapFingers calls; returns previous state. */
    static int enterBody(IsoGameCharacter c, AnimationPlayer ap, SkinningData sd) {
        int prev = ACTIVE_TOMB.get();
        ACTIVE_TOMB.set(enabled ? detectBody(c, ap, sd) : 0);
        return prev;
    }

    static void exitBody(int prev) {
        ACTIVE_TOMB.set(prev);
    }

    /**
     * Delegate called at the top of GripIK.wrapFingers: when TombBody is active, fits Finger0 and Finger1
     * against the sex-matched TombBody 42.13 skin sample set with wider curl/thumb ranges; returns null
     * for non-Tomb bodies so vanilla/DesireNaturalHD execute GripIK's existing path unchanged.
     */
    static double[][] wrapIfTomb(double[] hand, double[][] t, double[][] rest, boolean mirror,
                                 GripIK.Wrap w, double[] state, long t0) {
        if (!enabled) {
            return null;
        }
        int tomb = ACTIVE_TOMB.get();
        if (tomb <= 0) {
            return null;
        }
        double[][][][] thumbSkin = tomb == 2 ? TOMB_SKIN_THUMB_F : TOMB_SKIN_THUMB_M;
        double[][][][] fingerSkin = tomb == 2 ? TOMB_SKIN_FINGERS_F : TOMB_SKIN_FINGERS_M;
        double[][] res = wrapWithSkin(hand, t, rest, mirror, w, state, t0,
                thumbSkin, fingerSkin, WRAP_F0_A_TOMB, WRAP_F0_B_TOMB, WRAP_F1_A_TOMB, WRAP_F1_B_TOMB, false, null);
        tombWrapFits++;
        return res;
    }

    private static double[][] wrapWithSkin(double[] hand, double[][] t, double[][] rest, boolean mirror,
                                           GripIK.Wrap w, double[] state, long t0,
                                           double[][][][] thumbSkin, double[][][][] fingerSkin,
                                           double[] f0A, double f0B, double[] f1A, double f1B,
                                           boolean receiverBarrier, double[] propFromWrap) {
        boolean fresh = state[4] != 0 && t0 - (long) state[4] < GripIK.HOLD_RESET_NS;
        double step = fresh ? GripIK.WRAP_SPEED * Math.min(0.1, (t0 - (long) state[4]) / 1e9) : Double.POSITIVE_INFINITY;
        boolean still = fresh;
        for (int i = 0; i < 12; i++) {
            still &= Math.abs(hand[i] - state[5 + i]) <= (i % 4 == 3 ? GripIK.WRAP_STILL_POS : GripIK.WRAP_STILL_ROT);
        }
        for (int k = 0; k < 2; k++) {
            for (int i = 0; i < 9; i++) {
                still &= Math.abs(rest[k][i] - state[22 + k * 9 + i]) <= GripIK.WRAP_STILL_ROT;
            }
        }
        boolean fit = !still && (!fresh || t0 - (long) state[21] >= GripIK.WRAP_FIT_NS);
        double[][] out = new double[2][];
        for (int k = 0; k < 2; k++) {
            double[] axis1 = k == 0 ? GripIK.WRAP_F0_AXIS1 : GripIK.WRAP_F1_AXIS1;
            double[][][][] skin = k == 0 ? thumbSkin : fingerSkin;
            double[] aRange = k == 0 ? f0A : f1A;
            double bMax = k == 0 ? f0B : f1B;
            if (fit) {
                double[] prev = fresh ? new double[] {state[2 * k], state[2 * k + 1]} : null;
                double[] target = (receiverBarrier && k == 0)
                        ? wrapFitRightThumbBarrier(hand, t[k], rest[k], skin, mirror, w, axis1, aRange, bMax, prev, propFromWrap)
                        : GripIK.wrapFit(hand, t[k], rest[k], skin, mirror, w, axis1, aRange, bMax, prev);
                state[17 + 2 * k] = target[0];
                state[18 + 2 * k] = target[1];
            }
            for (int j = 0; j < 2; j++) {
                double goal = state[17 + 2 * k + j];
                state[2 * k + j] = fresh ? state[2 * k + j] + Math.max(-step, Math.min(step, goal - state[2 * k + j])) : goal;
            }
            out[k] = GripIK.wrapRotation(rest[k], axis1, state[2 * k], state[2 * k + 1]);
        }
        state[4] = t0;
        if (fit) {
            System.arraycopy(hand, 0, state, 5, 12);
            for (int k = 0; k < 2; k++) {
                System.arraycopy(rest[k], 0, state, 22 + k * 9, 9);
            }
            state[21] = t0;
        }
        return out;
    }

    /**
     * Right-thumb wrap solver for straight/hunting stocks and narrow receivers: prevents thumb skin from
     * piercing left across the weapon centerline (+X > +0.3 cm above Z = -4 cm) while seating cleanly on the comb.
     */
    private static double[] wrapFitRightThumbBarrier(double[] hand, double[] t, double[] rest, double[][][][] skin,
                                                     boolean mirror, GripIK.Wrap w, double[] axis1,
                                                     double[] aRange, double bMax, double[] prev, double[] propFromWrap) {
        double[] best = {Double.POSITIVE_INFINITY, 0, 0};
        for (double a = aRange[0]; a <= aRange[1] + 1e-9; a += GripIK.WRAP_COARSE) {
            for (double b = -bMax; b <= bMax + 1e-9; b += GripIK.WRAP_COARSE) {
                tryRightThumb(best, hand, t, rest, skin, mirror, w, axis1, a, b, prev, propFromWrap);
            }
        }
        double span = GripIK.WRAP_COARSE;
        for (double step : GripIK.WRAP_LEVELS) {
            double a0 = best[1], b0 = best[2];
            for (double a = a0 - span + step; a < a0 + span - 1e-9; a += step) {
                for (double b = b0 - span + step; b < b0 + span - 1e-9; b += step) {
                    if (a >= aRange[0] && a <= aRange[1] && Math.abs(b) <= bMax) {
                        tryRightThumb(best, hand, t, rest, skin, mirror, w, axis1, a, b, prev, propFromWrap);
                    }
                }
            }
            span = step;
        }
        return new double[] {best[1], best[2]};
    }

    private static void tryRightThumb(double[] best, double[] hand, double[] t, double[] rest, double[][][][] skin,
                                      boolean mirror, GripIK.Wrap w, double[] axis1, double a, double b,
                                      double[] prev, double[] propFromWrap) {
        double[] r = GripIK.wrapRotation(rest, axis1, a, b);
        double reg = GripIK.WRAP_REG * (a * a + b * b) / 100.0;
        double hold = prev == null ? 0.0 : GripIK.WRAP_HOLD * ((a - prev[0]) * (a - prev[0]) + (b - prev[1]) * (b - prev[1])) / 100.0;
        double c = GripIK.wrapCost(hand, t, r, skin, mirror, w, reg, hold, prev != null, best[0]) + reg + hold;
        if (c >= best[0]) {
            return;
        }
        double barrier = 0.0;
        int n = 0;
        for (double[][][] lanes : skin) {
            for (double[][] lane : lanes) {
                for (double[] p : lane) {
                    double px = p[0] * CM, py = (mirror ? -p[1] : p[1]) * CM, pz = p[2] * CM;
                    double hx = t[0] + r[0] * px + r[1] * py + r[2] * pz;
                    double hy = t[1] + r[3] * px + r[4] * py + r[5] * pz;
                    double hz = t[2] + r[6] * px + r[7] * py + r[8] * pz;
                    double wx = hand[0] * hx + hand[1] * hy + hand[2] * hz + hand[3];
                    double wy = hand[4] * hx + hand[5] * hy + hand[6] * hz + hand[7];
                    double wz = hand[8] * hx + hand[9] * hy + hand[10] * hz + hand[11];
                    double qx = propFromWrap == null ? wx : propFromWrap[0] * wx + propFromWrap[1] * wy + propFromWrap[2] * wz + propFromWrap[3];
                    double qz = propFromWrap == null ? wz : propFromWrap[8] * wx + propFromWrap[9] * wy + propFromWrap[10] * wz + propFromWrap[11];
                    // In unrolled rifle Prop1 space, +X is shooter's left; keep right thumb strictly on the right side
                    // along the full sloping straight-stock wrist and receiver left wall.
                    if (qz > -14.0 * CM) {
                        double over = qx / CM + 1.0;
                        if (over > 0.0) {
                            barrier += over * over;
                        }
                    }
                    n++;
                }
            }
        }
        if (n > 0) {
            c += 220.0 * (barrier / n);
        }
        if (c < best[0]) {
            best[0] = c;
            best[1] = a;
            best[2] = b;
        }
    }

    /**
     * Unified model-space refinement pass called in GripIK.onModel after FpPose/PanicSway/check/seatYielded
     * and immediately before ArmNatural.onModel.
     */
    public static void onModel(Object self) {
        if (!enabled || !(self instanceof AnimationPlayer ap) || ap.parentPlayer != null) {
            return;
        }
        IsoGameCharacter c = ap.getIsoGameCharacter();
        if (c == null || c.isDead()) {
            return;
        }
        GripIK.Request gr = GripIK.requests.get(c);
        FpPose.Request fpr = FpPose.requests.get(c);
        if (gr == null && fpr == null) {
            return;
        }
        long t0 = System.nanoTime();
        calls++;
        try {
            applyModel(ap, c, gr, fpr, t0);
        } catch (Throwable e) {
            errors++;
            lastError = e.toString();
        } finally {
            nanos += System.nanoTime() - t0;
        }
    }

    private static void applyModel(AnimationPlayer ap, IsoGameCharacter c, GripIK.Request gr, FpPose.Request fpr, long t0) {
        if (AnimOptOut.blocks(ap) || AnimOptOut.yielded(c)) {
            return;
        }
        if (c.isPerformingShoveAnimation() || c.isClimbing() || c.getVehicle() != null) {
            return;
        }
        if (c.getVariableBoolean("isLoading") || c.getVariableBoolean("isRacking")
                || c.getVariableBoolean("isUnloading") || c.getVariableBoolean("TWMagCheck")
                || c.getVariableBoolean("TWMagDrop") || c.getVariableBoolean("TWWeaponInspect")
                || c.getVariableBoolean("TWChamberCheck") || c.getVariableBoolean("TWFiremodeSwitch")
                || GripIK.mags.get(c) != null) {
            return;
        }
        double[][][] holder = new double[1][][];
        FpPose.Skeleton s = FpPose.readSkeletonAndModel(ap, holder);
        if (s == null) {
            return;
        }
        double[][] model = holder[0];
        SkinningData sd = ap.getSkinningData();
        int tomb = detectBody(c, ap, sd);
        TombExtra extra = extraOf(gr);
        boolean female = c.isFemale();
        int view = AnimOptOut.view();
        boolean fp = fpr != null && fpr.fpW > 0.5 && (view == 1 || fpr.fpW > 0.99);
        double adsW = (fp && fpr != null) ? GripIK.clamp(Math.max(fpr.ads, fpr.handoffW > 1e-4 ? fpr.handoffAds : 0.0)) : 0.0;
        boolean aiming = c.isAiming() || (fpr != null && fpr.aiming);
        boolean seated = GripIK.isSeated(c);
        boolean handgun = (fpr != null && fpr.handgun) || (gr != null && gr.hg != null);
        boolean actionBusy = (fpr != null && fpr.actionW > 0.15) || (gr != null && gr.acting && GripIK.ownActionTrackWeight(ap) > 0.05);
        boolean launcherGrip = fpr != null && (fpr.triggerGrip != null || fpr.launcherHold != null);
        InventoryItem offhand = fpr != null ? FpPose.offhandItem(c, fpr) : null;
        if (offhand == null) {
            InventoryItem sec = c.getSecondaryHandItem();
            if (sec != null && sec != c.getPrimaryHandItem()) {
                offhand = sec;
            }
        }
        boolean offhandTorch = handgun && offhand != null && FpPose.isConeTorch(offhand) && s.prop2 >= 0 && s.prop2 < s.n;

        double[][] next = new double[s.n][];
        boolean[] driver = new boolean[s.n];
        boolean dirty = false;

        // Track current working transforms for P1, HR, HL so successive passes compose cleanly.
        double[] P = model[s.prop].clone();
        double[] HR = model[s.rh].clone();
        double[] HL = model[s.lh].clone();
        boolean movedP = false, movedR = false, movedL = false;
        double[] prefPoleL = null, prefPoleR = null;

        // Pass A: Stocked handguns (APB, APS, GLOCK17/18C with attached unfolded mod_stock) carbine shoulder pocket.
        if (handgun && extra != null && extra.stockButt != null && !offhandTorch && !actionBusy) {
            if (seated) {
                double[][] sitPose = computeSeatedStockedPistolPose(model, s, P, HR, HL, extra.stockButt);
                if (sitPose != null) {
                    P = sitPose[0];
                    HR = sitPose[1];
                    HL = sitPose[2];
                    prefPoleR = sitPose[3];
                    movedP = movedR = true;
                    if (gr != null && gr.hgW != null && gr.hgW[0] > 0.1) {
                        movedL = true;
                    }
                    stockAdjusts++;
                }
            } else {
                double[] shift = computeStockedPistolShift(model, s, P, HR, extra.stockButt, false, fp, aiming, adsW);
                if (shift != null) {
                    translate(P, shift);
                    translate(HR, shift);
                    translate(HL, shift);
                    // Bias right elbow pole slightly low/outward so the forearm clears the wire stock rods
                    // without detaching the right palm from the pistol grip.
                    prefPoleR = GripIK.normalize(GripIK.rot(P, new double[] {0.55, -0.20, 0.81}));
                    movedP = movedR = movedL = true;
                    stockAdjusts++;
                }
            }
        }

        // Pass B1: TombBody long-gun buttstock shoulder pocket (prevent buttstock poking behind deltoid/shoulder).
        if (tomb > 0 && !handgun && gr != null && extra != null && !extra.noButt && aiming && !fp && !actionBusy && gr.p.length >= 22 && gr.p[18] > 0.5) {
            double[] buttLocal = {gr.p[19], gr.p[20], gr.p[21]};
            double[] shift = computeTombButtPocketShift(model, s, P, buttLocal);
            if (shift != null) {
                translate(P, shift);
                translate(HR, shift);
                translate(HL, shift);
                movedP = movedR = movedL = true;
            }
        }

        // Pass B2: Stockless long guns (e.g. sawed-off double barrel) Aim forward eye/cheek standoff.
        if (!handgun && extra != null && extra.noButt && aiming && !fp && !actionBusy) {
            double[] breechLocal = gr != null && gr.right != null ? gr.right : new double[] {0, 0, 0};
            double[] shift = computeStocklessAimStandoff(model, s, P, breechLocal);
            if (shift != null) {
                translate(P, shift);
                translate(HR, shift);
                translate(HL, shift);
                movedP = movedR = movedL = true;
            }
        }

        // Pass C: Dynamic wide drum-magazine clearance (chest/bust + left wrist/forearm across all drum-capable weapons).
        if (extra != null && extra.drumBox != null && !actionBusy) {
            double[] bustShift = computeDrumChestClearance(model, s, P, extra.drumBox, female, tomb, fp, adsW);
            if (bustShift != null) {
                translate(P, bustShift);
                translate(HR, bustShift);
                translate(HL, bustShift);
                movedP = movedR = movedL = true;
                drumAdjusts++;
            }
            if (!offhandTorch && !handgun) {
                double[] wristShift = computeDrumWristClearance(model, s, P, HL, extra.drumBox, female, tomb, fp && !aiming);
                if (wristShift != null) {
                    translate(HL, wristShift);
                    // Bias left elbow outward (weapon +X = left side) clear of the drum/belt-box flank.
                    prefPoleL = GripIK.normalize(GripIK.rot(P, new double[] {1.0, 0.0, -0.4}));
                    movedL = true;
                    drumAdjusts++;
                }
            }
        }

        // Pass D: TombBody sex-matched handgun calibration (all 28 handguns, FP & Iso/TP).
        double[][] tombHandgunFingers = null;
        double[] tombHgWeights = null;
        if (tomb > 0 && handgun && gr != null && extra != null && extra.tombHg != null && !offhandTorch && !actionBusy) {
            if (fp && extra.tombFpHands != null && extra.tombFpFingers != null && fpr != null && fpr.hgHands != null) {
                double fpW = GripIK.clamp(fpr.fpW);
                double wL = offhand == null ? GripIK.clamp(fpW * fpr.hgW[0]) : 0.0;
                double wR = GripIK.clamp(fpW * fpr.hgW[1]);
                if (wL > 1e-4 || wR > 1e-4) {
                    // Preserve patrol/hip handDelta relative to vanilla FP pose and blend smoothly by fpW * hgW.
                    double[] invP = GripIK.inverse(P);
                    if (wL > 1e-4) {
                        double[] dL = GripIK.mulNew(GripIK.inverse(fpr.hgHands[0]), extra.tombFpHands[0]);
                        double[] curLocalL = GripIK.mulNew(invP, HL);
                        double[] targetLocalL = GripIK.mulNew(curLocalL, dL);
                        HL = GripIK.mulNew(P, wL >= 1.0 - 1e-4 ? targetLocalL : FpPose.interp(curLocalL, targetLocalL, wL));
                        movedL = true;
                    }
                    if (wR > 1e-4) {
                        double[] dR = GripIK.mulNew(GripIK.inverse(fpr.hgHands[1]), extra.tombFpHands[1]);
                        double[] curLocalR = GripIK.mulNew(invP, HR);
                        double[] targetLocalR = GripIK.mulNew(curLocalR, dR);
                        HR = GripIK.mulNew(P, wR >= 1.0 - 1e-4 ? targetLocalR : FpPose.interp(curLocalR, targetLocalR, wR));
                        movedR = true;
                    }
                    tombHandgunFingers = extra.tombFpFingers;
                    tombHgWeights = new double[] {wL, wR};
                    pistolFits++;
                }
            } else if (!fp && extra.tombHgShift != null && gr.hgShift != null) {
                double wL = offhand == null ? GripIK.clamp(gr.hgW[0]) : 0.0;
                double wR = GripIK.clamp(gr.hgW[1]);
                if (wL > 0.05) {
                    double[] dl = {
                        (extra.tombHgShift[0][0] - gr.hgShift[0][0]) * wL,
                        (extra.tombHgShift[0][1] - gr.hgShift[0][1]) * wL,
                        (extra.tombHgShift[0][2] - gr.hgShift[0][2]) * wL
                    };
                    translate(HL, GripIK.rot(P, dl));
                    movedL = true;
                }
                if (wR > 0.05) {
                    double[] dr = {
                        -(extra.tombHgShift[1][0] - gr.hgShift[1][0]) * wR,
                        -(extra.tombHgShift[1][1] - gr.hgShift[1][1]) * wR,
                        -(extra.tombHgShift[1][2] - gr.hgShift[1][2]) * wR
                    };
                    // Shooting hand shift moves the weapon oppositely under HR (matching GripIK.apply convention).
                    double[] wMove = GripIK.rot(P, dr);
                    translate(P, wMove);
                    if (wL > 0.05) {
                        translate(HL, wMove);
                    }
                    movedP = true;
                }
                tombHandgunFingers = extra.tombHg;
                tombHgWeights = new double[] {wL, wR};
                pistolFits++;
            }
        }

        // Pass F: TorchAim Harries wrist-back anchor lock (FP & TP) and Iso Aim AngleHead/HandTorch refinement.
        double[] p2Local = null;
        double[][] torchFingers = null;
        double torchFingerW = 0.0;
        if (offhandTorch && !actionBusy && !seated && !c.isSprinting()) {
            String mask = FpPose.secondaryMaskValue(offhand);
            if (fp) {
                double tw = (!FpPose.qaLegacyTorchFp && fpr != null) ? GripIK.clamp(fpr.fpW * fpr.torchOffhandW) : 0.0;
                if (tw > 1e-4) {
                    double[][] res = computeHarriesLock(model, s, P, HR, offhand, mask, tomb, female, aiming);
                    if (res != null) {
                        HL = tw >= 1.0 - 1e-4 ? res[0] : FpPose.interp(HL, res[0], tw);
                        p2Local = FpPose.harriesTLhP2(offhand, mask);
                        prefPoleL = res[2];
                        movedL = true;
                        torchFingers = FpPose.harriesFingers(offhand, mask, female);
                        torchFingerW = tw;
                        torchAdjusts++;
                    }
                }
            } else if (view == 2) {
                // Viewpoint TP: lock Harries only when aiming or standing ready (never override Walk/Run/Sprint/Sit).
                if (aiming || (!c.isRunning() && !c.isMoving())) {
                    double[][] res = computeHarriesLock(model, s, P, HR, offhand, mask, tomb, female, aiming);
                    if (res != null) {
                        HL = res[0];
                        p2Local = FpPose.harriesTLhP2(offhand, mask);
                        prefPoleL = res[2];
                        movedL = true;
                        torchFingers = FpPose.harriesFingers(offhand, mask, female);
                        torchFingerW = 1.0;
                        torchAdjusts++;
                    }
                }
            } else if (aiming) {
                // Isometric Aim only (idle/walk clips stay untouched):
                // - AngleHead: keep clip's side hold shifted clear of slide (+X/+Z) + curled Harries fingers.
                // - Compact axial torches (HandTorch/PenLight/Crafted): brace cleanly under right wrist in Harries hold
                //   (level 0 deg beam + closed fist) instead of vanilla's downward-pitched top-claw pose.
                // - Large lanterns (Base.Torch): keep natural low/side clip hold with clip-matched finger curl.
                if (FpPose.isAngleTorchMask(mask)) {
                    torchFingers = isoTorchFingers(model, s, offhand, mask, female);
                    torchFingerW = 1.0;
                    double[][] isoRes = computeIsoAngleHeadClear(model, s, P, HR, HL, offhand, mask);
                    if (isoRes != null) {
                        HL = isoRes[0];
                        p2Local = isoRes[2];
                        movedL = true;
                    }
                } else if (FpPose.torchGripProfile(offhand, mask) != FpPose.TORCH_PROFILE_LANTERN) {
                    double[][] res = computeHarriesLock(model, s, P, HR, offhand, mask, tomb, female, true);
                    if (res != null) {
                        HL = res[0];
                        p2Local = FpPose.harriesTLhP2(offhand, mask);
                        prefPoleL = res[2];
                        movedL = true;
                        torchFingers = FpPose.harriesFingers(offhand, mask, female);
                        torchFingerW = 1.0;
                    }
                } else {
                    torchFingers = isoTorchFingers(model, s, offhand, mask, female);
                    torchFingerW = 1.0;
                }
                torchAdjusts++;
            }
        }

        // Re-solve any moved arm chains cleanly (no bone stretch) before ArmNatural rebuilds elbow hinge & twist.
        if (movedP) {
            next[s.prop] = P;
            driver[s.prop] = true;
            dirty = true;
        }
        if (movedR) {
            double[] uan = new double[16], fan = new double[16], hn = new double[16];
            GripIK.solveArm(model[s.rua], model[s.rfa], model[s.rh], HR, uan, fan, hn, prefPoleR, prefPoleR != null ? 0.6 : 0.0);
            next[s.rua] = uan;
            next[s.rfa] = fan;
            next[s.rh] = hn;
            driver[s.rua] = driver[s.rfa] = driver[s.rh] = true;
            ArmNatural.solved(c, 1, GripIK.armPole(model[s.rua], model[s.rfa], hn, prefPoleR, prefPoleR != null ? 0.6 : 0.0));
            HR = hn;
            dirty = true;
        }
        if (movedL) {
            double[] uan = new double[16], fan = new double[16], hn = new double[16];
            GripIK.solveArm(model[s.ua], model[s.fa], model[s.lh], HL, uan, fan, hn, prefPoleL, prefPoleL != null ? 0.7 : 0.0);
            next[s.ua] = uan;
            next[s.fa] = fan;
            next[s.lh] = hn;
            driver[s.ua] = driver[s.fa] = driver[s.lh] = true;
            ArmNatural.solved(c, 0, GripIK.armPole(model[s.ua], model[s.fa], hn, prefPoleL, prefPoleL != null ? 0.7 : 0.0));
            HL = hn;
            dirty = true;
        }
        if (p2Local != null && s.prop2 >= 0 && s.prop2 < s.n) {
            // Re-seat Prop2 strictly on the solved HL so it remains glued inside the fist even at reach limit.
            next[s.prop2] = GripIK.mulNew(HL, p2Local);
            driver[s.prop2] = true;
            dirty = true;
        }

        // Write Tomb handgun fingers.
        if (tombHandgunFingers != null && tombHgWeights != null) {
            int[][] fBones = {{s.lf0, s.lf1}, {s.rf0, s.rf1}};
            int[] hBones = {s.lh, s.rh};
            double[][] hNow = {HL, HR};
            for (int side = 0; side < 2; side++) {
                double w = tombHgWeights[side];
                if (w <= 1e-4) {
                    continue;
                }
                for (int k = 0; k < 2; k++) {
                    int b = fBones[side][k];
                    if (b >= 0 && b < s.n) {
                        next[b] = FpPose.finger(model[hBones[side]], model[b], hNow[side], rot4(tombHandgunFingers[side * 2 + k]), w);
                        driver[b] = true;
                        dirty = true;
                    }
                }
            }
        }

        // Write TorchAim curled left fingers.
        if (torchFingers != null && torchFingerW > 1e-4) {
            int[] lf = {s.lf0, s.lf1};
            for (int k = 0; k < 2; k++) {
                if (lf[k] >= 0 && lf[k] < s.n) {
                    next[lf[k]] = FpPose.finger(model[s.lh], model[lf[k]], HL, rot4(torchFingers[k]), torchFingerW);
                    driver[lf[k]] = true;
                    dirty = true;
                }
            }
        }

        // Pass E1: Wrap Tomb left fingers when left hand shifted on gr.wrap OR on integral-forend weapons (extra.lWrap).
        if (tomb > 0 && !handgun && !offhandTorch && !launcherGrip && gr != null && !actionBusy
                && s.lf0 >= 0 && s.lf1 >= 0 && s.lf0 < s.n && s.lf1 < s.n) {
            GripIK.Wrap lw = (gr.wrap != null && movedL) ? gr.wrap
                    : (gr.wrap == null && extra != null ? extra.lWrap : null);
            if (lw != null) {
                boolean fromHold = (lw == gr.wrap);
                double[] invLh = GripIK.inverse(model[s.lh]);
                double[][] lt = {
                    GripIK.pos(GripIK.mulNew(invLh, model[s.lf0])),
                    GripIK.pos(GripIK.mulNew(invLh, model[s.lf1]))
                };
                double[][] lRest = (fromHold && gr.hold != null && gr.hold.rest != null)
                        ? new double[][] {gr.hold.rest[0].clone(), gr.hold.rest[1].clone()}
                        : leftRest(female);
                double[] hp = GripIK.mulNew(GripIK.inverse(P), HL);
                double[] hw = (fromHold && gr.hold != null) ? GripIK.mulNew(gr.hold.frameInv, hp) : hp;
                double[][][][] tSkin = tomb == 2 ? TOMB_SKIN_THUMB_F : TOMB_SKIN_THUMB_M;
                double[][][][] fSkin = tomb == 2 ? TOMB_SKIN_FINGERS_F : TOMB_SKIN_FINGERS_M;
                double[] wState = fromHold ? (fp ? gr.fpWrapState : gr.wrapState) : extra.lWrapState;
                double[][] fitted = wrapWithSkin(hw, lt, lRest, false, lw, wState, t0,
                        tSkin, fSkin, WRAP_F0_A_TOMB, WRAP_F0_B_TOMB, WRAP_F1_A_TOMB, WRAP_F1_B_TOMB, false, null);
                next[s.lf0] = FpPose.finger(model[s.lh], model[s.lf0], HL, rot4(fitted[0]), 1.0);
                next[s.lf1] = FpPose.finger(model[s.lh], model[s.lf1], HL, rot4(fitted[1]), 1.0);
                driver[s.lf0] = driver[s.lf1] = true;
                tombWrapFits++;
                dirty = true;
            }
        }

        // Pass E2: Right-hand long-gun finger wrapping (all 134 long guns, skipping standalone/deployed launcher triggerGrip).
        if (!handgun && !launcherGrip && extra != null && extra.rWrap != null && !actionBusy
                && s.rf0 >= 0 && s.rf1 >= 0 && s.rf0 < s.n && s.rf1 < s.n) {
            double[] invRh = GripIK.inverse(model[s.rh]);
            double[][] rt = {
                GripIK.pos(GripIK.mulNew(invRh, model[s.rf0])),
                GripIK.pos(GripIK.mulNew(invRh, model[s.rf1]))
            };
            double[][] rRest = rightRest(female, invRh, model[s.rf0], model[s.rf1]);
            double[] hp = GripIK.mulNew(GripIK.inverse(P), HR);
            double[] hw = extra.rFrameInv != null ? GripIK.mulNew(extra.rFrameInv, hp) : hp;
            double[] propFromWrap = extra.rFrameInv != null ? GripIK.inverse(extra.rFrameInv) : null;
            double[][][][] tSkin = tomb == 2 ? TOMB_SKIN_THUMB_F : (tomb == 1 ? TOMB_SKIN_THUMB_M : GripIK.WRAP_SKIN_THUMB);
            double[][][][] fSkin = tomb == 2 ? TOMB_SKIN_FINGERS_F : (tomb == 1 ? TOMB_SKIN_FINGERS_M : GripIK.WRAP_SKIN_FINGERS);
            double[][] fitted = wrapWithSkin(hw, rt, rRest, true, extra.rWrap, extra.rWrapState, t0,
                    tSkin, fSkin,
                    extra.rNeck ? WRAP_F0_A_RIGHT_NECK : WRAP_F0_A_RIGHT,
                    extra.rNeck ? WRAP_F0_B_RIGHT_NECK : WRAP_F0_B_RIGHT,
                    WRAP_F1_A_RIGHT, WRAP_F1_B_RIGHT,
                    extra.rNeck, propFromWrap);
            next[s.rf0] = FpPose.finger(model[s.rh], model[s.rf0], HR, rot4(fitted[0]), 1.0);
            next[s.rf1] = FpPose.finger(model[s.rh], model[s.rf1], HR, rot4(fitted[1]), 1.0);
            driver[s.rf0] = driver[s.rf1] = true;
            rightWrapFits++;
            dirty = true;
        }

        if (dirty) {
            FpPose.write(ap, s, model, next, driver);
            applied++;
        }
    }

    private static double[][] leftRest(boolean female) {
        FpPoseData data = FpPoseData.get();
        FpPoseData.Family fam = data == null ? null : data.byClass.get(GripIK.BARE_CLASS);
        if (fam != null && fam.hasIdle()) {
            int si = female ? 1 : 0;
            return new double[][] {
                GripIK.unitRotation(fam.fingers[si][0][0]),
                GripIK.unitRotation(fam.fingers[si][0][1])
            };
        }
        return new double[][] {
            BIND_LF0.clone(),
            BIND_LF1.clone()
        };
    }

    private static double[][] rightRest(boolean female, double[] invRh, double[] rf0, double[] rf1) {
        FpPoseData data = FpPoseData.get();
        FpPoseData.Family fam = data == null ? null : data.byClass.get(GripIK.BARE_CLASS);
        if (fam != null && fam.hasIdle()) {
            int si = female ? 1 : 0;
            return new double[][] {
                GripIK.unitRotation(fam.fingers[si][1][0]),
                GripIK.unitRotation(fam.fingers[si][1][1])
            };
        }
        return new double[][] {
            BIND_RF0.clone(),
            BIND_RF1.clone()
        };
    }

    /**
     * Seated stocked-handgun posture (SitGround / SitChair): yaws the weapon and right hand rigidly across the lap
     * (~48 deg inward toward the left knee, pitched slightly level) and lifts forward/up so the rear wire stock
     * swings clear outside the right forearm, elbow, hip, and chair backrest instead of skewering up the forearm.
     */
    static double[][] computeSeatedStockedPistolPose(double[][] model, FpPose.Skeleton s, double[] P, double[] HR,
                                                     double[] HL, double[] stockButtLocal) {
        double[] spine = GripIK.pos(model[s.chain[2]]);
        double[] neck = GripIK.pos(model[s.chain[3]]);
        double[] shR = GripIK.pos(model[s.rua]);
        double[] shL = GripIK.pos(model[s.ua]);
        double[] shRight = GripIK.normalize(GripIK.sub(shR, shL));
        double[] spineUp = GripIK.normalize(GripIK.sub(neck, spine));
        double[] torsoFront = GripIK.normalize(GripIK.cross(spineUp, shRight));
        double[] bore = GripIK.normalize(new double[] {P[1], P[5], P[9]});
        if (GripIK.dot(torsoFront, bore) < 0) {
            torsoFront = GripIK.scale(torsoFront, -1.0);
        }
        // Choose yaw sign around spineUp that swings +bore outward toward +shRight so the rear wire stock (-bore)
        // swings cleanly inward across the front of the lap (-shRight), clear of the right forearm, elbow, hip, and chair.
        double yawRad = Math.toRadians(55.0);
        double[] rotPos = GripIK.rigid(spineUp, yawRad, new double[3]);
        double[] rotNeg = GripIK.rigid(spineUp, -yawRad, new double[3]);
        double[] bPos = GripIK.rot(rotPos, bore);
        double[] bNeg = GripIK.rot(rotNeg, bore);
        double[] yawM = GripIK.dot(bPos, shRight) > GripIK.dot(bNeg, shRight) ? rotPos : rotNeg;
        // Tilt muzzle slightly downward so the rear wire stock lifts forward-clear above the knees and hip.
        double[] pitchM = GripIK.rigid(shRight, Math.toRadians(22.0), new double[3]);
        double[] bYaw = GripIK.rot(yawM, bore);
        double[] bPitch = GripIK.rot(pitchM, bYaw);
        if (GripIK.dot(bPitch, spineUp) > GripIK.dot(bYaw, spineUp)) {
            pitchM = GripIK.rigid(shRight, Math.toRadians(-22.0), new double[3]);
        }
        double[] rot = GripIK.mulNew(pitchM, yawM);
        double[] pivot = GripIK.pos(HR);
        double[] shift = GripIK.add(GripIK.scale(torsoFront, 7.5 * CM),
                GripIK.add(GripIK.scale(spineUp, 7.0 * CM), GripIK.scale(shRight, 2.0 * CM)));
        double[] pNew = rotateAround(P, pivot, rot, shift);
        double[] hrNew = rotateAround(HR, pivot, rot, shift);
        double[] hlNew = rotateAround(HL, pivot, rot, shift);
        // If rear wire stock rod (past the grip) still sits close to right elbow/forearm, add extra outward/forward clearance.
        double[] buttW = GripIK.point(pNew, stockButtLocal[0], stockButtLocal[1], stockButtLocal[2]);
        double[] buttStart = GripIK.pos(pNew);
        double[] stockRoot = GripIK.add(buttStart, GripIK.scale(GripIK.sub(buttW, buttStart), 0.25));
        double[] faR = GripIK.pos(model[s.rfa]);
        double[] faEnd = GripIK.add(faR, GripIK.scale(GripIK.sub(GripIK.pos(hrNew), faR), 0.75));
        double dStockFa = segDist(stockRoot, buttW, faR, faEnd);
        if (dStockFa < 9.0 * CM) {
            double[] extraShift = GripIK.add(GripIK.scale(torsoFront, 4.0 * CM), GripIK.scale(spineUp, 3.0 * CM));
            translate(pNew, extraShift);
            translate(hrNew, extraShift);
            translate(hlNew, extraShift);
        }
        double[] poleR = GripIK.normalize(GripIK.add(GripIK.scale(shRight, 0.85), GripIK.scale(spineUp, -0.52)));
        return new double[][] {pNew, hrNew, hlNew, poleR};
    }

    private static double[] rotateAround(double[] m, double[] pivot, double[] rot4x4, double[] shift) {
        double[] out = GripIK.mulNew(rot4x4, m);
        double[] rel = GripIK.sub(GripIK.pos(m), pivot);
        double[] rotRel = GripIK.rot(rot4x4, rel);
        GripIK.setPos(out, GripIK.add(GripIK.add(pivot, rotRel), shift));
        return out;
    }

    /**
     * Stocked handgun (APB, APS, GLOCK17/18C with attached wire/carbine stock): seats the rear stock butt
     * cleanly into the right shoulder pocket (standing/crouching) or raises forward clear of the chair/hip (seated).
     * In FP ADS (adsW -> 1), perpendicular off-bore translation blends to 0 so iron sights stay locked on bore.
     */
    static double[] computeStockedPistolShift(double[][] model, FpPose.Skeleton s, double[] P, double[] HR,
                                              double[] stockButtLocal, boolean seated, boolean fp, boolean aiming,
                                              double adsW) {
        double[] bore = GripIK.normalize(new double[] {P[1], P[5], P[9]});
        if (seated) {
            // Raise and shift stocked handgun forward/right so the wire stock clears the chair backrest and right hip.
            double[] up = {0.0, 1.0, 0.0};
            double[] right = GripIK.normalize(GripIK.cross(bore, up));
            double[] shift = GripIK.add(GripIK.scale(bore, 9.0 * CM), GripIK.scale(up, 6.5 * CM));
            return GripIK.add(shift, GripIK.scale(right, 3.0 * CM));
        }
        double[] spine = GripIK.pos(model[s.chain[2]]);
        double[] shR = GripIK.pos(model[s.rua]);
        double[] shL = GripIK.pos(model[s.ua]);
        double[] shRight = GripIK.normalize(GripIK.sub(shR, shL));
        double[] spineUp = GripIK.normalize(GripIK.sub(GripIK.pos(model[s.chain[3]]), spine));
        double[] torsoFront = GripIK.normalize(GripIK.cross(spineUp, shRight));
        if (GripIK.dot(torsoFront, bore) < 0) {
            torsoFront = GripIK.scale(torsoFront, -1.0);
        }
        // Right anterior shoulder pocket: slightly inward, below collarbone, and in front of R_UpperArm joint.
        double[] pocket = GripIK.add(shR, GripIK.add(GripIK.scale(torsoFront, 4.5 * CM),
                GripIK.add(GripIK.scale(shRight, -2.2 * CM), GripIK.scale(spineUp, -4.2 * CM))));
        double[] buttW = GripIK.point(P, stockButtLocal[0], stockButtLocal[1], stockButtLocal[2]);
        double[] delta = GripIK.sub(pocket, buttW);
        // Project onto lateral (right shoulder alignment), forward (depth), and vertical components with natural caps.
        double lat = clamp(GripIK.dot(delta, shRight), -4.0 * CM, 13.0 * CM);
        double fwd = clamp(GripIK.dot(delta, torsoFront), -4.0 * CM, 16.0 * CM);
        double ver = clamp(GripIK.dot(delta, spineUp), -5.0 * CM, 2.0 * CM);
        // Ensure butt never sits behind the shoulder anterior plane (zero sternum or behind-shoulder spearing).
        double backOfPocket = -GripIK.dot(GripIK.sub(buttW, pocket), torsoFront);
        if (backOfPocket > fwd) {
            fwd = Math.min(backOfPocket + 1.0 * CM, 18.0 * CM);
        }
        double[] shift = GripIK.add(GripIK.scale(shRight, lat),
                GripIK.add(GripIK.scale(torsoFront, fwd), GripIK.scale(spineUp, ver)));
        if (fp && adsW > 1e-4) {
            // Preserve FP ADS sight-line alignment: keep only forward axial standoff along bore at full ADS.
            double along = Math.max(0.0, GripIK.dot(shift, bore));
            double[] axial = GripIK.scale(bore, along);
            double[] perp = GripIK.sub(shift, axial);
            shift = GripIK.add(axial, GripIK.scale(perp, 1.0 - GripIK.clamp(adsW)));
        }
        return GripIK.norm(shift) > 0.2 * CM ? shift : null;
    }

    /** Prevents rifle/shotgun buttstocks from piercing out behind TombBody's right shoulder/deltoid during Aim. */
    static double[] computeTombButtPocketShift(double[][] model, FpPose.Skeleton s, double[] P, double[] buttLocal) {
        double[] bore = GripIK.normalize(new double[] {P[1], P[5], P[9]});
        double[] shR = GripIK.pos(model[s.rua]);
        double[] buttW = GripIK.point(P, buttLocal[0], buttLocal[1], buttLocal[2]);
        // Positive backDepth means the buttstock extends behind the right shoulder joint along -bore.
        double backDepth = GripIK.dot(GripIK.sub(shR, buttW), bore);
        if (backDepth <= 0.5 * CM) {
            return null;
        }
        double push = Math.min(backDepth + 0.8 * CM, 7.5 * CM);
        return GripIK.scale(bore, push);
    }

    /** Keeps stockless long guns (e.g. sawed-off double-barrel) at natural cheek/eye distance in Aim instead of lips. */
    static double[] computeStocklessAimStandoff(double[][] model, FpPose.Skeleton s, double[] P, double[] breechLocal) {
        double[] bore = GripIK.normalize(new double[] {P[1], P[5], P[9]});
        double[] head = GripIK.pos(model[s.head]);
        double[] breech = GripIK.point(P, breechLocal[0], breechLocal[1], breechLocal[2]);
        double dist = GripIK.dot(GripIK.sub(breech, head), bore);
        double minDist = 18.0 * CM;
        if (dist >= minDist) {
            return null;
        }
        double push = Math.min(minDist - dist, 12.0 * CM);
        return GripIK.scale(bore, push);
    }

    /**
     * Shifts wide-drum-equipped weapons forward clear of Tomb/vanilla chest & bust ellipsoids.
     * Front depths measured directly from TombBody 42.13 FBX & vanilla .X relative to Spine1 + 0.30*(Neck-Spine1):
     * TombM chest 12.27 cm, TombF bust 11.49 cm, vanillaM 11.29 cm, vanillaF 10.65 cm, plus 1.5 cm skin/clothing margin.
     * In FP ADS (adsW -> 1), perpendicular off-bore component blends to 0 so sights remain dead-center on bore.
     */
    static double[] computeDrumChestClearance(double[][] model, FpPose.Skeleton s, double[] P,
                                              double[] box, boolean female, int tomb, boolean fp, double adsW) {
        double[] spine = GripIK.pos(model[s.chain[2]]);
        double[] neck = GripIK.pos(model[s.chain[3]]);
        double[] shR = GripIK.pos(model[s.rua]);
        double[] shL = GripIK.pos(model[s.ua]);
        double[] shRight = GripIK.normalize(GripIK.sub(shR, shL));
        double[] spineUp = GripIK.normalize(GripIK.sub(neck, spine));
        double[] front = GripIK.normalize(GripIK.cross(spineUp, shRight));
        double[] bore = GripIK.normalize(new double[] {P[1], P[5], P[9]});
        if (GripIK.dot(front, bore) < 0) {
            front = GripIK.scale(front, -1.0);
        }
        double[] chestCenter = GripIK.add(spine, GripIK.scale(spineUp, 0.30 * GripIK.dist(spine, neck)));
        double rx = (female ? 13.5 : 16.0) * CM;
        double ryFront = (tomb > 0 ? (female ? 11.49 : 12.27) : (female ? 10.65 : 11.29)) * CM;
        double rz = 14.0 * CM;
        double worstPen = 0.0;
        for (int c = 0; c < 8; c++) {
            double lx = (c & 1) == 0 ? box[0] : box[3];
            double ly = (c & 2) == 0 ? box[1] : box[4];
            double lz = (c & 4) == 0 ? box[2] : box[5];
            double[] w = GripIK.point(P, lx, ly, lz);
            double[] d = GripIK.sub(w, chestCenter);
            double ux = GripIK.dot(d, shRight);
            double uy = GripIK.dot(d, front);
            double uz = GripIK.dot(d, spineUp);
            if (Math.abs(uz) <= rz && Math.abs(ux) <= rx && uy > -4.0 * CM) {
                double nx = ux / rx, nz = uz / rz;
                double rad = Math.sqrt(Math.max(0.0, 1.0 - nx * nx - nz * nz));
                double surfFront = ryFront * rad;
                double pen = surfFront + 1.5 * CM - uy;
                if (pen > worstPen) {
                    worstPen = pen;
                }
            }
        }
        if (worstPen <= 0.1 * CM) {
            return null;
        }
        double push = Math.min(worstPen + 0.8 * CM, fp ? 6.5 * CM : 9.5 * CM);
        double[] shift = GripIK.scale(front, push);
        if (fp && adsW > 1e-4) {
            // Keep FP ADS standoff strictly axial along bore (zero off-bore sight-line error).
            double along = Math.max(0.0, GripIK.dot(shift, bore));
            double[] axial = GripIK.scale(bore, along);
            double[] perp = GripIK.sub(shift, axial);
            shift = GripIK.add(axial, GripIK.scale(perp, 1.0 - GripIK.clamp(adsW)));
        }
        return GripIK.norm(shift) > 0.1 * CM ? shift : null;
    }

    /** Keeps the support wrist and distal forearm outside wide drum magazines and belt-fed LMG carry handles (Prop1 space). */
    static double[] computeDrumWristClearance(double[][] model, FpPose.Skeleton s, double[] P, double[] HL,
                                              double[] box, boolean female, int tomb) {
        return computeDrumWristClearance(model, s, P, HL, box, female, tomb, false);
    }

    static double[] computeDrumWristClearance(double[][] model, FpPose.Skeleton s, double[] P, double[] HL,
                                              double[] box, boolean female, int tomb, boolean fpNonAim) {
        double[] invP = GripIK.inverse(P);
        double[] wP = GripIK.point(invP, HL[3], HL[7], HL[11]);
        double[] eP = GripIK.point(invP, model[s.fa][3], model[s.fa][7], model[s.fa][11]);
        // Belt-fed LMGs (e.g. PKM/PKP) in FP High Ready: the elevated left wrist sits directly under the
        // side-mounted barrel carry handle (+X ~ +2.5..+5.6 cm, +Y ~ +9.9..+16.7 cm, +Z ~ +0.1..+1.7 cm).
        // Shift the support wrist outward (+4.0 cm X), back (-5.5 cm Y), and lower (-12.5 cm Z) to cradle the
        // lower-left bottom edge of the belt box (~13.9 cm clear of carry handle, 0 belt-box penetration); Low Ready & ADS stay untouched.
        if (fpNonAim) {
            double[] spineUp = GripIK.normalize(GripIK.sub(GripIK.pos(model[s.chain[3]]), GripIK.pos(model[s.chain[2]])));
            double[] bore = GripIK.normalize(new double[] {P[1], P[5], P[9]});
            double boxW = box[3] - box[0];
            if (GripIK.dot(bore, spineUp) > 0.30 && boxW >= 11.0 * CM && wP[1] > box[4] - 2.0 * CM && wP[0] > 2.0 * CM && wP[0] < 9.0 * CM) {
                return GripIK.rot(P, new double[] {4.0 * CM, -5.5 * CM, -12.5 * CM});
            }
        }
        double rad = (female ? 2.8 : (tomb > 0 ? 3.5 : 3.0)) * CM;
        double xLo = box[0] - rad, xHi = box[3] + rad;
        double yLo = box[1] - rad, yHi = box[4] + rad;
        double zLo = box[2] - rad, zHi = box[5] + rad;
        double worstPen = 0.0;
        double worstX = 0.0, worstY = 0.0;
        // Sample wrist and 4 points along distal forearm toward elbow.
        for (int i = 0; i <= 4; i++) {
            double u = i * 0.15;
            double px = wP[0] + (eP[0] - wP[0]) * u;
            double py = wP[1] + (eP[1] - wP[1]) * u;
            double pz = wP[2] + (eP[2] - wP[2]) * u;
            if (px >= xLo && px <= xHi && py >= yLo && py <= yHi && pz >= zLo && pz <= zHi) {
                double penLeft = xHi - px;   // push toward +X (shooter's left in unrolled rifle space)
                double penFwd = yHi - py;    // push forward along handguard (+Y)
                double penDown = pz - zLo;
                double pen = Math.min(penLeft, Math.min(penFwd, penDown));
                if (pen > worstPen) {
                    worstPen = pen;
                    worstX = penLeft;
                    worstY = penFwd;
                }
            }
        }
        if (worstPen <= 0.1 * CM) {
            return null;
        }
        double[] localShift;
        if (wP[0] >= box[3] - 2.5 * CM) {
            // Support hand already sits laterally on/beside a side-mounted belt box (e.g. PKM/PKP):
            // apply pure lateral outward relief (+X) and never slide forward (+Y) into barrel carry handles.
            localShift = new double[] {Math.min(worstX * 0.55 + 0.5 * CM, 2.5 * CM), 0.0, 0.0};
        } else if (wP[1] <= box[4] + 2.0 * CM && worstY <= 9.5 * CM) {
            // Hand sits behind/under a round drum: slide forward past the drum onto the handguard with mild lateral relief.
            localShift = new double[] {Math.min(worstX * 0.25, 1.8 * CM), Math.min(worstY + 1.0 * CM, 10.0 * CM), 0.0};
        } else if (wP[1] > box[4] + 2.0 * CM) {
            // Hand already sits forward of the drum and only the forearm clips the flank: keep palm on handguard
            // with minimal lateral relief while the outward elbow pole swings the forearm around the drum.
            localShift = new double[] {Math.min(worstX * 0.40 + 0.4 * CM, 1.8 * CM), 0.0, 0.0};
        } else {
            localShift = new double[] {Math.min(worstX + 0.8 * CM, 4.5 * CM), Math.min(worstY * 0.45, 5.5 * CM), 0.0};
        }
        return GripIK.rot(P, localShift);
    }

    /**
     * Harries wrist-back-to-wrist-back anchor lock for Viewpoint FP, Viewpoint TP, and compact Iso Aim torches:
     * delegates shoulder-aligned bore roll (0.0 deg beam error, natural wrist angle) to FpPose.harriesOffhandPose.
     * Places HL slightly left and forward under HR (x <= 0, y > 0 in Prop1 space, FBX-solved dXZ <= 0.08 cm,
     * zero hand/forearm skin overlap) and enforces a torso-down-left elbow pole plus 3D forearm-to-forearm
     * segment separation guard so forearms never cross in an X in Low Ready and wrists never gap apart in Aim.
     */
    static double[][] computeHarriesLock(double[][] model, FpPose.Skeleton s, double[] P, double[] HR,
                                         InventoryItem offhand, String mask, int tomb, boolean female) {
        return computeHarriesLock(model, s, P, HR, offhand, mask, tomb, female, true);
    }

    static double[][] computeHarriesLock(double[][] model, FpPose.Skeleton s, double[] P, double[] HR,
                                         InventoryItem offhand, String mask, int tomb, boolean female, boolean aiming) {
        boolean angle = FpPose.isAngleTorchMask(mask);
        double l2 = GripIK.dist(GripIK.pos(model[s.lh]), GripIK.pos(model[s.fa]));
        double[][] base = FpPose.harriesOffhandPose(P, HR, model[s.ua], l2, mask);
        double[] HL = base[0].clone();
        double[] hrPos = GripIK.pos(HR);
        double[] anchorP1;
        if (!aiming) {
            // Low Ready / Idle: un-cross the support wrist to the shooter's left shoulder line (-X_P1 in rolled handgun
            // Prop1 space) so both forearms stay side-by-side without scissoring and the torch clears the right wrist
            // and pistol slide while keeping 0.0 deg beam alignment along bore.
            if (angle) {
                anchorP1 = female
                        ? new double[] {-21.0 * CM, 3.0 * CM, 7.5 * CM}
                        : new double[] {-22.0 * CM, 3.0 * CM, 7.5 * CM};
            } else {
                anchorP1 = female
                        ? new double[] {-17.0 * CM, 4.5 * CM, 6.0 * CM}
                        : new double[] {-18.0 * CM, 5.0 * CM, 6.5 * CM};
            }
        } else if (angle) {
            anchorP1 = female
                    ? new double[] {-0.5 * CM, 3.0 * CM, 5.5 * CM}
                    : new double[] {-0.5 * CM, 3.0 * CM, 6.5 * CM};
        } else {
            anchorP1 = female
                    ? new double[] {-2.0 * CM, 2.0 * CM, 5.5 * CM}
                    : new double[] {-1.0 * CM, 3.0 * CM, 5.5 * CM};
        }
        double[] hlPos = GripIK.add(hrPos, GripIK.rot(P, anchorP1));
        // Enforce dorsal-to-dorsal wrist thickness floor (TombM 1.99 cm, TombF 1.57 cm, vanilla 1.70/1.45 cm).
        double dorsalHalf = (tomb == 1 ? 1.99 : (tomb == 2 ? 1.57 : (female ? 1.45 : 1.70))) * CM;
        double[] diff = GripIK.sub(hlPos, hrPos);
        double dist = GripIK.norm(diff);
        double minSep = 2.0 * dorsalHalf + (angle ? 1.0 * CM : 0.4 * CM);
        if (dist < minSep && dist > 1e-6) {
            hlPos = GripIK.add(hrPos, GripIK.scale(diff, minSep / dist));
        }
        // Compute torso-space down-and-left elbow pole so downward pistol pitch in Low Ready never swings
        // the left elbow upward through the right forearm.
        double[] spine = GripIK.pos(model[s.chain[2]]);
        double[] neck = GripIK.pos(model[s.chain[3]]);
        double[] shR = GripIK.pos(model[s.rua]);
        double[] shL = GripIK.pos(model[s.ua]);
        double[] shRight = GripIK.normalize(GripIK.sub(shR, shL));
        double[] spineUp = GripIK.normalize(GripIK.sub(neck, spine));
        double[] pole = GripIK.normalize(GripIK.add(GripIK.scale(spineUp, -0.84), GripIK.scale(shRight, -0.54)));

        GripIK.setPos(HL, hlPos);
        // 3D forearm + left-hand-body non-intersection guard against the right forearm shaft (prevents X-crossing
        // in Low Ready while leaving Aim's flush wrist-back contact intact).
        double[] uan = new double[16], fan = new double[16], hn = new double[16];
        GripIK.solveArm(model[s.ua], model[s.fa], model[s.lh], HL, uan, fan, hn, pole, 0.85);
        double[] faR = GripIK.pos(model[s.rfa]);
        double[] lhPosSolved = GripIK.pos(hn);
        double[] lhX = {hn[0], hn[4], hn[8]};
        double[] lhKnuckles = GripIK.add(lhPosSolved, GripIK.scale(lhX, 7.5 * CM));
        double dFa = segDist(GripIK.pos(fan), lhPosSolved, faR, hrPos);
        double dHand = aiming ? Double.POSITIVE_INFINITY : segDist(lhPosSolved, lhKnuckles, faR, hrPos);
        double dWorst = Math.min(dFa, dHand);
        double minFaSep = (aiming ? (female ? 5.6 : (tomb == 1 ? 7.0 : 6.2)) : (female ? 7.8 : 9.2)) * CM;
        if (dWorst < minFaSep) {
            double drop = Math.min(minFaSep - dWorst + 1.0 * CM, aiming ? 4.5 * CM : 12.0 * CM);
            double[] dropDir = GripIK.normalize(GripIK.add(GripIK.scale(spineUp, -0.82), GripIK.scale(shRight, -0.57)));
            hlPos = GripIK.add(hlPos, GripIK.scale(dropDir, drop));
            GripIK.setPos(HL, hlPos);
            pole = GripIK.normalize(GripIK.add(GripIK.scale(spineUp, -0.94), GripIK.scale(shRight, -0.34)));
        }
        double[] P2 = GripIK.mulNew(HL, FpPose.harriesTLhP2(offhand, mask));
        return new double[][] {HL, P2, pole};
    }

    /** Closest Euclidean distance between 3D line segments a0-a1 and b0-b1. */
    static double segDist(double[] a0, double[] a1, double[] b0, double[] b1) {
        double[] u = GripIK.sub(a1, a0);
        double[] v = GripIK.sub(b1, b0);
        double[] w = GripIK.sub(a0, b0);
        double a = GripIK.dot(u, u), b = GripIK.dot(u, v), c = GripIK.dot(v, v);
        double d = GripIK.dot(u, w), e = GripIK.dot(v, w);
        double D = a * c - b * b;
        double sc, sN, sD = D, tc, tN, tD = D;
        if (D < 1e-10) {
            sN = 0.0; sD = 1.0; tN = e; tD = c;
        } else {
            sN = b * e - c * d;
            tN = a * e - b * d;
            if (sN < 0.0) { sN = 0.0; tN = e; tD = c; }
            else if (sN > sD) { sN = sD; tN = e + b; tD = c; }
        }
        if (tN < 0.0) {
            tN = 0.0;
            if (-d < 0.0) { sN = 0.0; }
            else if (-d > a) { sN = sD; }
            else { sN = -d; sD = a; }
        } else if (tN > tD) {
            tN = tD;
            if (-d + b < 0.0) { sN = 0.0; }
            else if (-d + b > a) { sN = sD; }
            else { sN = -d + b; sD = a; }
        }
        sc = Math.abs(sN) < 1e-10 ? 0.0 : sN / sD;
        tc = Math.abs(tN) < 1e-10 ? 0.0 : tN / tD;
        double[] dP = GripIK.sub(GripIK.add(w, GripIK.scale(u, sc)), GripIK.scale(v, tc));
        return GripIK.norm(dP);
    }

    /**
     * Isometric Aim torch finger closure: preserves the clip's own grip polarity.
     * Clips aligned with ice-pick Harries (Bob_IdleAimHgun_Torch / AngleTorch) use FpPose.harriesFingers;
     * forward-fist clips (Bob_IdleAimHgun_HandTorch, ~141 deg from ice-pick) curl the clip's own fingers inward.
     */
    static double[][] isoTorchFingers(double[][] model, FpPose.Skeleton s, InventoryItem offhand, String mask, boolean female) {
        double[] clipP2Lh = GripIK.mulNew(GripIK.inverse(model[s.lh]), model[s.prop2]);
        double[] harriesP2Lh = FpPose.harriesTLhP2(offhand, mask);
        double dotY = clipP2Lh[1] * harriesP2Lh[1] + clipP2Lh[5] * harriesP2Lh[5] + clipP2Lh[9] * harriesP2Lh[9];
        if (dotY > 0.5) {
            return FpPose.harriesFingers(offhand, mask, female);
        }
        double[] invLh = GripIK.inverse(model[s.lh]);
        double[] curF0 = s.lf0 >= 0 && s.lf0 < s.n ? GripIK.unitRotation(GripIK.mulNew(invLh, model[s.lf0])) : BIND_LF0.clone();
        double[] curF1 = s.lf1 >= 0 && s.lf1 < s.n ? GripIK.unitRotation(GripIK.mulNew(invLh, model[s.lf1])) : BIND_LF1.clone();
        return new double[][] {
            GripIK.wrapRotation(curF0, GripIK.WRAP_F0_AXIS1, 12.0, 0.0),
            GripIK.wrapRotation(curF1, GripIK.WRAP_F1_AXIS1, 22.0, 0.0)
        };
    }

    /**
     * Isometric Aim AngleHead clearance: in Bob_IdleAimHgun_AngleTorch, HL sits on the crossed Harries +X side
     * (HL_P1 = [+5.57, -1.59, +11.47] cm vs HR_P1 = [+3.88, -5.04, +4.85] cm). Shift HL further +X (away from slide)
     * and +Z (below slide/wrist) while preserving the clip's own HL^-1 * Prop2 local attachment.
     */
    static double[][] computeIsoAngleHeadClear(double[][] model, FpPose.Skeleton s, double[] P, double[] HR, double[] HL,
                                               InventoryItem offhand, String mask) {
        double[] invP = GripIK.inverse(P);
        double[] hlP1 = GripIK.point(invP, HL[3], HL[7], HL[11]);
        double[] hrP1 = GripIK.point(invP, HR[3], HR[7], HR[11]);
        double minX = hrP1[0] + 3.5 * CM;
        double minZ = hrP1[2] + 8.5 * CM;
        double dx = hlP1[0] < minX ? (minX - hlP1[0]) : 0.0;
        double dz = hlP1[2] < minZ ? (minZ - hlP1[2]) : 0.0;
        double[] p2Local = GripIK.mulNew(GripIK.inverse(model[s.lh]), model[s.prop2]);
        double[] hlNew = HL.clone();
        if (dx > 1e-5 || dz > 1e-5) {
            translate(hlNew, GripIK.rot(P, new double[] {dx, 0.0, dz}));
        }
        double[] P2 = GripIK.mulNew(hlNew, p2Local);
        return new double[][] {hlNew, P2, p2Local};
    }

    private static void translate(double[] m, double[] d) {
        m[3] += d[0];
        m[7] += d[1];
        m[11] += d[2];
    }

    private static double[] rot4(double[] r3) {
        return new double[] {
            r3[0], r3[1], r3[2], 0,
            r3[3], r3[4], r3[5], 0,
            r3[6], r3[7], r3[8], 0,
            0, 0, 0, 1
        };
    }

    private static double clamp(double v, double lo, double hi) {
        return v < lo ? lo : (v > hi ? hi : v);
    }
}
