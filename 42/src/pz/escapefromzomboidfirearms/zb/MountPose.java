package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.util.Collections;
import java.util.Locale;
import java.util.Map;
import java.util.WeakHashMap;

import org.lwjgl.util.vector.Matrix4f;
import se.krka.kahlua.vm.KahluaTable;
import zombie.characters.IsoGameCharacter;
import zombie.core.skinnedmodel.animation.AnimationMultiTrack;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.animation.AnimationTrack;

/**
 * Third-person and Viewpoint first-person weapon mounting and bipod pose solver.
 *
 * Places the weapon's surface contact point (handguard underside for "surface", deployed bipod
 * foot sole for "bipod_surface" and "bipod_ground") onto the world mount point at the target
 * height and clamped look yaw/pitch, brings the shoulder to the buttstock (standing and crouched:
 * MountBody moves the whole body over both planted feet; prone: leanUpperBody leans the upper body
 * without moving the pelvis), solves both arms onto their weapon grips, and swaps bipod sub-models
 * between folded and deployed Tarkov geometry states.
 */
public final class MountPose {
    public static final int KIND_SURFACE = 0;
    public static final int KIND_BIPOD_SURFACE = 1;
    public static final int KIND_BIPOD_GROUND = 2;

    public static final int PHASE_ENTER = 0;
    public static final int PHASE_MOUNTED = 1;
    public static final int PHASE_EXIT = 2;

    static final double CM = 0.578 / 100.0;
    static final long RESET_NS = 250_000_000L;
    static final double MAX_CLAVICLE_MOUNT = Math.toRadians(45.0);
    static final double MAX_YAW_TURN = Math.toRadians(50.0);
    static final double MAX_PITCH_LEAN = Math.toRadians(55.0);
    static final double MIN_PITCH_LEAN = Math.toRadians(-25.0);
    static final double MAX_SIDE_LEAN = Math.toRadians(28.0);
    /** A resting weapon keeps this far from the rim of its support, and never travels further than REST_TRAVEL. */
    static final double CELL_M = 1.1534025374855825;
    static final double REST_INSET = 0.025 / CELL_M;
    static final double FENCE_REST_INSET = 0.08 / CELL_M;
    static final double REST_TRAVEL = 0.95 / CELL_M;
    static final double BIPOD_EDGE_MARGIN_M = 0.030;
    static final double BIPOD_REST_TRAVEL = 0.18 / CELL_M;
    static final double MAX_TOP_HALF = 8.0;

    /** Canonical right-hand rotation in Prop1 space from TW_Contact_P101_IdleAimRifle.x (male and female). */
    static final double[][] CANONICAL_RH_ROT = {
        {
            0.095550, 0.129100, 0.987017,
            0.994222, -0.061107, -0.088255,
            0.048920, 0.989747, -0.134192
        },
        {
            0.031352, 0.075099, 0.996683,
            0.999479, -0.009976, -0.030688,
            0.007638, 0.997126, -0.075373
        }
    };

    private static final ThreadLocal<Matrix4f> TMP = ThreadLocal.withInitial(Matrix4f::new);

    public static volatile boolean enabled = true;
    public static volatile long calls, applied, fpApplied, errors, nanos;
    public static volatile String lastError = "";

    static final Map<IsoGameCharacter, Request> requests = Collections.synchronizedMap(new WeakHashMap<>());

    public static final class Request {
        public Object item;
        public String weapon = "";
        public int kind = KIND_SURFACE;
        public int phase = PHASE_MOUNTED;
        public double u = 1.0;
        public double weight = 1.0;
        public double px, py, pz, height;
        public double nx, ny, nz = 1.0;
        public double yawDeg, yawMinDeg = -20.0, yawMaxDeg = 20.0, pitchMinDeg = -15.0, pitchMaxDeg = 15.0;
        public double lookYawRad, lookPitchRad;
        public double cameraSpeed = 250.0;
        public double[] contactProp1 = new double[] {0.0, 0.20, -0.03};
        public double[] rightPosProp1 = new double[] {-0.017519, -0.075512, -0.065405};
        public double[] leftProp1 = new double[] {
            1, 0, 0, -0.03,
            0, 1, 0, 0.18,
            0, 0, 1, -0.03,
            0, 0, 0, 1
        };
        public double[] buttProp1;
        /**
         * Top of the support the weapon lies on, in world cells: centre x, y, unit axis x, y, half extent
         * along the axis and across it. Null (vertical edges, ground, older senders) keeps the rest point fixed.
         */
        public double[] top;
        public double[] pocketClav = new double[] {-0.097, 0.025, 0.014};
        public double[] dR = new double[3];
        public String bipodTpl = "";
        public boolean deployBipod;
        public String surfaceKind = "";
        public String edgeSide = "";
        public boolean steadyProne;
        public boolean raiseToStand;
        public int manip;
        public long stampFrame;

        // Smoothed state & diagnostics
        long lastNs;
        double smoothYawTurn, smoothPitchLean, smoothSideLean;
        double[] smoothSpineShift = new double[3];
        double manipW;
        int lastManipSide = 1;
        int activeManipSide;
        double[][] steadyBaseLocked;
        double[] steadyPFreeLocked;
        double[] steadyRightRot;
        double[] lastWorkGoalPos;
        final MountBody.State body = new MountBody.State();
        boolean wholeBody;
        public double lastContactErrMm = Double.NaN;
        public double lastLeftMissMm = Double.NaN;
        public double lastRightMissMm = Double.NaN;
        public double lastTorsoDepthMm = Double.NaN;
        public double lastFpContactErrMm = Double.NaN;
        public double renderWallGapZMm = Double.NaN;
        public double renderWallGapHorizMm = Double.NaN;
        public double renderWallGap3dMm = Double.NaN;
        public double renderContactHeightMm = Double.NaN;
        public double renderSurfaceHeightMm = Double.NaN;
        public double renderLeftMissMm = Double.NaN;
        public double renderRightMissMm = Double.NaN;
        public double renderTorsoDepthMm = Double.NaN;
        /** Where the weapon rests this frame (world cells) and how far that is from the request point. */
        public double restX = Double.NaN, restY = Double.NaN;
        public double restSlideMm;
        public double[] lastSolvedProp1;
        public double[] lastContactModel;
        public String bipodSwapStatus = "none";
    }

    private MountPose() {
    }

    static {
        registerHooks();
    }

    public static void registerHooks() {
        if (GripIK.mountModelHook == null) {
            GripIK.mountModelHook = MountPose::onModel;
        }
        if (GripIK.mountAfterModelHook == null) {
            GripIK.mountAfterModelHook = MountPose::afterAllLayers;
        }
        if (GripIK.mountWeightHook == null) {
            GripIK.mountWeightHook = MountPose::activeWeight;
        }
        if (FpPose.mountPoseHook == null) {
            FpPose.mountPoseHook = new FpPose.MountPoseHook() {
                @Override
                public double activeWeight(IsoGameCharacter c) {
                    return MountPose.activeWeight(c);
                }

                @Override
                public boolean steadyMountedProne(IsoGameCharacter c) {
                    return MountPose.steadyMountedProne(c);
                }

                @Override
                public double[] firstPersonPose(IsoGameCharacter c, AnimationPlayer ap, FpPose.Request fpReq,
                        double[] eye, double[] P, double adsW) {
                    return MountPose.firstPersonPose(c, ap, fpReq, eye, P, adsW);
                }
            };
        }
    }

    // ------------------------------------------------------------------ Lua API

    /** Any request, including pending zero-weight enter and exiting, excludes a natural rest frame. */
    public static boolean restIdle(IsoGameCharacter c) { return c != null && !requests.containsKey(c); }

    public static void naturalArm(IsoGameCharacter c, Object item, String tree, String stance, String modelScript) {
        registerHooks();
        MountNaturalPose.arm(c, item, tree, stance, modelScript);
    }

    public static void naturalOff(IsoGameCharacter c) { MountNaturalPose.disarm(c); }

    public static MountNaturalFrame.Snapshot naturalFrame(IsoGameCharacter c, Object item,
                                                         String tree, String stance, String modelScript) {
        return MountNaturalPose.read(c, item, tree, stance, modelScript);
    }

    public static void set(IsoGameCharacter c, Object item, KahluaTable t) {
        registerHooks();
        if (c == null || item == null || t == null) {
            off(c);
            return;
        }
        Object reach = t.rawget("reach");
        if (reach != null) {
            // Asked before a mount: a table takes the answer for the mount these fields describe, anything
            // else only keeps the unmounted pose of this actor at hand. No request, no natural-frame change.
            if (reach instanceof KahluaTable out) {
                Request probe = new Request();
                fill(probe, c, item, t);
                MountReach.probe(c, item, probe, out);
            } else if (!requests.containsKey(c)) {
                MountReach.arm(c, item);
            }
            return;
        }
        MountNaturalPose.disarm(c);
        MountReach.off(c);
        Request r = requests.computeIfAbsent(c, k -> new Request());
        fill(r, c, item, t);
        r.stampFrame = FpRecoil.worldFrame();
        r.bipodSwapStatus = BipodModels.update(c, r.bipodTpl, r.phase, r.u, r.weight, r.deployBipod);
    }

    private static void fill(Request r, IsoGameCharacter c, Object item, KahluaTable t) {
        fillRequest(r, c.getX(), c.getY(), c.getZ(), Math.toDegrees(c.getLookAngleRadians()), item, t);
    }

    static void fillRequest(Request r, double defX, double defY, double defZ, double defYawDeg, Object item, KahluaTable t) {
        r.item = item;
        r.weapon = str(t, "weapon", "");
        String kStr = str(t, "kind", "surface");
        r.kind = "bipod_ground".equals(kStr) ? KIND_BIPOD_GROUND
                : "bipod_surface".equals(kStr) ? KIND_BIPOD_SURFACE : KIND_SURFACE;
        String pStr = str(t, "phase", "mounted");
        r.phase = "enter".equals(pStr) ? PHASE_ENTER : "exit".equals(pStr) ? PHASE_EXIT : PHASE_MOUNTED;
        double uRaw = reqNum(t, "u", 1.0);
        r.u = Double.isFinite(uRaw) ? GripIK.clamp(uRaw) : Double.NaN;
        if (t.rawget("weight") != null) {
            double wRaw = reqNum(t, "weight", Double.NaN);
            r.weight = Double.isFinite(wRaw) ? GripIK.clamp(wRaw) : Double.NaN;
        } else {
            r.weight = Double.isFinite(r.u)
                    ? (r.phase == PHASE_MOUNTED ? 1.0 : r.phase == PHASE_EXIT ? (1.0 - r.u) : r.u)
                    : Double.NaN;
        }
        if (Double.isFinite(r.weight) && r.weight <= 1e-4) {
            // Not mounted yet or fully out: the next mount plants the feet where they stand then.
            r.body.release();
            r.manipW = 0.0;
            r.activeManipSide = 0;
            r.steadyBaseLocked = null;
            r.steadyPFreeLocked = null;
            r.steadyRightRot = null;
            r.lastWorkGoalPos = null;
        }
        if (t.rawget("point") != null) {
            double[] pt = vec(t, "point", 3);
            if (pt != null) {
                r.px = pt[0];
                r.py = pt[1];
                r.pz = pt[2];
            } else {
                r.px = r.py = r.pz = Double.NaN;
            }
        } else {
            r.px = reqNum(t, "px", defX);
            r.py = reqNum(t, "py", defY);
            r.pz = reqNum(t, "pz", defZ);
        }
        r.height = reqNum(t, "height", 0.0);
        if (t.rawget("normal") != null) {
            double[] nrm = vec(t, "normal", 3);
            if (nrm != null) {
                r.nx = nrm[0];
                r.ny = nrm[1];
                r.nz = nrm[2];
            } else {
                r.nx = r.ny = r.nz = Double.NaN;
            }
        } else {
            r.nx = reqNum(t, "nx", 0.0);
            r.ny = reqNum(t, "ny", 0.0);
            r.nz = reqNum(t, "nz", 1.0);
        }
        r.yawDeg = reqNum(t, "yaw", defYawDeg);
        r.yawMinDeg = reqNum(t, "yawMin", -20.0);
        r.yawMaxDeg = reqNum(t, "yawMax", 20.0);
        r.pitchMinDeg = reqNum(t, "pitchMin", -15.0);
        r.pitchMaxDeg = reqNum(t, "pitchMax", 15.0);
        r.lookYawRad = reqNum(t, "lookYawRad", Double.isFinite(r.yawDeg) ? Math.toRadians(r.yawDeg) : Double.NaN);
        r.lookPitchRad = reqNum(t, "lookPitchRad", 0.0);
        double camRaw = reqNum(t, "cameraSpeed", 250.0);
        r.cameraSpeed = Double.isFinite(camRaw) ? Math.max(10.0, camRaw) : Double.NaN;

        if (t.rawget("contactProp1") != null) {
            r.contactProp1 = vec(t, "contactProp1", 3);
        }
        if (t.rawget("right") != null) {
            r.rightPosProp1 = vec(t, "right", 3);
        }
        if (t.rawget("left") != null) {
            double[] lp = vec(t, "left", 12);
            r.leftProp1 = lp == null ? null : new double[] {
                lp[0], lp[1], lp[2], lp[3],
                lp[4], lp[5], lp[6], lp[7],
                lp[8], lp[9], lp[10], lp[11],
                0, 0, 0, 1
            };
        }
        if (t.rawget("butt") != null) {
            double[] bt = vec(t, "butt", 3);
            if (bt == null) {
                r.px = Double.NaN;
            }
            r.buttProp1 = bt;
        } else {
            r.buttProp1 = null;
        }
        r.top = topOf(vec(t, "top", 6));
        if (t.rawget("pocket") != null) {
            r.pocketClav = vec(t, "pocket", 3);
        }
        if (t.rawget("dR") != null) {
            double[] dr = vec(t, "dR", 3);
            if (dr == null) {
                r.px = Double.NaN;
            }
            r.dR = dr;
        }
        r.bipodTpl = str(t, "bipodTpl", "");
        r.deployBipod = bool(t, "deployBipod",
                (r.kind == KIND_BIPOD_SURFACE || r.kind == KIND_BIPOD_GROUND) && Double.isFinite(r.weight) && r.weight > 0.01);
        r.surfaceKind = str(t, "surfaceKind", "");
        r.edgeSide = str(t, "edgeSide", "");
        r.steadyProne = bool(t, "steadyProne", false);
        r.raiseToStand = bool(t, "raiseToStand", false);
        double manipRaw = reqNum(t, "manip", 0.0);
        r.manip = Double.isFinite(manipRaw) ? Math.max(0, Math.min(3, (int) Math.round(manipRaw))) : 0;
    }

    /** A support top with a usable axis and extents, its axis normalised; anything else is no top. */
    static double[] topOf(double[] top) {
        if (top == null || top.length != 6 || !finiteArray(top, 6)) {
            return null;
        }
        double len = Math.hypot(top[2], top[3]);
        boolean usable = len >= 0.5 && len <= 2.0
                && top[4] >= 0.0 && top[5] >= 0.0 && top[4] <= MAX_TOP_HALF && top[5] <= MAX_TOP_HALF;
        if (!usable) {
            return null;
        }
        return new double[] {top[0], top[1], top[2] / len, top[3] / len, top[4], top[5]};
    }

    static boolean finiteArray(double[] v, int minLen) {
        if (v == null || v.length < minLen) {
            return false;
        }
        for (double x : v) {
            if (!Double.isFinite(x)) {
                return false;
            }
        }
        return true;
    }

    static boolean validModelMatrix(double[] m) {
        if (m == null || m.length != 16 || !finiteArray(m, 16)) {
            return false;
        }
        if (Math.abs(m[12]) > 1e-4 || Math.abs(m[13]) > 1e-4 || Math.abs(m[14]) > 1e-4 || Math.abs(m[15] - 1.0) > 1e-4) {
            return false;
        }
        double[][] u = new double[3][3];
        for (int col = 0; col < 3; col++) {
            double norm = Math.hypot(Math.hypot(m[col], m[4 + col]), m[8 + col]);
            if (!Double.isFinite(norm) || norm <= 1e-6 || norm > 1e4) {
                return false;
            }
            u[col][0] = m[col] / norm;
            u[col][1] = m[4 + col] / norm;
            u[col][2] = m[8 + col] / norm;
        }
        double detU = u[0][0] * (u[1][1] * u[2][2] - u[1][2] * u[2][1])
                - u[0][1] * (u[1][0] * u[2][2] - u[1][2] * u[2][0])
                + u[0][2] * (u[1][0] * u[2][1] - u[1][1] * u[2][0]);
        double det = m[0] * (m[5] * m[10] - m[6] * m[9])
                - m[1] * (m[4] * m[10] - m[6] * m[8])
                + m[2] * (m[4] * m[9] - m[5] * m[8]);
        return Double.isFinite(detU) && Double.isFinite(det) && Math.abs(detU) > 1e-6 && Math.abs(det) > 1e-12;
    }

    static boolean validHierarchy(int[] parent) {
        if (parent == null || parent.length == 0) {
            return false;
        }
        int n = parent.length;
        for (int i = 0; i < n; i++) {
            int p = parent[i];
            if (p < -1 || p >= n || p == i) {
                return false;
            }
            int steps = 0;
            while (p >= 0) {
                if (++steps > n) {
                    return false;
                }
                p = parent[p];
            }
        }
        return true;
    }

    static boolean validPoseMatrices(double[][] mats, int[] parent) {
        if (!validHierarchy(parent) || mats == null || mats.length != parent.length) {
            return false;
        }
        for (double[] m : mats) {
            if (!validModelMatrix(m)) {
                return false;
            }
        }
        return true;
    }

    static boolean validRoleIndices(int n, int[] chain, int head,
            int lc, int ua, int fa, int lh, int rc, int rua, int rfa, int rh, int prop, int prop2) {
        if (chain == null || chain.length < 4 || head < -1 || head >= n || prop2 < -1 || prop2 >= n) {
            return false;
        }
        int[] req = {chain[0], chain[1], chain[2], chain[3], lc, ua, fa, lh, rc, rua, rfa, rh, prop};
        for (int b : req) {
            if (b < 0 || b >= n) {
                return false;
            }
        }
        return lc != ua && ua != fa && fa != lh && rc != rua && rua != rfa && rfa != rh
                && chain[0] != chain[1] && chain[1] != chain[2] && chain[2] != chain[3];
    }

    static boolean validPoseSkeleton(FpPose.Skeleton s, double[][] mats) {
        return s != null && mats != null && s.n > 0 && mats.length == s.n
                && validRoleIndices(s.n, s.chain, s.head, s.lc, s.ua, s.fa, s.lh, s.rc, s.rua, s.rfa, s.rh, s.prop, s.prop2)
                && validPoseMatrices(mats, s.parent);
    }

    static boolean validRequestInputs(Request r) {
        return r != null
                && Double.isFinite(r.u) && Double.isFinite(r.weight)
                && Double.isFinite(r.px) && Double.isFinite(r.py) && Double.isFinite(r.pz) && Double.isFinite(r.height)
                && Double.isFinite(r.nx) && Double.isFinite(r.ny) && Double.isFinite(r.nz)
                && Double.isFinite(r.yawDeg) && Double.isFinite(r.yawMinDeg) && Double.isFinite(r.yawMaxDeg)
                && Double.isFinite(r.pitchMinDeg) && Double.isFinite(r.pitchMaxDeg)
                && Double.isFinite(r.lookYawRad) && Double.isFinite(r.lookPitchRad)
                && Double.isFinite(r.cameraSpeed) && r.cameraSpeed > 0.0
                && finiteArray(r.contactProp1, 3) && r.contactProp1.length == 3
                && finiteArray(r.rightPosProp1, 3) && r.rightPosProp1.length == 3
                && validModelMatrix(r.leftProp1)
                && (r.buttProp1 == null || (r.buttProp1.length == 3 && finiteArray(r.buttProp1, 3)))
                && finiteArray(r.pocketClav, 3) && r.pocketClav.length == 3
                && (r.dR == null || (r.dR.length == 3 && finiteArray(r.dR, 3)))
                && (r.top == null || topOf(r.top) != null);
    }

    public static void off(IsoGameCharacter c) {
        if (c == null) {
            return;
        }
        MountNaturalPose.disarm(c);
        MountReach.off(c);
        Request r = requests.remove(c);
        if (r != null && r.bipodTpl != null && !r.bipodTpl.isEmpty()) {
            BipodModels.update(c, r.bipodTpl, false);
        } else {
            BipodModels.clear(c);
        }
    }

    public static double activeWeight(IsoGameCharacter c) {
        if (!enabled || c == null || requests.isEmpty()) {
            return 0.0;
        }
        Request r = requests.get(c);
        if (r == null || c.getPrimaryHandItem() != r.item || !FpPose.freshFrame(r.stampFrame, FpRecoil.worldFrame())) {
            return 0.0;
        }
        return r.weight;
    }

    public static boolean steadyMountedProne(IsoGameCharacter c) {
        if (!enabled || c == null || requests.isEmpty()) {
            return false;
        }
        Request r = requests.get(c);
        return r != null && r.steadyProne && r.weight > 1e-4
                && c.getPrimaryHandItem() == r.item && FpPose.freshFrame(r.stampFrame, FpRecoil.worldFrame());
    }

    /**
     * Viewpoint places thin N/W fence sprite planes slightly inward from the tile edge, raising the rendered
     * chainlink/picket top rail above the isometric contact datum. Lift bare-fence mounts in Viewpoint views
     * cleanly onto the drawn top rail while leaving isometric geometry unchanged.
     */
    static double vpFenceTopOffsetM(Request r, int vpView) {
        if (r == null || (vpView != 1 && vpView != 2) || r.kind != KIND_SURFACE || !"fence".equals(r.surfaceKind)) {
            return 0.0;
        }
        return "W".equals(r.edgeSide) ? 0.045 : 0.055;
    }

    private static int localViewpointState(IsoGameCharacter c) {
        return c instanceof zombie.characters.IsoPlayer pl && pl.isLocalPlayer() && c.getVehicle() == null
                ? ViewpointBridge.state() : 0;
    }

    static double effectiveWorldZ(Request r, double charZ) {
        return effectiveWorldZ(r, charZ, 0);
    }

    static double effectiveWorldZ(Request r, double charZ, int vpView) {
        double liftM = vpFenceTopOffsetM(r, vpView);
        if (Double.isFinite(r.height) && (r.height > 1e-4 || r.kind == KIND_BIPOD_GROUND)) {
            return charZ + (r.height + liftM) / 2.8252479815455596;
        }
        return r.pz + liftM / 2.8252479815455596;
    }

    // ------------------------------------------------------------------ Viewpoint look helpers

    public static double vpLookYaw() {
        if (!ViewpointBridge.detect() || !ViewpointBridge.perspective()) {
            return Double.NaN;
        }
        try {
            Field f = ViewpointBridge.field("viewpoint.input.Look.yaw");
            return f != null ? f.getFloat(null) : Double.NaN;
        } catch (Throwable t) {
            return Double.NaN;
        }
    }

    public static double vpLookPitch() {
        if (!ViewpointBridge.detect() || !ViewpointBridge.perspective()) {
            return Double.NaN;
        }
        try {
            Field f = ViewpointBridge.field("viewpoint.input.Look.pitch");
            return f != null ? f.getFloat(null) : Double.NaN;
        } catch (Throwable t) {
            return Double.NaN;
        }
    }

    public static boolean vpSetLookYaw(double rad) {
        if (!Double.isFinite(rad) || !ViewpointBridge.detect() || !ViewpointBridge.perspective()) {
            return false;
        }
        try {
            Field f = ViewpointBridge.field("viewpoint.input.Look.yaw");
            if (f == null) {
                return false;
            }
            f.setFloat(null, (float) rad);
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    public static boolean vpSetLookPitch(double rad) {
        if (!Double.isFinite(rad) || !ViewpointBridge.detect() || !ViewpointBridge.perspective()) {
            return false;
        }
        try {
            Field f = ViewpointBridge.field("viewpoint.input.Look.pitch");
            if (f == null) {
                return false;
            }
            f.setFloat(null, (float) rad);
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    // ------------------------------------------------------------------ Model hook (GripIK.onModel)

    public static void onModel(Object self) {
        boolean observingInput = MountInputTrace.watching();
        if (observingInput) MountInputTrace.hook(self);
        if (!enabled || (requests.isEmpty() && !MountInputTrace.watching() && MountReach.idle())) {
            if (observingInput) MountInputTrace.skipped(self, !enabled ? "mount_disabled" : "mount_idle");
            return;
        }
        if (!(self instanceof AnimationPlayer ap) || ap.parentPlayer != null) {
            if (observingInput) MountInputTrace.skipped(self, "foreign_parent_animation");
            return;
        }
        IsoGameCharacter c = ap.getIsoGameCharacter();
        if (c == null) {
            return;
        }
        Request r = requests.get(c);
        if (AnimOptOut.optionsBlock(c) || (AnimOptOut.yielded(c) && !hardshipProne(c, r))) {
            if (observingInput) MountInputTrace.skipped(self, "animation_optout");
            return;
        }
        if (r == null) {
            MountInputTrace.unmounted(c, ap);
            MountReach.capture(c, ap);
            return;
        }
        if (ap != c.getAnimationPlayer()) {
            if (observingInput) MountInputTrace.skipped(self, "foreign_current_animation");
            return;
        }
        calls++;
        if (!FpPose.freshFrame(r.stampFrame, FpRecoil.worldFrame()) || c.getPrimaryHandItem() != r.item || r.weight <= 1e-4) {
            BipodModels.off(c);
            if (observingInput) MountInputTrace.skipped(self, c.getPrimaryHandItem() != r.item ? "mount_item_changed"
                    : r.weight <= 1e-4 ? "mount_weight_zero" : "mount_request_stale");
            return;
        }
        long t0 = System.nanoTime();
        try {
            double[][][] holder = new double[1][][];
            FpPose.Skeleton s = FpPose.readSkeletonAndModel(ap, holder);
            if (!validPoseSkeleton(s, holder[0])) {
                return;
            }
            double cx = c.getX(), cy = c.getY(), cz = c.getZ(), ca = ap.getRenderedAngle();
            if (!Double.isFinite(cx) || !Double.isFinite(cy) || !Double.isFinite(cz) || !Double.isFinite(ca)) {
                return;
            }
            // Refresh clamped look yaw/pitch from live Viewpoint camera and bipod mesh state when active.
            updateLiveLook(c, r);
            if (!validRequestInputs(r)) {
                return;
            }
            r.bipodSwapStatus = BipodModels.update(c, r.bipodTpl, r.phase, r.u, r.weight, r.deployBipod);

            double[][] baseModel = holder[0];
            double dt = r.lastNs == 0 || t0 - r.lastNs > RESET_NS ? -1.0 : Math.min(0.05, (t0 - r.lastNs) / 1e9);
            r.lastNs = t0;

            double[] metrics = new double[4];
            boolean[] driver = new boolean[s.n];
            if (MountInputTrace.watching()) MountInputTrace.capture(c, ap, r, s, baseModel, true, dt);
            double[][] solved = solveCore(baseModel, s.parent, s.chain, s.head,
                    s.lc, s.ua, s.fa, s.lh, s.rc, s.rua, s.rfa, s.rh, s.prop, s.prop2,
                    s.lf0, s.lf1, s.rf0, s.rf1, c.isFemale(),
                    cx, cy, cz, ca, r, dt, driver, metrics, true, c);
            if (solved == null || !validPoseMatrices(solved, s.parent) || !finiteArray(metrics, 4)) {
                return;
            }

            r.lastContactErrMm = metrics[0];
            r.lastLeftMissMm = metrics[1];
            r.lastRightMissMm = metrics[2];
            r.lastTorsoDepthMm = metrics[3];
            r.lastSolvedProp1 = solved[s.prop].clone();

            int vpView = c instanceof zombie.characters.IsoPlayer pl && pl.isLocalPlayer() && c.getVehicle() == null
                    ? ViewpointBridge.state() : 0;
            if (vpView != 1) {
                FpPose.write(ap, s, baseModel, solved, driver);
                // Prevent GripIK.check and seatYieldedModel from overwriting the solved 3P mounted pose.
                GripIK.expected.remove(ap);
                GripIK.supinePost.remove(ap);
                GripIK.frontPost.remove(ap);
            }
            applied++;
        } catch (Throwable e) {
            errors++;
            lastError = e.toString();
        } finally {
            nanos += System.nanoTime() - t0;
        }
    }

    // Hardship owns the prone base animation. The mounted pose only solves the upper body over that base.
    private static boolean hardshipProne(IsoGameCharacter c, Request r) {
        return r != null && r.steadyProne && c.getVariableBoolean("TWHIFloor")
                && "prone".equals(c.getVariableString("HIPose"))
                && emptyVariable(c, "HIDown") && emptyVariable(c, "HIWall") && emptyVariable(c, "HIFence")
                && (!(c instanceof zombie.characters.IsoPlayer p) || !p.isPlayerMoving());
    }

    private static boolean emptyVariable(IsoGameCharacter c, String name) {
        String value = c.getVariableString(name);
        return value == null || value.isEmpty();
    }

    private static void updateLiveLook(IsoGameCharacter c, Request r) {
        double yawRad = vpLookYaw();
        double pitchRad = vpLookPitch();
        if (!Double.isFinite(yawRad)) {
            return;
        }
        double mountYawRad = Math.toRadians(r.yawDeg);
        double dYawDeg = Math.toDegrees(FpPose.wrapSigned(yawRad - mountYawRad));
        double clampedDYaw = Math.max(r.yawMinDeg, Math.min(r.yawMaxDeg, dYawDeg));
        r.lookYawRad = FpPose.wrapSigned(mountYawRad + Math.toRadians(clampedDYaw));
        if (Double.isFinite(pitchRad)) {
            double pDeg = Math.toDegrees(pitchRad);
            double clampedPDeg = Math.max(r.pitchMinDeg, Math.min(r.pitchMaxDeg, pDeg));
            r.lookPitchRad = Math.toRadians(clampedPDeg);
        }
    }

    // ------------------------------------------------------------------ Viewpoint First-Person hook (FpPose.firstPerson)

    /**
     * Adjusts the first-person weapon state when mounted in Viewpoint first person.
     * In FpPose.firstPerson, P already holds Tarkov's exact idle hip pose at adsW == 0 and Tarkov's
     * exact sight-channel ADS pose (adsPose(sight) + keepOut) at adsW == 1, with wall obstacle
     * retreat suppressed by (1 - mountWeight) and mounted recoil/sway reduction applied by FpRecoil.
     * Matching Tarkov's MountedWeaponCamera (_aimingWeight == 1 -> _currentTargetScopeBonePos),
     * we preserve P's eye-space translation and sight alignment without shifting the weapon along
     * the view ray (which would move the eye behind the receiver/stock or pull long bipod weapons
     * backward into the camera during hip-to-ADS transitions).
     */
    public static double[] firstPersonPose(IsoGameCharacter c, AnimationPlayer ap, FpPose.Request fpReq,
            double[] eye, double[] P, double adsW) {
        if (!enabled || c == null || ap == null || eye == null || P == null) {
            return P;
        }
        Request r = requests.get(c);
        if (r == null || c.getPrimaryHandItem() != r.item || !FpPose.freshFrame(r.stampFrame, FpRecoil.worldFrame()) || r.weight <= 1e-4) {
            return P;
        }
        double w = r.weight;
        double[] P_out = P.clone();
        r.lastFpContactErrMm = 0.0;
        if (fpReq != null) {
            if (fpReq.eye != null && fpReq.eye.length >= 8 && w > 0.5) {
                fpReq.eye[7] = 1.0; // world-locked latch mode while mounted
            }
        }
        fpApplied++;
        return P_out;
    }

    /**
     * Independent post-layer measurement hook invoked at the end of GripIK.onModel after
     * MountPose.onModel, FpPose.onModel, PanicSway.onModel, GripIK.check, and ArmNatural.onModel
     * have all finished writing the character skeleton.
     * Reads the actual rendered bone matrices via FpPose.readSkeletonAndModel and measures:
     *   - wallGapZMm: vertical clearance in mm between rendered weapon/bipod contact point and
     *     the game's wall top (r.height) or ground (0.0 m).
     *   - wallGapHorizMm: horizontal distance in mm in game world coordinates between the rendered
     *     weapon/bipod contact point and the point it rests on (r.restX, r.restY; the mount point r.px, r.py
     *     unless the weapon turned about the shoulder on top of its support).
     *   - renderLeftMissMm / renderRightMissMm: distance in mm between rendered hand bones
     *     (Bip01_L_Hand, Bip01_R_Hand) and their grip targets on the rendered weapon (Bip01_Prop1).
     *   - renderTorsoDepthMm: max arm/wrist torso penetration depth in mm on the rendered skeleton.
     */
    public static void afterAllLayers(Object self) {
        if (!(self instanceof AnimationPlayer ap) || ap.parentPlayer != null) {
            return;
        }
        IsoGameCharacter c = ap.getIsoGameCharacter();
        if (c == null || ap != c.getAnimationPlayer()) {
            return;
        }
        MountNaturalPose.afterAllLayers(c, ap);
        if (!enabled || requests.isEmpty()) return;
        Request r = requests.get(c);
        if (r == null || c.getPrimaryHandItem() != r.item || !FpPose.freshFrame(r.stampFrame, FpRecoil.worldFrame()) || r.weight <= 1e-4) {
            return;
        }
        try {
            double[][][] holder = new double[1][][];
            FpPose.Skeleton s = FpPose.readSkeletonAndModel(ap, holder);
            if (!validPoseSkeleton(s, holder[0]) || !validRequestInputs(r)) {
                return;
            }
            double cx = c.getX(), cy = c.getY(), cz = c.getZ(), a = ap.getRenderedAngle();
            if (!Double.isFinite(cx) || !Double.isFinite(cy) || !Double.isFinite(cz) || !Double.isFinite(a)) {
                return;
            }
            double[][] ren = holder[0];
            double[] P_ren = ren[s.prop];
            double[] LH_ren = ren[s.lh];
            double[] RH_ren = ren[s.rh];
            double[] UA_ren = ren[s.ua];
            double[] FA_ren = ren[s.fa];
            double[] RUA_ren = ren[s.rua];
            double[] RFA_ren = ren[s.rfa];

            int vpView = c instanceof zombie.characters.IsoPlayer pl && pl.isLocalPlayer() && c.getVehicle() == null
                    ? ViewpointBridge.state() : 0;
            // In Viewpoint FP (vpView == 1), FpPose places P_ren in eye space for the first-person camera,
            // while r.lastSolvedProp1 holds the 3P world-mounted weapon matrix on the surface/ground.
            // Measure world-geometry wall/ground gap from P_ren in 3P/isometric, and from r.lastSolvedProp1 in FP.
            double[] P_world = (vpView == 1 && validModelMatrix(r.lastSolvedProp1)) ? r.lastSolvedProp1 : P_ren;
            double[] cModel = GripIK.point(P_world, r.contactProp1[0], r.contactProp1[1], r.contactProp1[2]);

            double cs = Math.cos(a), sn = Math.sin(a);
            double worldX = cx + 1.5 * (-cs * cModel[0] - sn * cModel[2]);
            double worldY = cy + 1.5 * (-sn * cModel[0] + cs * cModel[2]);
            double contactHeightM = cModel[1] / 0.578;
            double liftM = vpFenceTopOffsetM(r, vpView);
            double surfaceHeightM = (Double.isFinite(r.height) && (r.height > 1e-4 || r.kind == KIND_BIPOD_GROUND)
                    ? r.height : (r.pz - cz) * 2.8252479815455596) + liftM;

            r.renderContactHeightMm = contactHeightM * 1000.0;
            r.renderSurfaceHeightMm = surfaceHeightM * 1000.0;
            r.renderWallGapZMm = (contactHeightM - surfaceHeightM) * 1000.0;
            // In prone bipod_ground, the physical support is the horizontal floor plane at z = surfaceHeightM;
            // on walls (surface / bipod_surface), measure horizontal distance to the wall edge (r.px, r.py).
            r.renderWallGapHorizMm = (r.kind == KIND_BIPOD_GROUND && r.steadyProne)
                    ? 0.0
                    : Math.hypot(worldX - (Double.isFinite(r.restX) ? r.restX : r.px),
                            worldY - (Double.isFinite(r.restY) ? r.restY : r.py)) * 1153.4025374855825;
            r.renderWallGap3dMm = Math.hypot(r.renderWallGapHorizMm, r.renderWallGapZMm);

            double mmScale = CM * 0.1;
            if (vpView == 1) {
                FpPose.Request fpReq = FpPose.requests.get(c);
                FpPoseData d = FpPoseData.get();
                FpPoseData.Family fam = (fpReq != null && d != null) ? FpPose.family(d, fpReq) : null;
                if (fpReq != null && fam != null) {
                    double[] hlFp = FpPose.handContact(fam, fpReq, P_ren, c.isFemale(), 0);
                    double[] hrFp = FpPose.handContact(fam, fpReq, P_ren, c.isFemale(), 1);
                    r.renderLeftMissMm = GripIK.dist(GripIK.pos(LH_ren), GripIK.pos(hlFp)) / mmScale;
                    r.renderRightMissMm = GripIK.dist(GripIK.pos(RH_ren), GripIK.pos(hrFp)) / mmScale;
                } else if (fpReq != null) {
                    r.renderLeftMissMm = fpReq.handMiss * 10.0;
                    r.renderRightMissMm = 0.0;
                }
            } else {
                double[] hlGoal = (r.activeManipSide == 1 && r.lastWorkGoalPos != null)
                        ? r.lastWorkGoalPos
                        : GripIK.point(P_ren, r.leftProp1[3], r.leftProp1[7], r.leftProp1[11]);
                double[] hrGoal = (r.activeManipSide == 2 && r.lastWorkGoalPos != null)
                        ? r.lastWorkGoalPos
                        : GripIK.point(P_ren, r.rightPosProp1[0], r.rightPosProp1[1], r.rightPosProp1[2]);
                r.renderLeftMissMm = GripIK.dist(GripIK.pos(LH_ren), hlGoal) / mmScale;
                r.renderRightMissMm = GripIK.dist(GripIK.pos(RH_ren), hrGoal) / mmScale;
                r.lastContactErrMm = r.renderWallGap3dMm;
                r.lastLeftMissMm = r.renderLeftMissMm;
                r.lastRightMissMm = r.renderRightMissMm;
            }
            double[][] torso = c.isFemale() ? GripIK.TORSO_F : GripIK.TORSO_M;
            double dL = GripIK.armDepth(ren, s.chain, GripIK.pos(UA_ren), GripIK.pos(FA_ren), GripIK.pos(LH_ren), torso);
            double dR = GripIK.armDepth(ren, s.chain, GripIK.pos(RUA_ren), GripIK.pos(RFA_ren), GripIK.pos(RH_ren), torso);
            r.renderTorsoDepthMm = Math.max(dL, dR) / mmScale;
            if (vpView != 1) {
                r.lastTorsoDepthMm = r.renderTorsoDepthMm;
            }
        } catch (Throwable ignored) {
        }
    }

    // ------------------------------------------------------------------ Pure offline & runtime solver

    /**
     * Offline entry point for tools/check_mount_pose.py: runs the exact same 3P solver on raw bone arrays
     * without requiring a live AnimationPlayer or OpenGL context.
     *
     * outMetrics[0] = surface contact error (mm)
     * outMetrics[1] = left hand grip error (mm)
     * outMetrics[2] = right hand grip error (mm)
     * outMetrics[3] = max arm/wrist torso penetration depth (mm, <= 0 means clear)
     */
    public static double[][] solveOffline(double[][] baseModel, int[] parent, int[] chain, int head,
            int lc, int ua, int fa, int lh, int rc, int rua, int rfa, int rh, int prop, int prop2,
            boolean female, double charX, double charY, double charZ, double renderedAngle,
            Request r, double[] outMetrics) {
        return solveOffline(baseModel, parent, chain, head, lc, ua, fa, lh, rc, rua, rfa, rh, prop, prop2,
                female, charX, charY, charZ, renderedAngle, r, false, outMetrics);
    }

    /** Runtime input keeps its current upstream Prop1; the old overload remains a bare-clip fixture. */
    public static double[][] solveOffline(double[][] baseModel, int[] parent, int[] chain, int head,
            int lc, int ua, int fa, int lh, int rc, int rua, int rfa, int rh, int prop, int prop2,
            boolean female, double charX, double charY, double charZ, double renderedAngle,
            Request r, boolean inputTransferred, double[] outMetrics) {
        boolean[] driver = baseModel == null ? null : new boolean[baseModel.length];
        return solveCore(baseModel, parent, chain, head, lc, ua, fa, lh, rc, rua, rfa, rh, prop, prop2,
                -1, -1, -1, -1, female, charX, charY, charZ, renderedAngle, r, -1.0, driver, outMetrics, inputTransferred, null);
    }

    private static double[][] rejectSolve(Request r, double[] outMetrics) {
        if (r != null) {
            r.wholeBody = false;
            r.restX = Double.NaN;
            r.restY = Double.NaN;
            r.restSlideMm = Double.NaN;
            r.body.invalidate();
        }
        if (outMetrics != null) {
            java.util.Arrays.fill(outMetrics, Double.NaN);
        }
        return null;
    }

    static double[][] solveCore(double[][] baseModel, int[] parent, int[] chain, int head,
            int lc, int ua, int fa, int lh, int rc, int rua, int rfa, int rh, int prop, int prop2,
            int lf0, int lf1, int rf0, int rf1, boolean female,
            double charX, double charY, double charZ, double renderedAngle,
            Request r, double dt, boolean[] driver, double[] outMetrics, boolean inputTransferred, IsoGameCharacter character) {
        if (!validPoseMatrices(baseModel, parent)
                || !validRoleIndices(baseModel.length, chain, head, lc, ua, fa, lh, rc, rua, rfa, rh, prop, prop2)
                || !Double.isFinite(charX) || !Double.isFinite(charY) || !Double.isFinite(charZ) || !Double.isFinite(renderedAngle)
                || !validRequestInputs(r)
                || driver == null || driver.length != baseModel.length) {
            return rejectSolve(r, outMetrics);
        }
        if (GripIK.dist(GripIK.pos(baseModel[fa]), GripIK.pos(baseModel[ua])) <= 1e-4
                || GripIK.dist(GripIK.pos(baseModel[lh]), GripIK.pos(baseModel[fa])) <= 1e-4
                || GripIK.dist(GripIK.pos(baseModel[rfa]), GripIK.pos(baseModel[rua])) <= 1e-4
                || GripIK.dist(GripIK.pos(baseModel[rh]), GripIK.pos(baseModel[rfa])) <= 1e-4) {
            return rejectSolve(r, outMetrics);
        }
        int n = baseModel.length;
        double[][] locals = new double[n][];
        for (int i = 0; i < n; i++) {
            int p = parent[i];
            locals[i] = p < 0 ? baseModel[i].clone() : GripIK.mulNew(GripIK.inverse(baseModel[p]), baseModel[i]);
        }

        double w = GripIK.clamp(r.weight);
        double[] P0 = baseModel[prop];
        double[] HR0 = baseModel[rh];
        double[] HL0 = baseModel[lh];
        double[][] torso = female ? GripIK.TORSO_F : GripIK.TORSO_M;

        int vpView = localViewpointState(character);
        if (inputTransferred && w <= 0.0) {
            double wz0 = effectiveWorldZ(r, charZ, vpView);
            double[] mPt0 = FpPose.worldToModel(r.px - charX, r.py - charY, wz0 - charZ, renderedAngle);
            int[][] legs0 = (r.steadyProne || r.kind == KIND_BIPOD_GROUND) ? null : MountBody.legs(parent, chain);
            boolean expectWhole0 = legs0 != null && parent[chain[0]] >= 0;
            if (expectWhole0) {
                if (GripIK.dist(GripIK.pos(baseModel[legs0[0][1]]), GripIK.pos(baseModel[legs0[0][0]])) <= 1e-4
                        || GripIK.dist(GripIK.pos(baseModel[legs0[0][2]]), GripIK.pos(baseModel[legs0[0][1]])) <= 1e-4
                        || GripIK.dist(GripIK.pos(baseModel[legs0[1][1]]), GripIK.pos(baseModel[legs0[1][0]])) <= 1e-4
                        || GripIK.dist(GripIK.pos(baseModel[legs0[1][2]]), GripIK.pos(baseModel[legs0[1][1]])) <= 1e-4
                        || GripIK.dist(GripIK.pos(baseModel[chain[3]]), GripIK.pos(baseModel[chain[0]])) <= 1e-4) {
                    return rejectSolve(r, outMetrics);
                }
            }
            r.restX = r.px;
            r.restY = r.py;
            r.restSlideMm = 0.0;
            r.lastContactModel = mPt0;
            r.wholeBody = expectWhole0;
            MountBody.State b = r.body;
            b.flexDeg = 0.0;
            b.sideDeg = 0.0;
            b.twistDeg = 0.0;
            b.unreachedTurnDeg = 0.0;
            b.dropMm = 0.0;
            b.forwardMm = 0.0;
            b.lateralMm = 0.0;
            b.residualMm = 0.0;
            b.rideMm = 0.0;
            b.farMm = 0.0;
            b.asideMm = 0.0;
            b.lockYawDeg = 0.0;
            b.kneeMinDeg = MountBody.baseKneeMinDeg(baseModel, legs0);
            double[][] untouched = new double[n][];
            for (int i = 0; i < n; i++) {
                untouched[i] = baseModel[i].clone();
            }
            if (outMetrics != null && outMetrics.length >= 4) {
                double[] c0 = GripIK.point(P0, r.contactProp1[0], r.contactProp1[1], r.contactProp1[2]);
                double mmScale = CM * 0.1;
                outMetrics[0] = GripIK.dist(c0, mPt0) / mmScale;
                outMetrics[1] = 0.0;
                outMetrics[2] = 0.0;
                double maxDepth = Math.max(
                        GripIK.armDepth(baseModel, chain, GripIK.pos(baseModel[ua]), GripIK.pos(baseModel[fa]), GripIK.pos(HL0), torso),
                        GripIK.armDepth(baseModel, chain, GripIK.pos(baseModel[rua]), GripIK.pos(baseModel[rfa]), GripIK.pos(HR0), torso));
                outMetrics[3] = maxDepth / mmScale;
                if (!finiteArray(outMetrics, 4)) {
                    return rejectSolve(r, outMetrics);
                }
            }
            return untouched;
        }

        // Coherent post-GripIK.onBlend weapon/hand/prop2/chest snapshot (immune to Viewpoint 3P ArmsPitch)
        double[][] mb = GripIK.MOUNT_BLEND.get();
        double[] P0_b = mb != null && mb.length >= 1 && validModelMatrix(mb[0]) ? mb[0] : P0;
        double[] HL0_b = mb != null && mb.length >= 2 && validModelMatrix(mb[1]) ? mb[1] : HL0;
        double[] HR0_b = mb != null && mb.length >= 3 && validModelMatrix(mb[2]) ? mb[2] : HR0;
        double[] P2_b = mb != null && mb.length >= 4 && validModelMatrix(mb[3]) ? mb[3]
                : (prop2 >= 0 && prop2 < n && validModelMatrix(baseModel[prop2]) ? baseModel[prop2] : null);
        double[] CH0_b = mb != null && mb.length >= 5 && validModelMatrix(mb[4]) ? mb[4] : baseModel[chain[2]];

        // Free seated weapon matrix
        double[] P_free = P0.clone();
        if (!inputTransferred && r.dR != null) {
            GripIK.setPos(P_free, GripIK.add(GripIK.pos(P0), GripIK.rot(P0, r.dR)));
        }

        int effManip = w > 0.35
                ? detectManipSide(character, character == null ? null : character.getAnimationPlayer(), r, P0_b, HL0_b, HR0_b)
                : 0;
        if (effManip != 0) {
            r.lastManipSide = effManip;
        }
        double manipTarget = effManip != 0 ? 1.0 : 0.0;
        if (dt <= 0.0) {
            r.manipW = manipTarget;
        } else {
            r.manipW += (manipTarget - r.manipW) * (1.0 - Math.exp(-dt / 0.07));
            if (r.manipW < 1e-5) {
                r.manipW = 0.0;
            } else if (r.manipW > 1.0 - 1e-5) {
                r.manipW = 1.0;
            }
        }
        int manipSide = r.manipW > 1e-4 ? (effManip != 0 ? effManip : (r.lastManipSide == 2 ? 2 : 1)) : 0;
        r.activeManipSide = manipSide;
        r.lastWorkGoalPos = null;

        boolean expectWholeBody = !r.steadyProne && r.kind != KIND_BIPOD_GROUND
                && MountBody.legs(parent, chain) != null && parent[chain[0]] >= 0;
        boolean freezeBodyAngle = r.manipW > 1e-4;
        double[][] baseForBody = baseModel;
        double[] pFreeForBody = P_free;
        if (expectWholeBody) {
            if (w > 0.95 && effManip == 0 && r.manipW < 1e-3) {
                double[] L_cap = MountBody.lock(r.body, w, charX, charY, renderedAngle, false);
                if (validModelMatrix(L_cap)) {
                    r.steadyPFreeLocked = P_free.clone();
                    if (r.steadyBaseLocked == null || r.steadyBaseLocked.length != n) {
                        r.steadyBaseLocked = new double[n][];
                    }
                    for (int i = 0; i < n; i++) {
                        r.steadyBaseLocked[i] = baseModel[i].clone();
                    }
                }
            } else if (r.manipW > 1e-4) {
                if (r.steadyPFreeLocked != null && r.steadyBaseLocked != null
                        && r.steadyBaseLocked.length == n) {
                    pFreeForBody = r.manipW >= 1.0 - 1e-5 ? r.steadyPFreeLocked.clone()
                            : FpPose.interp(P_free, r.steadyPFreeLocked, r.manipW);
                    baseForBody = new double[n][];
                    for (int i = 0; i < n; i++) {
                        baseForBody[i] = r.manipW >= 1.0 - 1e-5 ? r.steadyBaseLocked[i].clone()
                                : FpPose.interp(baseModel[i], r.steadyBaseLocked[i], r.manipW);
                    }
                } else {
                    double[] uprightFree = synthesiseSteadyFree(baseModel, chain, r.rightPosProp1, GripIK.columnScales(P0));
                    pFreeForBody = r.manipW >= 1.0 - 1e-5 ? uprightFree : FpPose.interp(P_free, uprightFree, r.manipW);
                }
            }
        }

        // Mounted weapon matrix in character model space
        double wz = effectiveWorldZ(r, charZ, vpView);
        double[] M_pt = FpPose.worldToModel(r.px - charX, r.py - charY, wz - charZ, renderedAngle);
        double[] scales = GripIK.columnScales(P0);
        r.restX = r.px;
        r.restY = r.py;
        double[] rest = restOnTop(baseForBody, parent, chain, pFreeForBody, scales, w, charX, charY, renderedAngle, r);
        if (rest != null) {
            M_pt = FpPose.worldToModel(rest[0] - charX, rest[1] - charY, wz - charZ, renderedAngle);
            r.restX = rest[0];
            r.restY = rest[1];
        }
        r.restSlideMm = Math.hypot(r.restX - r.px, r.restY - r.py) * CELL_M * 1000.0;
        double[] P_mount = buildMountMatrix(M_pt, r.lookYawRad, r.lookPitchRad, renderedAngle, r.contactProp1, scales);

        double[] pel0 = GripIK.pos(baseModel[chain[0]]);
        double[] nk0 = GripIK.pos(baseModel[chain[3]]);
        boolean proneSkel = r.steadyProne && Math.hypot(nk0[0] - pel0[0], nk0[2] - pel0[2]) > 15.0 * CM;
        if (proneSkel) {
            // In prone clips (VPAM_P_Bob_IdleAimRifle), Pelvis sits at the tile origin (0,0,0) while Neck
            // and the shoulders lie ~26 cm (0.45 m) forward along the prone spine. Anchor the horizontal
            // mount contact M_pt in front of the prone shoulder/neck frame while keeping M_pt[1] on the
            // ground/surface height so the deployed bipod feet rest on the ground without pulling the
            // weapon receiver back into the prone torso.
            double[] bore = FpPose.lookModel(r.lookYawRad, r.lookPitchRad, renderedAngle);
            double[] boreH = new double[] {bore[0], 0.0, bore[2]};
            boreH = GripIK.norm(boreH) < 1e-6 ? new double[] {0.0, 0.0, -1.0} : GripIK.normalize(boreH);
            double[] rightH = GripIK.normalize(GripIK.cross(new double[] {0.0, 1.0, 0.0}, boreH));
            double[] wantHR = GripIK.add(nk0, GripIK.add(GripIK.scale(boreH, 6.5 * CM), GripIK.scale(rightH, 5.5 * CM)));
            double[] curHR = GripIK.point(P_mount, r.rightPosProp1[0], r.rightPosProp1[1], r.rightPosProp1[2]);
            M_pt = new double[] {
                M_pt[0] + (wantHR[0] - curHR[0]),
                M_pt[1],
                M_pt[2] + (wantHR[2] - curHR[2])
            };
            P_mount = buildMountMatrix(M_pt, r.lookYawRad, r.lookPitchRad, renderedAngle, r.contactProp1, scales);

            // Ensure left hand target on long handguards remains within prone left-arm + clavicle reach
            double[] L_rel0 = r.leftProp1;
            double[] hlCand = GripIK.point(P_mount, L_rel0[3], L_rel0[7], L_rel0[11]);
            double[] lcPos = GripIK.pos(baseModel[lc]);
            double[] uaPos = GripIK.pos(baseModel[ua]);
            double[] faPos = GripIK.pos(baseModel[fa]);
            double[] lhPos = GripIK.pos(baseModel[lh]);
            double lArmReach = GripIK.dist(faPos, uaPos) + GripIK.dist(lhPos, faPos)
                    + GripIK.dist(uaPos, lcPos) * Math.sin(Math.toRadians(12.0)) - 2e-3;
            double dyL = hlCand[1] - uaPos[1];
            double maxHorizL = Math.sqrt(Math.max(0.01, lArmReach * lArmReach - dyL * dyL));
            double dxL = hlCand[0] - uaPos[0], dzL = hlCand[2] - uaPos[2];
            double curHorizL = Math.hypot(dxL, dzL);
            if (curHorizL > maxHorizL && curHorizL > 1e-6) {
                double pullBack = curHorizL - maxHorizL;
                M_pt = new double[] {
                    M_pt[0] - boreH[0] * pullBack,
                    M_pt[1],
                    M_pt[2] - boreH[2] * pullBack
                };
                P_mount = buildMountMatrix(M_pt, r.lookYawRad, r.lookPitchRad, renderedAngle, r.contactProp1, scales);
            }

            // Ensure prone free-pose start point (P_free) also keeps both grips ahead of Neck capsule during enter/exit blend
            double[] hrFree = GripIK.point(P_free, r.rightPosProp1[0], r.rightPosProp1[1], r.rightPosProp1[2]);
            double[] hlFree = GripIK.point(P_free, L_rel0[3], L_rel0[7], L_rel0[11]);
            double needHr = 6.5 * CM - GripIK.dot(GripIK.sub(hrFree, nk0), boreH);
            double needHl = 9.5 * CM - GripIK.dot(GripIK.sub(hlFree, nk0), boreH);
            double pushFree = Math.max(0.0, Math.max(needHr, needHl));
            if (pushFree > 0.0) {
                GripIK.setPos(P_free, GripIK.add(GripIK.pos(P_free), GripIK.scale(boreH, pushFree)));
            }
        }
        r.lastContactModel = M_pt;

        // Blended weapon matrix P
        double[] pStart = expectWholeBody ? pFreeForBody : P_free;
        double[] P = w >= 1.0 - 1e-9 ? P_mount.clone() : w <= 1e-9 ? pStart.clone() : FpPose.interp(pStart, P_mount, w);

        // Canonical right-hand and left-hand steady grip frames on P
        double[] R_rel = buildRightHandRel(P0_b, HR0_b, r.rightPosProp1, female, r.steadyProne, r, r.manipW > 1e-4 || effManip != 0);
        double[] L_rel = r.leftProp1;
        double[] HR_steady;
        double[] HL_steady;
        if (inputTransferred) {
            double[] invFree = GripIK.inverse(P_free);
            double[] R_free = GripIK.mulNew(invFree, HR0);
            double[] L_free = GripIK.mulNew(invFree, HL0);
            double[] R_w = w >= 1.0 - 1e-9 ? R_rel : FpPose.interp(R_free, R_rel, w);
            double[] L_w = w >= 1.0 - 1e-9 ? L_rel : FpPose.interp(L_free, L_rel, w);
            HR_steady = GripIK.mulNew(P, R_w);
            HL_steady = GripIK.mulNew(P, L_w);
        } else {
            double[] HR_mount = GripIK.mulNew(P_mount, R_rel);
            double[] HL_mount = GripIK.mulNew(P_mount, L_rel);
            HR_steady = w >= 1.0 - 1e-6 ? HR_mount : FpPose.interp(HR0, HR_mount, w);
            HL_steady = w >= 1.0 - 1e-6 ? HL_mount : FpPose.interp(HL0, HL_mount, w);
            // Pin hand target positions strictly to the weapon's grip points at P for every blend weight w
            GripIK.setPos(HR_steady, GripIK.point(P, r.rightPosProp1[0], r.rightPosProp1[1], r.rightPosProp1[2]));
            GripIK.setPos(HL_steady, GripIK.point(P, L_rel[3], L_rel[7], L_rel[11]));
        }

        // Standing and crouched: the whole body follows the stock over both planted feet (MountBody).
        // Prone, and skeletons without legs, lean the upper body only and keep the pelvis where it is.
        double[][] model = !expectWholeBody ? null
                : MountBody.solve(baseForBody, parent, chain, head, P, pFreeForBody, r.buttProp1, r.rightPosProp1,
                        w, charX, charY, renderedAngle, r.raiseToStand, freezeBodyAngle, r.body, driver);
        if (expectWholeBody && model == null) {
            return rejectSolve(r, outMetrics);
        }
        r.wholeBody = model != null;
        if (model == null) {
            model = leanUpperBody(baseModel, locals, parent, chain, head, lc, ua, fa, lh, rc, rua, rfa, rh,
                    P, HR_steady, HL_steady, r, w, dt, torso, driver, proneSkel);
        }

        double[] HR = HR_steady;
        double[] HL = HL_steady;
        double[] mg = character == null ? null : GripIK.mags.get(character);
        boolean isRackOnly = isRackOnlyManip(character, mg);
        if (manipSide != 0 && r.manipW > 1e-4) {
            double[] H_work0_b = manipSide == 1 ? HL0_b : HR0_b;
            double[] H_steady = manipSide == 1 ? HL_steady : HR_steady;
            double[] invP0 = GripIK.inverse(P0_b);
            double[] H_on_P = GripIK.mulNew(P, GripIK.mulNew(invP0, H_work0_b));
            double[] H_on_chest = GripIK.mulNew(model[chain[2]], GripIK.mulNew(GripIK.inverse(CH0_b), H_work0_b));
            double pouchW = computePouchWeight(P0_b, H_work0_b, P2_b, mg, isRackOnly);
            double[] H_manip = pouchW <= 1e-5 ? H_on_P
                    : pouchW >= 1.0 - 1e-5 ? H_on_chest
                    : FpPose.interp(H_on_P, H_on_chest, pouchW);
            int clW = manipSide == 1 ? lc : rc;
            int uaW = manipSide == 1 ? ua : rua;
            int faW = manipSide == 1 ? fa : rfa;
            int hW = manipSide == 1 ? lh : rh;
            int sideIdx = manipSide == 1 ? 0 : 1;
            double[] H_work = r.manipW >= 1.0 - 1e-5 ? H_manip.clone() : FpPose.interp(H_steady, H_manip, r.manipW);
            clampWorkGoal(model, chain, clW, uaW, faW, hW, H_work, P, torso, sideIdx, proneSkel, w, inputTransferred, r.wholeBody, 0.0);
            r.lastWorkGoalPos = GripIK.pos(H_work);
            if (manipSide == 1) {
                HL = H_work;
            } else {
                HR = H_work;
            }
        }

        // Solve right and left arms onto HR and HL with clavicle swing + zero torso penetration
        double rightManipPole = 0.0;
        double leftManipPole = 0.0;
        double[][] rightArm = solveMountedArm(model, chain, rc, rua, rfa, rh, HR, P, torso, 1, proneSkel, w, inputTransferred, r.wholeBody, rightManipPole);
        double[][] leftArm = solveMountedArm(model, chain, lc, ua, fa, lh, HL, P, torso, 0, proneSkel, w, inputTransferred, r.wholeBody, leftManipPole);

        // Verify arm clearance against torso; if either elbow/forearm still grazes the chest, pull chest clear
        double dL = GripIK.armDepth(model, chain, GripIK.pos(leftArm[1]), GripIK.pos(leftArm[2]), GripIK.pos(leftArm[3]), torso);
        double dR = GripIK.armDepth(model, chain, GripIK.pos(rightArm[1]), GripIK.pos(rightArm[2]), GripIK.pos(rightArm[3]), torso);
        if (!r.wholeBody && !proneSkel && Math.max(dL, dR) > 0.0) {
            retreatTorsoFromArms(model, chain, head, leftArm, rightArm, torso, driver);
            rightArm = solveMountedArm(model, chain, rc, rua, rfa, rh, HR, P, torso, 1, false, w, inputTransferred, false, rightManipPole);
            leftArm = solveMountedArm(model, chain, lc, ua, fa, lh, HL, P, torso, 0, false, w, inputTransferred, false, leftManipPole);
        }

        if (character != null) {
            ArmNatural.solved(character, 0, leftArm[4]);
            ArmNatural.solved(character, 1, rightArm[4]);
        }

        int[] armIds = {rc, rua, rfa, rh, lc, ua, fa, lh, prop};
        double[][] armVals = {
            rightArm[0], rightArm[1], rightArm[2], rightArm[3],
            leftArm[0], leftArm[1], leftArm[2], leftArm[3], P
        };
        for (int i = 0; i < armIds.length; i++) {
            model[armIds[i]] = armVals[i];
            driver[armIds[i]] = true;
        }

        // Carry magazine/cartridge bone (Prop2) rigidly with P when seated, or with the working hand when detached
        if (prop2 >= 0 && prop2 < n && parent[prop2] >= 0 && P2_b != null) {
            double[] P2_on_P = GripIK.mulNew(GripIK.mulNew(P, GripIK.inverse(P0_b)), P2_b);
            double carryW = 0.0;
            if (manipSide != 0 && r.manipW > 1e-4 && !isRackOnly) {
                double[] H_work0_b = manipSide == 1 ? HL0_b : HR0_b;
                double dHandMag = GripIK.dist(GripIK.pos(H_work0_b), GripIK.pos(P2_b));
                double handHoldW = GripIK.smooth((26.0 * CM - dHandMag) / (8.0 * CM));
                double detachW = 1.0;
                if (mg != null && mg.length >= 13 && mg[0] == 2) {
                    double[] ownPos = GripIK.pos(GripIK.rows(mg, 1));
                    double[] x2Own = GripIK.pos(GripIK.mulNew(GripIK.inverse(P0_b), P2_b));
                    double dWell = GripIK.dist(x2Own, ownPos);
                    detachW = GripIK.smooth((dWell - 1.0 * CM) / (3.5 * CM));
                }
                carryW = r.manipW * handHoldW * detachW;
            }
            if (carryW > 1e-4) {
                double[] H_work_solved = manipSide == 1 ? leftArm[3] : rightArm[3];
                double[] H_work0_b = manipSide == 1 ? HL0_b : HR0_b;
                double[] P2_on_hand = GripIK.mulNew(H_work_solved, GripIK.mulNew(GripIK.inverse(H_work0_b), P2_b));
                model[prop2] = carryW >= 1.0 - 1e-5 ? P2_on_hand : FpPose.interp(P2_on_P, P2_on_hand, carryW);
            } else {
                model[prop2] = P2_on_P;
            }
            driver[prop2] = true;
        }

        // Propagate hand moves to finger bones
        int[] fIds = {lf0, lf1, rf0, rf1};
        int[] fParents = {lh, lh, rh, rh};
        for (int k = 0; k < 4; k++) {
            int fb = fIds[k];
            int hb = fParents[k];
            if (fb >= 0 && fb < n && parent[fb] == hb) {
                model[fb] = GripIK.mulNew(model[hb], locals[fb]);
            }
        }

        if (outMetrics != null && outMetrics.length >= 4) {
            double[] cSolved = GripIK.point(P, r.contactProp1[0], r.contactProp1[1], r.contactProp1[2]);
            double mmScale = CM * 0.1;
            outMetrics[0] = GripIK.dist(cSolved, M_pt) / mmScale;
            outMetrics[1] = GripIK.dist(GripIK.pos(leftArm[3]), GripIK.pos(HL)) / mmScale;
            outMetrics[2] = GripIK.dist(GripIK.pos(rightArm[3]), GripIK.pos(HR)) / mmScale;
            double maxDepth = Math.max(
                    GripIK.armDepth(model, chain, GripIK.pos(leftArm[1]), GripIK.pos(leftArm[2]), GripIK.pos(leftArm[3]), torso),
                    GripIK.armDepth(model, chain, GripIK.pos(rightArm[1]), GripIK.pos(rightArm[2]), GripIK.pos(rightArm[3]), torso));
            outMetrics[3] = maxDepth / mmScale;
            if (!finiteArray(outMetrics, 4)) {
                java.util.Arrays.fill(driver, false);
                return rejectSolve(r, outMetrics);
            }
        }
        if (!validPoseMatrices(model, parent) || (r.wholeBody && !r.body.hasFiniteMetrics())) {
            java.util.Arrays.fill(driver, false);
            return rejectSolve(r, outMetrics);
        }
        return model;
    }

    private static int detectManipSide(IsoGameCharacter c, AnimationPlayer ap, Request r,
            double[] P0_b, double[] HL0_b, double[] HR0_b) {
        int side = r.manip;
        if (c != null) {
            double[] mg = GripIK.mags.get(c);
            if (mg != null && mg.length >= 1) {
                if (mg[0] == 2) {
                    return 1;
                }
                if (mg[0] == 3 && mg.length >= 14) {
                    return mg[13] > 0.5 ? 2 : 1;
                }
            }
            if (side == 0) {
                String roundHand = c.getVariableString("TWRoundHand");
                String manualKind = c.getVariableString("TWManualKind");
                String roundKind = c.getVariableString("TWRoundKind");
                String util = c.getVariableString("TWWeaponUtility");
                boolean loading = c.getVariableBoolean("isLoading")
                        || c.getVariableBoolean("isReloadingWeapon")
                        || c.getVariableBoolean("isUnloading")
                        || c.getVariableBoolean("TWMagCheck")
                        || c.getVariableBoolean("TWMagDrop")
                        || "Reload".equalsIgnoreCase(c.getVariableString("PerformingAction"));
                boolean racking = c.getVariableBoolean("isRacking");
                if (racking && ("bolt".equalsIgnoreCase(manualKind) || "lever".equalsIgnoreCase(manualKind))) {
                    side = 2;
                } else if ("right".equalsIgnoreCase(roundHand)
                        && (loading || (roundKind != null && !roundKind.isEmpty()))) {
                    side = 2;
                } else if (loading || racking
                        || (util != null && !util.isEmpty())
                        || (roundKind != null && !roundKind.isEmpty())) {
                    side = 3;
                }
            }
        }
        if (side == 0 && ap != null) {
            try {
                AnimationMultiTrack mt = ap.getMultiTrack();
                if (mt != null) {
                    for (AnimationTrack t : mt.getTracks()) {
                        if (t == null || t.getBlendWeight() <= 0.05f) {
                            continue;
                        }
                        String cn = t.getClip() != null ? t.getClip().name : t.getName();
                        if (cn == null) {
                            continue;
                        }
                        if (cn.startsWith("TWReload_")) {
                            side = 1;
                            break;
                        }
                        if ("Bob_Reload_Bolt_Rack".equals(cn)
                                || "Bob_Reload_Lever_Rack".equals(cn)
                                || "Bob_Reload_Lever_AimRack".equals(cn)) {
                            side = 2;
                            break;
                        }
                        if (cn.startsWith("TWRound_")
                                || "Bob_Reload_Shotgun_Load".equals(cn)
                                || cn.startsWith("TWUtility_")) {
                            side = 3;
                        }
                    }
                }
            } catch (Throwable ignored) {
            }
        }
        if (side == 3) {
            double[] invP0 = GripIK.inverse(P0_b);
            double dL0 = GripIK.dist(GripIK.pos(GripIK.mulNew(invP0, HL0_b)), GripIK.pos(r.leftProp1));
            double dR0 = GripIK.dist(GripIK.pos(GripIK.mulNew(invP0, HR0_b)), r.rightPosProp1);
            if (dR0 > dL0 + 2.5 * CM) {
                return 2;
            }
            if (dL0 > dR0 + 2.5 * CM) {
                return 1;
            }
            return r.lastManipSide == 2 ? 2 : 1;
        }
        return side == 1 || side == 2 ? side : 0;
    }

    private static boolean isRackOnlyManip(IsoGameCharacter c, double[] mg) {
        if (mg != null && mg.length >= 1) {
            if (mg[0] == 3) {
                return true;
            }
            if (mg[0] == 2) {
                return false;
            }
        }
        if (c == null) {
            return false;
        }
        boolean loading = c.getVariableBoolean("isLoading")
                || c.getVariableBoolean("isUnloading")
                || c.getVariableBoolean("TWMagCheck")
                || c.getVariableBoolean("TWMagDrop")
                || "Reload".equalsIgnoreCase(c.getVariableString("PerformingAction"));
        String roundKind = c.getVariableString("TWRoundKind");
        return c.getVariableBoolean("isRacking") && !loading && (roundKind == null || roundKind.isEmpty());
    }

    private static double computePouchWeight(double[] P0_b, double[] H_work0_b, double[] P2_b, double[] mg, boolean isRackOnly) {
        if (isRackOnly) {
            return 0.0;
        }
        double[] invP0 = GripIK.inverse(P0_b);
        if (mg != null && mg.length >= 13 && mg[0] == 2 && P2_b != null) {
            double[] ownPos = GripIK.pos(GripIK.rows(mg, 1));
            double[] x2Own = GripIK.pos(GripIK.mulNew(invP0, P2_b));
            double dWell = GripIK.dist(x2Own, ownPos);
            return GripIK.smooth((dWell - 14.0 * CM) / (16.0 * CM));
        }
        double[] hInP0 = GripIK.pos(GripIK.mulNew(invP0, H_work0_b));
        double dSeg = GripIK.segmentDistance(hInP0, new double[] {0.0, -24.0 * CM, -4.0 * CM}, new double[] {0.0, 44.0 * CM, -2.0 * CM});
        return GripIK.smooth((dSeg - 15.0 * CM) / (15.0 * CM));
    }

    private static double[] synthesiseSteadyFree(double[][] baseModel, int[] chain, double[] rightPosProp1, double[] scales) {
        double[] nk = GripIK.pos(baseModel[chain[3]]);
        double sx = scales != null && scales.length >= 3 && scales[0] > 1e-6 ? scales[0] : 1.0;
        double sy = scales != null && scales.length >= 3 && scales[1] > 1e-6 ? scales[1] : 1.0;
        double sz = scales != null && scales.length >= 3 && scales[2] > 1e-6 ? scales[2] : 1.0;
        // Canonical character model-space forward bore = (0, 0, -1), right = (-1, 0, 0), up = (0, 1, 0)
        double[] P = new double[] {
            -sx, 0.0, 0.0, 0.0,
            0.0, 0.0, sy, 0.0,
            0.0, -sy, 0.0, 0.0,
            0.0, 0.0, 0.0, 1.0
        };
        P[2] = 0.0; P[6] = sz; P[10] = 0.0;
        P[1] = 0.0; P[5] = 0.0; P[9] = -sy;
        double[] wantHR = new double[] {nk[0] - 6.5 * CM, nk[1] - 9.0 * CM, nk[2] - 18.0 * CM};
        GripIK.setPos(P, GripIK.sub(wantHR, GripIK.rot(P, rightPosProp1)));
        return P;
    }

    private static void clampWorkGoal(double[][] model, int[] chain, int cl, int ua, int fa, int h,
            double[] goal, double[] P, double[][] torso, int side, boolean proneSkel,
            double w, boolean inputTransferred, boolean wholeBody, double manipPoleW) {
        double armBlend = inputTransferred ? w : 1.0;
        double[] LC = model[cl], UA = model[ua], FA = model[fa], H = model[h];
        double l1 = GripIK.dist(GripIK.pos(FA), GripIK.pos(UA));
        double l2 = GripIK.dist(GripIK.pos(H), GripIK.pos(FA));
        double minReach = Math.abs(l1 - l2) + 4e-3;
        double maxReach = l1 + l2 - 3e-3;
        double maxClav = (proneSkel ? Math.toRadians(12.0) : MAX_CLAVICLE_MOUNT) * armBlend;
        double[] gp = GripIK.pos(goal);

        double[] pPel = GripIK.pos(model[chain[0]]), pNeck = GripIK.pos(model[chain[3]]);
        double[] spineAxis = GripIK.sub(pNeck, pPel);
        spineAxis = GripIK.norm(spineAxis) < 1e-6 ? new double[] {0.0, 1.0, 0.0} : GripIK.normalize(spineAxis);
        double[] spineMid = GripIK.lerp(GripIK.pos(model[chain[1]]), GripIK.pos(model[chain[2]]), 0.5);
        double[] toSh = GripIK.sub(GripIK.pos(UA), spineMid);
        toSh = GripIK.sub(toSh, GripIK.scale(spineAxis, GripIK.dot(toSh, spineAxis)));
        double[] sideOut = GripIK.norm(toSh) < 1e-6
                ? new double[] {side == 0 ? 1.0 : -1.0, 0.0, 0.0}
                : GripIK.normalize(toSh);
        double[] latLeft = side == 0 ? sideOut : GripIK.scale(sideOut, -1.0);
        double[] antOut = GripIK.cross(spineAxis, latLeft);
        antOut = GripIK.norm(antOut) < 1e-6 ? new double[] {0.0, 0.0, -1.0} : GripIK.normalize(antOut);
        double[] defaultOut = proneSkel
                ? GripIK.normalize(GripIK.add(GripIK.scale(sideOut, 0.88), GripIK.scale(spineAxis, 0.47)))
                : GripIK.normalize(GripIK.add(GripIK.scale(antOut, 0.65), GripIK.scale(sideOut, 0.76)));

        // 1. Push working wrist strictly outside the torso capsule
        for (int it = 0; it < 10; it++) {
            double depth = GripIK.torsoDepth(model, chain, gp, GripIK.R_WRIST, torso) - GripIK.CLEAR_TOL;
            if (depth <= -1e-3) {
                break;
            }
            double[] spineRef = GripIK.lerp(GripIK.pos(model[chain[1]]), GripIK.pos(model[chain[2]]), 0.5);
            double[] rad = GripIK.sub(gp, spineRef);
            rad = GripIK.sub(rad, GripIK.scale(spineAxis, GripIK.dot(rad, spineAxis)));
            double[] away = (proneSkel || GripIK.norm(rad) < 2.0 * CM) ? defaultOut
                    : GripIK.normalize(GripIK.add(GripIK.normalize(rad), GripIK.scale(defaultOut, 0.75)));
            gp = GripIK.add(gp, GripIK.scale(away, Math.max(1.2 * CM, depth + 0.9 * CM)));
        }

        // 2. Clamp inside rigid 2-bone reach and ensure the 2-bone arm itself has a torso-clearing elbow swivel
        for (int it = 0; it < 24; it++) {
            double[] uaPos = GripIK.pos(UA);
            double theta = GripIK.clavicleAngle(LC, UA, FA, H, gp, maxClav);
            if (theta > 0.0) {
                double[] axis = GripIK.cross(GripIK.sub(uaPos, GripIK.pos(LC)), GripIK.sub(gp, GripIK.pos(LC)));
                if (GripIK.norm(axis) > 1e-9) {
                    uaPos = GripIK.pos(GripIK.mulNew(GripIK.rigid(GripIK.normalize(axis), theta, GripIK.pos(LC)), UA));
                }
            }
            gp = GripIK.clampShell(gp, uaPos, minReach, maxReach);
            GripIK.setPos(goal, gp);
            double[][] testArm = solveMountedArm(model, chain, cl, ua, fa, h, goal, P, torso, side, proneSkel, w, inputTransferred, wholeBody, manipPoleW);
            double remDepth = GripIK.armDepth(model, chain, GripIK.pos(testArm[1]), GripIK.pos(testArm[2]), GripIK.pos(testArm[3]), torso);
            if (remDepth <= -1e-4) {
                break;
            }
            if (it >= 6) {
                double[] outDir = GripIK.normalize(GripIK.add(
                        GripIK.scale(sideOut, 0.80),
                        GripIK.scale(proneSkel ? spineAxis : antOut, 0.50)));
                double[] safeGoal = GripIK.add(uaPos, GripIK.scale(outDir, 0.92 * maxReach));
                gp = GripIK.lerp(gp, safeGoal, 0.45);
            } else {
                gp = GripIK.add(gp, GripIK.scale(defaultOut, Math.max(1.5 * CM, remDepth + 1.0 * CM)));
            }
        }
        GripIK.setPos(goal, gp);
    }

    /** Safe half-extents (hu, hv) and max slide travel (cells) inside the physical support top rectangle. */
    static double[] restLimits(double[] top, int kind, String bipodTpl, String surfaceKind) {
        if (kind == KIND_BIPOD_SURFACE) {
            BipodStateData.Entry e = bipodTpl == null ? null : BipodStateData.ROWS.get(bipodTpl);
            double footHalfM = e != null && Double.isFinite(e.footHalfWidthM()) && e.footHalfWidthM() > 0.0
                    ? e.footHalfWidthM() : 0.14;
            double inset = (footHalfM + BIPOD_EDGE_MARGIN_M) / CELL_M;
            // On a thin wall/fence cap (half-thickness <= inset), keep the bipod centered on the cap.
            double hu = top[4] > inset ? top[4] - inset : 0.0;
            double hv = top[5] > inset ? top[5] - inset : 0.0;
            return new double[] {hu, hv, BIPOD_REST_TRAVEL};
        }
        double baseInset = "fence".equals(surfaceKind) ? FENCE_REST_INSET : REST_INSET;
        double hu = top[4] - Math.min(baseInset, 0.5 * top[4]);
        double hv = top[5] - Math.min(baseInset, 0.5 * top[5]);
        return new double[] {hu, hv, REST_TRAVEL};
    }

    /**
     * A weapon lying on top of a support turns about the shoulder that holds it: its rest point travels
     * over the top under the stock of the planted body, instead of the stock swinging the body about a
     * fixed point. Returns the rest point in world cells, or null to keep the point of the request
     * (no top, prone, ground, or a skeleton MountBody does not carry).
     */
    private static double[] restOnTop(double[][] baseModel, int[] parent, int[] chain, double[] P_free, double[] scales,
            double w, double charX, double charY, double renderedAngle, Request r) {
        double[] top = r.top;
        if (top == null || r.steadyProne || r.kind == KIND_BIPOD_GROUND) {
            return null;
        }
        double[] bore = FpPose.lookModel(r.lookYawRad, r.lookPitchRad, renderedAngle);
        double[] shoulder = MountBody.restStock(baseModel, parent, chain, P_free, bore, r.buttProp1, r.rightPosProp1,
                w, charX, charY, renderedAngle, r.manipW > 1e-4, r.body);
        if (shoulder == null) {
            return null;
        }
        // Stock of a weapon whose rest point sits at the origin: the rest point belongs that far from the shoulder.
        double[] arm = MountBody.stock(
                buildMountMatrix(new double[3], r.lookYawRad, r.lookPitchRad, renderedAngle, r.contactProp1, scales),
                r.buttProp1, r.rightPosProp1);
        double x = shoulder[0] - arm[0], z = shoulder[2] - arm[2];
        double cs = Math.cos(renderedAngle), sn = Math.sin(renderedAngle);
        double wx = charX + 1.5 * (-cs * x - sn * z) - top[0];
        double wy = charY + 1.5 * (-sn * x + cs * z) - top[1];
        double[] lim = restLimits(top, r.kind, r.bipodTpl, r.surfaceKind);
        double hu = lim[0], hv = lim[1], maxTravel = lim[2];
        // Clamp travel anchor inside the safe support footprint so travel caps never pull bipod feet past wall edges.
        double apx = r.px - top[0], apy = r.py - top[1];
        double au = Math.max(-hu, Math.min(hu, apx * top[2] + apy * top[3]));
        double av = Math.max(-hv, Math.min(hv, -apx * top[3] + apy * top[2]));
        double ax = top[0] + au * top[2] - av * top[3], ay = top[1] + au * top[3] + av * top[2];
        double du = Math.max(-hu, Math.min(hu, wx * top[2] + wy * top[3]));
        double dv = Math.max(-hv, Math.min(hv, -wx * top[3] + wy * top[2]));
        double rx = top[0] + du * top[2] - dv * top[3], ry = top[1] + du * top[3] + dv * top[2];
        double far = Math.hypot(rx - ax, ry - ay);
        if (far > maxTravel) {
            rx = ax + (rx - ax) * maxTravel / far;
            ry = ay + (ry - ay) * maxTravel / far;
        }
        return new double[] {rx, ry};
    }

    public static double[] buildMountMatrix(double[] M_pt, double yawRad, double pitchRad, double renderedAngle,
            double[] contactProp1, double[] scales) {
        double[] bore = FpPose.lookModel(yawRad, pitchRad, renderedAngle);
        bore = GripIK.norm(bore) < 1e-9 ? new double[] {0, 0, -1} : GripIK.normalize(bore);
        double[] up = GripIK.sub(new double[] {0, 1, 0}, GripIK.scale(bore, bore[1]));
        up = GripIK.norm(up) < 1e-6 ? new double[] {0, 0, 1} : GripIK.normalize(up);
        double[] right = GripIK.normalize(GripIK.cross(bore, up));
        up = GripIK.normalize(GripIK.cross(right, bore));

        double sx = scales != null && scales.length >= 3 && scales[0] > 1e-6 ? scales[0] : 1.0;
        double sy = scales != null && scales.length >= 3 && scales[1] > 1e-6 ? scales[1] : 1.0;
        double sz = scales != null && scales.length >= 3 && scales[2] > 1e-6 ? scales[2] : 1.0;

        double[] P = new double[] {
            right[0] * sx, bore[0] * sy, up[0] * sz, 0.0,
            right[1] * sx, bore[1] * sy, up[1] * sz, 0.0,
            right[2] * sx, bore[2] * sy, up[2] * sz, 0.0,
            0.0, 0.0, 0.0, 1.0
        };
        double[] offset = GripIK.rot(P, contactProp1);
        GripIK.setPos(P, GripIK.sub(M_pt, offset));
        return P;
    }

    private static double[] buildRightHandRel(double[] P0, double[] HR0, double[] rightPosProp1,
            boolean female, boolean steadyProne, Request r, boolean manipulating) {
        double[] canon = CANONICAL_RH_ROT[female ? 1 : 0];
        double[] rot = null;
        if (!steadyProne && !manipulating && P0 != null && HR0 != null) {
            double[] rel0 = GripIK.mulNew(GripIK.inverse(P0), HR0);
            double[] u = GripIK.unitRotation(rel0);
            double trace = 0.0;
            for (int i = 0; i < 9; i++) {
                trace += u[i] * canon[i];
            }
            if (Double.isFinite(trace) && u[3] > 0.5 && trace > 1.5) {
                rot = u;
                if (r != null) {
                    r.steadyRightRot = u.clone();
                }
            }
        }
        if (rot == null && !steadyProne && r != null && r.steadyRightRot != null) {
            rot = r.steadyRightRot;
        }
        if (rot == null) {
            rot = canon;
        }
        return new double[] {
            rot[0], rot[1], rot[2], rightPosProp1[0],
            rot[3], rot[4], rot[5], rightPosProp1[1],
            rot[6], rot[7], rot[8], rightPosProp1[2],
            0.0, 0.0, 0.0, 1.0
        };
    }

    private static double[][] leanUpperBody(double[][] baseModel, double[][] locals, int[] parent, int[] chain, int head,
            int lc, int ua, int fa, int lh, int rc, int rua, int rfa, int rh,
            double[] P, double[] HR, double[] HL, Request r, double w, double dt, double[][] torso, boolean[] driver,
            boolean proneSkel) {
        int n = baseModel.length;
        double[][] model = new double[n][];
        for (int i = 0; i < n; i++) {
            model[i] = baseModel[i].clone();
        }
        if (w <= 1e-6) {
            return model;
        }

        double[] bore = GripIK.normalize(new double[] {P[1], P[5], P[9]});
        double[] boreHoriz = new double[] {bore[0], 0.0, bore[2]};
        boreHoriz = GripIK.norm(boreHoriz) < 1e-6 ? new double[] {0.0, 0.0, -1.0} : GripIK.normalize(boreHoriz);
        double[] rightAxis = GripIK.normalize(GripIK.cross(new double[] {0.0, 1.0, 0.0}, boreHoriz));

        int sp = chain[1], sp1 = chain[2], nk = chain[3];
        double[] spPos0 = GripIK.pos(baseModel[sp]);
        double[] nkPos0 = GripIK.pos(baseModel[nk]);
        double spineLen = Math.max(12.0 * CM, GripIK.dist(spPos0, nkPos0));

        // Desired shoulder pocket target in model space (at the buttstock when present, else 16 cm behind right wrist)
        double[] wantPocket = r.buttProp1 != null
                ? GripIK.point(P, r.buttProp1[0], r.buttProp1[1], r.buttProp1[2])
                : GripIK.sub(GripIK.pos(HR), GripIK.scale(bore, 16.0 * CM));
        double[] curPocket = GripIK.point(baseModel[rc], r.pocketClav[0], r.pocketClav[1], r.pocketClav[2]);

        double yawGoal = 0.0, pitchGoal = 0.0, sideGoal = 0.0;
        if (!r.steadyProne) {
            // Yaw turn towards mounted weapon azimuth
            double rawYaw = Math.atan2(-boreHoriz[0], -boreHoriz[2]);
            yawGoal = Math.max(-MAX_YAW_TURN, Math.min(MAX_YAW_TURN, rawYaw * 0.75)) * w;

            // Forward/down pitch lean and lateral lean from waist to bring shoulder pocket toward buttstock
            double[] dPocket = GripIK.sub(wantPocket, curPocket);
            double fwdNeed = GripIK.dot(dPocket, boreHoriz);
            double downNeed = -dPocket[1];
            double rawPitch = Math.atan2(fwdNeed + 0.55 * Math.max(0.0, downNeed), spineLen);
            pitchGoal = Math.max(MIN_PITCH_LEAN, Math.min(MAX_PITCH_LEAN, rawPitch)) * w;

            double latNeed = GripIK.dot(dPocket, rightAxis);
            double rawSide = Math.atan2(latNeed, spineLen);
            sideGoal = Math.max(-MAX_SIDE_LEAN, Math.min(MAX_SIDE_LEAN, rawSide * 0.65)) * w;
        } else {
            double rawYaw = Math.atan2(-boreHoriz[0], -boreHoriz[2]);
            double maxProneYaw = proneSkel ? Math.toRadians(10.0) : Math.toRadians(20.0);
            double maxPronePitch = proneSkel ? Math.toRadians(8.0) : Math.toRadians(15.0);
            yawGoal = Math.max(-maxProneYaw, Math.min(maxProneYaw, rawYaw * (proneSkel ? 0.35 : 0.5))) * w;
            pitchGoal = Math.max(-maxPronePitch, Math.min(maxPronePitch, -Math.asin(GripIK.clamp(bore[1])) * 0.35)) * w;
            sideGoal = 0.0;
        }

        // Smooth at Tarkov's MountingCameraSpeed when dt > 0
        double yawTurn, pitchLean, sideLean;
        if (dt <= 0.0) {
            yawTurn = r.smoothYawTurn = yawGoal;
            pitchLean = r.smoothPitchLean = pitchGoal;
            sideLean = r.smoothSideLean = sideGoal;
        } else {
            double rate = Math.max(4.0, r.cameraSpeed * 0.06);
            double alpha = 1.0 - Math.exp(-rate * dt);
            yawTurn = r.smoothYawTurn += (yawGoal - r.smoothYawTurn) * alpha;
            pitchLean = r.smoothPitchLean += (pitchGoal - r.smoothPitchLean) * alpha;
            sideLean = r.smoothSideLean += (sideGoal - r.smoothSideLean) * alpha;
        }

        // Apply distributed spine rotation (35% Spine, 40% Spine1, 25% Neck) without touching Pelvis (chain[0])
        double[] shares = r.steadyProne ? new double[] {0.0, 0.55, 0.45} : new double[] {0.35, 0.40, 0.25};
        int[] spineBones = {sp, sp1, nk};
        for (int k = 0; k < 3; k++) {
            int b = spineBones[k];
            int p = parent[b];
            model[b] = GripIK.mulNew(model[p], locals[b]);
            double sh = shares[k];
            if (Math.abs(sh) > 1e-6) {
                double[] pivot = GripIK.pos(model[b]);
                double[] rotY = GripIK.rigid(new double[] {0.0, 1.0, 0.0}, yawTurn * sh, pivot);
                double[] rotP = GripIK.rigid(rightAxis, pitchLean * sh, pivot);
                double[] rotS = GripIK.rigid(boreHoriz, sideLean * sh, pivot);
                model[b] = GripIK.mulNew(rotS, GripIK.mulNew(rotP, GripIK.mulNew(rotY, model[b])));
            }
            driver[b] = true;
            // Propagate to intermediate children between spine bones
            for (int i = b + 1; i < n; i++) {
                int pi = parent[i];
                if (pi >= b) {
                    model[i] = GripIK.mulNew(model[pi], locals[i]);
                }
            }
        }

        if (!proneSkel) {
            // Shift upper spine slightly if needed so both shoulders are within comfortable arm reach of HL/HR
            // AND both wrists (HL, HR) remain strictly outside the torso capsules.
            double reachL = GripIK.dist(GripIK.pos(model[fa]), GripIK.pos(model[ua]))
                    + GripIK.dist(GripIK.pos(model[lh]), GripIK.pos(model[fa])) - GripIK.REACH_MARGIN;
            double reachR = GripIK.dist(GripIK.pos(model[rfa]), GripIK.pos(model[rua]))
                    + GripIK.dist(GripIK.pos(model[rh]), GripIK.pos(model[rfa])) - GripIK.REACH_MARGIN;
            double clavSpanL = GripIK.dist(GripIK.pos(model[ua]), GripIK.pos(model[lc])) * Math.sin(MAX_CLAVICLE_MOUNT);
            double clavSpanR = GripIK.dist(GripIK.pos(model[rua]), GripIK.pos(model[rc])) * Math.sin(MAX_CLAVICLE_MOUNT);

            double[] pocketNow = GripIK.point(model[rc], r.pocketClav[0], r.pocketClav[1], r.pocketClav[2]);
            double[] shift = GripIK.scale(GripIK.sub(wantPocket, pocketNow), 0.45 * w);
            // Keep standing/crouched posture natural while ensuring that if a long rifle/LMG (e.g. PKM, SVDS, SV-98)
            // is mounted on a nearby wall, the upper body leans back behind the weapon grips instead of pushing
            // the weapon forward off the wall.
            double backComp = GripIK.dot(shift, boreHoriz);
            if (backComp < -2.0 * CM) {
                shift = GripIK.add(shift, GripIK.scale(boreHoriz, (-2.0 * CM) - backComp));
            }
            double maxShift = 6.5 * CM;
            if (GripIK.norm(shift) > maxShift) {
                shift = GripIK.scale(GripIK.normalize(shift), maxShift);
            }
            double[] sp1Cand = GripIK.add(GripIK.pos(model[sp1]), shift);
            double fwdHr = GripIK.dot(GripIK.sub(GripIK.pos(HR), sp1Cand), boreHoriz);
            double fwdHl = GripIK.dot(GripIK.sub(GripIK.pos(HL), sp1Cand), boreHoriz);
            double needBack = Math.max(10.5 * CM - fwdHr, 12.0 * CM - fwdHl);
            if (needBack > 0.0) {
                shift = GripIK.sub(shift, GripIK.scale(boreHoriz, needBack));
            }

            // Check reach of UA -> HL and RUA -> HR after candidate shift, and adjust shift to eliminate any reach deficit
            double[] uaShifted = GripIK.add(GripIK.pos(model[ua]), shift);
            double[] ruaShifted = GripIK.add(GripIK.pos(model[rua]), shift);
            double dL = GripIK.dist(uaShifted, GripIK.pos(HL));
            double dR = GripIK.dist(ruaShifted, GripIK.pos(HR));
            double limL = reachL + clavSpanL * 0.75;
            double limR = reachR + clavSpanR * 0.75;
            if (dL > limL && dL > 1e-6) {
                shift = GripIK.add(shift, GripIK.scale(GripIK.sub(GripIK.pos(HL), uaShifted), (dL - limL) / dL));
            }
            uaShifted = GripIK.add(GripIK.pos(model[ua]), shift);
            ruaShifted = GripIK.add(GripIK.pos(model[rua]), shift);
            dR = GripIK.dist(ruaShifted, GripIK.pos(HR));
            if (dR > limR && dR > 1e-6) {
                shift = GripIK.add(shift, GripIK.scale(GripIK.sub(GripIK.pos(HR), ruaShifted), (dR - limR) / dR));
            }

            if (GripIK.norm(shift) > 1e-6) {
                if (r.steadyProne) {
                    for (int i = sp1; i < n; i++) {
                        if (i == sp1 || isDescendant(parent, i, sp1)) {
                            GripIK.setPos(model[i], GripIK.add(GripIK.pos(model[i]), shift));
                        }
                    }
                } else {
                    double[] shiftSp = GripIK.scale(shift, 0.45);
                    double[] shiftSp1 = GripIK.scale(shift, 0.55);
                    for (int i = sp; i < n; i++) {
                        if (i == sp || isDescendant(parent, i, sp)) {
                            GripIK.setPos(model[i], GripIK.add(GripIK.pos(model[i]), shiftSp));
                        }
                    }
                    for (int i = sp1; i < n; i++) {
                        if (i == sp1 || isDescendant(parent, i, sp1)) {
                            GripIK.setPos(model[i], GripIK.add(GripIK.pos(model[i]), shiftSp1));
                        }
                    }
                }
                driver[sp] = true;
                driver[sp1] = true;
                driver[nk] = true;
            }

            // Ensure neither wrist target (HL, HR) lies inside the leaned torso capsules
            clearTorsoFromWrists(model, chain, head, lc, rc, HL, HR, boreHoriz, torso, driver);
        }

        // Counter-level Head against spine pitch/side lean so the head looks naturally along the weapon sights
        if (head >= 0 && head < n) {
            double[] headPos = GripIK.pos(model[head]);
            double[] counterPitch = GripIK.rigid(rightAxis, -pitchLean * 0.50, headPos);
            double[] counterRoll = GripIK.rigid(boreHoriz, -sideLean * 0.65, headPos);
            model[head] = GripIK.mulNew(counterRoll, GripIK.mulNew(counterPitch, model[head]));
            driver[head] = true;
        }
        return model;
    }

    private static boolean isDescendant(int[] parent, int bone, int ancestor) {
        int cur = parent[bone];
        while (cur >= 0) {
            if (cur == ancestor) {
                return true;
            }
            cur = parent[cur];
        }
        return false;
    }

    private static void clearTorsoFromWrists(double[][] model, int[] chain, int head, int lc, int rc,
            double[] HL, double[] HR, double[] boreHoriz, double[][] torso, boolean[] driver) {
        double[] pL = GripIK.pos(HL), pR = GripIK.pos(HR);
        double depthL = GripIK.torsoDepth(model, chain, pL, GripIK.R_WRIST, torso) - GripIK.CLEAR_TOL;
        double depthR = GripIK.torsoDepth(model, chain, pR, GripIK.R_WRIST, torso) - GripIK.CLEAR_TOL;
        if (Math.max(depthL, depthR) <= 0.0) {
            return;
        }
        // Pull Spine and Spine1 (and Neck if needed) back along -boreHoriz while keeping LC and RC shoulders in place
        double[] savedLC = model[lc].clone(), savedRC = model[rc].clone();
        double[] backDir = GripIK.scale(boreHoriz, -1.0);
        for (int step = 0; step < 12; step++) {
            double worst = Math.max(
                    GripIK.torsoDepth(model, chain, pL, GripIK.R_WRIST, torso) - GripIK.CLEAR_TOL,
                    GripIK.torsoDepth(model, chain, pR, GripIK.R_WRIST, torso) - GripIK.CLEAR_TOL);
            if (worst <= -1e-4) {
                break;
            }
            double push = Math.max(0.8 * CM, worst + 0.4 * CM);
            double[] delta = GripIK.scale(backDir, push);
            GripIK.setPos(model[chain[1]], GripIK.add(GripIK.pos(model[chain[1]]), GripIK.scale(delta, 0.7)));
            GripIK.setPos(model[chain[2]], GripIK.add(GripIK.pos(model[chain[2]]), delta));
            GripIK.setPos(model[chain[3]], GripIK.add(GripIK.pos(model[chain[3]]), GripIK.scale(delta, 0.85)));
            if (head >= 0 && head < model.length) {
                GripIK.setPos(model[head], GripIK.add(GripIK.pos(model[head]), GripIK.scale(delta, 0.85)));
                driver[head] = true;
            }
        }
        model[lc] = savedLC;
        model[rc] = savedRC;
        driver[chain[1]] = true;
        driver[chain[2]] = true;
        driver[chain[3]] = true;
    }

    private static void retreatTorsoFromArms(double[][] model, int[] chain, int head,
            double[][] leftArm, double[][] rightArm, double[][] torso, boolean[] driver) {
        double[] shL = GripIK.pos(leftArm[1]), elL = GripIK.pos(leftArm[2]), wrL = GripIK.pos(leftArm[3]);
        double[] shR = GripIK.pos(rightArm[1]), elR = GripIK.pos(rightArm[2]), wrR = GripIK.pos(rightArm[3]);
        double[] chest = GripIK.pos(model[chain[2]]);
        double[] midWr = GripIK.lerp(wrL, wrR, 0.5);
        double[] away = GripIK.sub(chest, midWr);
        away[1] = Math.min(0.0, away[1]);
        away = GripIK.norm(away) < 1e-6 ? new double[] {0.0, 0.0, 1.0} : GripIK.normalize(away);

        for (int step = 0; step < 12; step++) {
            double dL = GripIK.armDepth(model, chain, shL, elL, wrL, torso);
            double dR = GripIK.armDepth(model, chain, shR, elR, wrR, torso);
            double worst = Math.max(dL, dR);
            if (worst <= -1e-4) {
                break;
            }
            double push = Math.max(0.8 * CM, worst + 0.5 * CM);
            double[] delta = GripIK.scale(away, push);
            GripIK.setPos(model[chain[1]], GripIK.add(GripIK.pos(model[chain[1]]), GripIK.scale(delta, 0.75)));
            GripIK.setPos(model[chain[2]], GripIK.add(GripIK.pos(model[chain[2]]), delta));
            GripIK.setPos(model[chain[3]], GripIK.add(GripIK.pos(model[chain[3]]), GripIK.scale(delta, 0.6)));
            if (head >= 0 && head < model.length) {
                GripIK.setPos(model[head], GripIK.add(GripIK.pos(model[head]), GripIK.scale(delta, 0.6)));
                driver[head] = true;
            }
        }
        driver[chain[1]] = true;
        driver[chain[2]] = true;
        driver[chain[3]] = true;
    }

    /**
     * Solves one arm (clavicle, upper arm, forearm, hand) onto goal with rigid bone lengths
     * in wholeBody mode (leaving unreachable goals visible in leftMissMm/rightMissMm) and
     * continuous blending from the unmounted arm as w -> 0+.
     */
    private static double[][] solveMountedArm(double[][] model, int[] chain, int cl, int ua, int fa, int h,
            double[] goal, double[] P, double[][] torso, int side, boolean proneSkel,
            double w, boolean inputTransferred, boolean wholeBody, double manipPoleW) {
        double[] LC = model[cl].clone(), UA = model[ua].clone(), FA = model[fa].clone(), H = model[h].clone();
        double[] goalPos = GripIK.pos(goal);
        double armBlend = inputTransferred ? w : 1.0;

        // 1. Clavicle rotation toward goal
        double maxClav = (proneSkel ? Math.toRadians(12.0) : MAX_CLAVICLE_MOUNT) * armBlend;
        double theta = GripIK.clavicleAngle(LC, UA, FA, H, goalPos, maxClav);
        if (theta > 0.0) {
            double[] axis = GripIK.cross(GripIK.sub(GripIK.pos(UA), GripIK.pos(LC)), GripIK.sub(goalPos, GripIK.pos(LC)));
            if (GripIK.norm(axis) > 1e-9) {
                double[] rigid = GripIK.rigid(GripIK.normalize(axis), theta, GripIK.pos(LC));
                LC = GripIK.mulNew(rigid, LC);
                UA = GripIK.mulNew(rigid, UA);
                FA = GripIK.mulNew(rigid, FA);
                H = GripIK.mulNew(rigid, H);
            }
        }

        // 2. Upper-body-only fallback (prone / legless): keep socket shift; wholeBody never stretches joints.
        if (!wholeBody) {
            double l1 = GripIK.dist(GripIK.pos(FA), GripIK.pos(UA));
            double l2 = GripIK.dist(GripIK.pos(H), GripIK.pos(FA));
            double maxReach = l1 + l2 - 2e-4;
            double minReach = Math.abs(l1 - l2) + 2e-4;
            double[] shToGoal = GripIK.sub(goalPos, GripIK.pos(UA));
            double dist = GripIK.norm(shToGoal);
            if (dist > maxReach && dist > 1e-9) {
                double[] protract = GripIK.scale(shToGoal, armBlend * (dist - maxReach) / dist);
                double[][] shiftBones = proneSkel ? new double[][] {UA, FA, H} : new double[][] {LC, UA, FA, H};
                for (double[] m : shiftBones) {
                    GripIK.setPos(m, GripIK.add(GripIK.pos(m), protract));
                }
            } else if (dist < minReach && dist > 1e-9) {
                double[] retract = GripIK.scale(shToGoal, armBlend * (dist - minReach) / dist);
                double[][] shiftBones = proneSkel ? new double[][] {UA, FA, H} : new double[][] {LC, UA, FA, H};
                for (double[] m : shiftBones) {
                    GripIK.setPos(m, GripIK.add(GripIK.pos(m), retract));
                }
            }
        }

        // 3. Outward/downward elbow pole for natural mounted shooting posture
        double[] weaponRight = GripIK.normalize(new double[] {P[0], P[4], P[8]});
        double[] weaponUp = GripIK.normalize(new double[] {P[2], P[6], P[10]});
        double outSign = side == 0 ? 1.0 : -1.0; // +X_Prop1 is character left
        double[] pole = proneSkel
                ? GripIK.normalize(GripIK.add(GripIK.scale(weaponRight, outSign * 0.85), GripIK.scale(weaponUp, -0.52)))
                : GripIK.normalize(GripIK.add(GripIK.scale(weaponRight, outSign * 0.65), GripIK.scale(weaponUp, -0.75)));

        double poleWeight = (0.35 + 0.55 * GripIK.clamp(manipPoleW)) * armBlend;
        double[] UAn = new double[16], FAn = new double[16], Hn = new double[16];
        GripIK.solveArm(UA, FA, H, goal, UAn, FAn, Hn, pole, poleWeight);
        double[] elbowSide = GripIK.armPole(UA, FA, goal, pole, poleWeight);

        // 4. Rotate elbow around shoulder-to-wrist axis to clear the torso if needed
        double[] sh = GripIK.pos(UAn), el = GripIK.pos(FAn), wr = GripIK.pos(Hn);
        double d0 = GripIK.armDepth(model, chain, sh, el, wr, torso);
        if (d0 > 0.0) {
            double[] axis = GripIK.sub(wr, sh);
            if (GripIK.norm(axis) > 1e-6) {
                axis = GripIK.normalize(axis);
                double bestTurn = findClearingElbowTurn(model, chain, sh, el, wr, axis, torso, side == 0 ? -1.0 : 1.0, d0) * armBlend;
                if (Math.abs(bestTurn) > 1e-5) {
                    double[] turnMat = GripIK.rigid(axis, bestTurn, sh);
                    UAn = GripIK.mulNew(turnMat, UAn);
                    FAn = GripIK.mulNew(turnMat, FAn);
                    elbowSide = GripIK.rotateVec(axis, bestTurn, elbowSide);
                }
            }
        }
        return new double[][] {LC, UAn, FAn, Hn, elbowSide};
    }

    private static double findClearingElbowTurn(double[][] model, int[] chain, double[] sh, double[] el, double[] wr,
            double[] axis, double[][] torso, double firstSign, double d0) {
        double step = Math.toRadians(5.0);
        double maxAng = Math.toRadians(165.0);
        double elevCap = Math.max(el[1], sh[1] + 4.0 * CM);
        double bestTurn = 0.0, bestDepth = d0;
        double[] signs = {firstSign, -firstSign};
        for (double mag = step; mag <= maxAng + 1e-9; mag += step) {
            double prev = mag - step;
            for (double sign : signs) {
                double cand = sign * mag;
                double[] elC = GripIK.add(sh, GripIK.rotateVec(axis, cand, GripIK.sub(el, sh)));
                if (elC[1] > elevCap) {
                    continue;
                }
                double d = GripIK.armDepth(model, chain, sh, elC, wr, torso);
                if (d < bestDepth) {
                    bestDepth = d;
                    bestTurn = cand;
                }
                if (d <= -1e-4) {
                    double lo = prev, hi = mag;
                    for (int it = 0; it < 10; it++) {
                        double mid = 0.5 * (lo + hi);
                        double[] elM = GripIK.add(sh, GripIK.rotateVec(axis, sign * mid, GripIK.sub(el, sh)));
                        if (elM[1] <= elevCap && GripIK.armDepth(model, chain, sh, elM, wr, torso) <= -1e-4) {
                            hi = mid;
                        } else {
                            lo = mid;
                        }
                    }
                    return sign * hi;
                }
            }
        }
        return bestTurn;
    }

    // ------------------------------------------------------------------ Diagnostics & Kahlua helpers

    public static String stats() {
        return String.format(Locale.ROOT,
                "enabled=%b active=%d calls=%d applied=%d fpApplied=%d errors=%d lastError=%s bipod=%s",
                enabled, requests.size(), calls, applied, fpApplied, errors,
                lastError.isEmpty() ? "none" : lastError, BipodModels.stats());
    }

    public static String of(IsoGameCharacter c) {
        return describe(c);
    }

    public static String describe(IsoGameCharacter c) {
        if (c == null) {
            return "none";
        }
        Request r = requests.get(c);
        if (r == null) {
            return "none";
        }
        String kStr = r.kind == KIND_BIPOD_GROUND ? "bipod_ground"
                : r.kind == KIND_BIPOD_SURFACE ? "bipod_surface" : "surface";
        String pStr = r.phase == PHASE_ENTER ? "enter" : r.phase == PHASE_EXIT ? "exit" : "mounted";
        return String.format(Locale.ROOT,
                "weapon=%s kind=%s phase=%s u=%.3f w=%.3f point=%.3f,%.3f,%.3f height=%.3f lookDeg=%.2f,%.2f"
                        + " bipod=%s deploy=%b swap=%s prone=%b contactErrMm=%.3f leftMissMm=%.3f rightMissMm=%.3f torsoDepthMm=%.3f fpContactErrMm=%.3f"
                        + " wallGapZMm=%.3f wallGapHorizMm=%.3f wallGap3dMm=%.3f contactHeightMm=%.1f surfaceHeightMm=%.1f"
                        + " renderLeftMissMm=%.3f renderRightMissMm=%.3f renderTorsoDepthMm=%.3f manip=%.3f manipSide=%d",
                r.weapon, kStr, pStr, r.u, r.weight, r.px, r.py, r.pz, r.height,
                Math.toDegrees(r.lookYawRad), Math.toDegrees(r.lookPitchRad),
                r.bipodTpl.isEmpty() ? "none" : r.bipodTpl, r.deployBipod, r.bipodSwapStatus, r.steadyProne,
                r.lastContactErrMm, r.lastLeftMissMm, r.lastRightMissMm, r.lastTorsoDepthMm, r.lastFpContactErrMm,
                r.renderWallGapZMm, r.renderWallGapHorizMm, r.renderWallGap3dMm, r.renderContactHeightMm, r.renderSurfaceHeightMm,
                r.renderLeftMissMm, r.renderRightMissMm, r.renderTorsoDepthMm, r.manipW, r.activeManipSide)
                + (r.wholeBody ? bodyText(r) : " body=upper");
    }

    private static String bodyText(Request r) {
        MountBody.State b = r.body;
        return String.format(Locale.ROOT,
                " body=whole flexDeg=%.2f sideDeg=%.2f twistDeg=%.2f pelvisDropMm=%.1f pelvisForwardMm=%.1f"
                        + " pelvisLateralMm=%.1f stockResidualMm=%.1f stockRideMm=%.1f restSlideMm=%.1f"
                        + " feetYawDeg=%.2f kneeMinDeg=%.1f",
                b.flexDeg, b.sideDeg, b.twistDeg, b.dropMm, b.forwardMm, b.lateralMm, b.residualMm, b.rideMm,
                r.restSlideMm, b.lockYawDeg, b.kneeMinDeg);
    }

    private static String str(KahluaTable t, String key, String def) {
        Object v = t.rawget(key);
        return v instanceof String s ? s : def;
    }

    private static double reqNum(KahluaTable t, String key, double def) {
        Object v = t.rawget(key);
        if (v == null) {
            return def;
        }
        return v instanceof Double d && Double.isFinite(d) ? d : Double.NaN;
    }

    private static boolean bool(KahluaTable t, String key, boolean def) {
        Object v = t.rawget(key);
        return v instanceof Boolean b ? b : def;
    }

    private static double[] vec(KahluaTable t, String key, int len) {
        Object v = t.rawget(key);
        if (!(v instanceof KahluaTable a)) {
            return null;
        }
        double[] out = new double[len];
        for (int i = 0; i < len; i++) {
            Object x = a.rawget(i + 1);
            if (!(x instanceof Double d) || !Double.isFinite(d)) {
                return null;
            }
            out[i] = d;
        }
        return out;
    }
}
