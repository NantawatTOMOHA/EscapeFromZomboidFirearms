package pz.escapefromzomboidfirearms.zb;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.WeakHashMap;
import java.util.concurrent.ConcurrentHashMap;

import org.lwjgl.util.vector.Matrix4f;
import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoPlayer;
import zombie.core.skinnedmodel.animation.AnimationMultiTrack;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.animation.AnimationTrack;
import zombie.core.skinnedmodel.animation.AnimatorsBoneTransform;
import zombie.core.skinnedmodel.model.SkinningData;
import zombie.gameStates.ChooseGameInfo;
import zombie.inventory.types.HandWeapon;

/**
 * Runtime arm stability, body clearance, seated/shove continuity, turn stabilization,
 * and isometric third-person recoil for detailed player body meshes.
 *
 * Geometry provenance:
 *   TORSO_DETAILED_M / TORSO_DETAILED_F fit the wider upper chest (+3.5 cm male, +3.0 cm female)
 *   and forward bust protrusion (+1.0 cm female at sternum level) measured on high-density skinned
 *   body meshes so forearms, stocks, magazines, belt boxes, and revolving cylinders clear both
 *   detailed and vanilla surfaces.
 *   Shoulder twist bounds (SHOULDER_TWIST_FREE .. SHOULDER_TWIST_CAP) preserve linear-blend skinning
 *   cross-section volume across the Spine1/Clavicle/UpperArm deltoid seam (25 top-deltoid vertices
 *   weighted roughly 51% UpperArm, 25% Clavicle, 23% Spine1).
 *   Wrist flexion relief targets (< 52 deg) keep compact submachine guns and short forends well below
 *   anatomical extension/deviation limits instead of saturating the 85-degree clamp.
 */
public final class ArmStability {
    public static volatile boolean enabled = true;
    public static volatile boolean shoulderGuard = true;
    public static volatile boolean wristRelief = true;
    public static volatile boolean bodyClearance = true;
    public static volatile boolean bullpupClearance = true;
    public static volatile boolean seatedHold = true;
    public static volatile boolean shoveHold = true;
    public static volatile boolean turnGuard = true;
    public static volatile boolean isoRecoil = true;

    private static final double CM = GripIK.CM;

    // Expanded torso ellipses {halfWidth, front, back} in cm for pelvis-spine, spine-spine1, spine1-neck
    // covering both vanilla and detailed body proportions (wider upper chest and forward female bust).
    static final double[][] TORSO_DETAILED_M = {
        {16.5, 11.2, 13.5},
        {17.0, 11.5, 13.5},
        {18.2, 12.8, 13.5}
    };
    static final double[][] TORSO_DETAILED_F = {
        {14.5, 6.8, 13.0},
        {13.5, 11.2, 11.5},
        {15.4, 12.8, 9.0}
    };

    // Deltoid LBS stability thresholds (radians)
    static final double SHOULDER_TWIST_FREE = Math.toRadians(36);
    static final double SHOULDER_TWIST_MAX_ADJUST = Math.toRadians(82);
    static final double SHOULDER_SMOOTH_SPEED = Math.toRadians(540);
    static final double UNIVERSAL_ROLL_SPEED = Math.toRadians(540);

    // Compact SMG / short forend wrist flexion relief bounds (radians)
    static final double WRIST_RELIEF_START = Math.toRadians(44);
    static final double WRIST_RELIEF_TARGET = Math.toRadians(42);
    static final double WRIST_RELIEF_CAP = Math.toRadians(48);
    static final double WRIST_SWIVEL_MAX = Math.toRadians(80);
    static final double WRIST_SWIVEL_STEP = Math.toRadians(5);
    static final double WRIST_PUSH_MAX = 5.5 * CM;
    static final double WRIST_PALM_PIVOT_X = 5.5 * CM;

    // Head/chin, thigh, and weapon-body clearance radii (model units)
    static final double HEAD_CLEAR_RADIUS = 13.2 * CM;
    static final double FACE_CLEAR_RADIUS = 11.5 * CM;
    static final double NECK_CLEAR_RADIUS = 9.5 * CM;
    static final double THIGH_CLEAR_RADIUS_M = 9.0 * CM;
    static final double THIGH_CLEAR_RADIUS_F = 8.6 * CM;
    static final double BULLPUP_FORE_MARGIN = 4.6 * CM;
    static final double BULLPUP_FLARE_MAX = Math.toRadians(45);
    static final double LMG_HIGH_MIN_ELEV = Math.toRadians(34);
    static final double BODY_PUSH_MAX = 7.5 * CM;
    static final double LMG_BODY_PUSH_MAX = 4.8 * CM;
    static final double BODY_LIFT_MAX = 11.0 * CM;

    // Seated / shove / turn timing
    static final double SEATED_BLEND_S = 0.22;
    static final double TURN_OUT_SMOOTH_S = 0.26;

    // Isometric third-person firing recoil constants (TarkovRecoil primary path + restrained fallback spring)
    static final double ISO_OMEGA = 26.0;
    static final double ISO_ZETA = 0.88;
    static final double ISO_OMEGA_BACK = 30.0;
    static final double ISO_ZETA_BACK = 0.90;
    static final double ISO_OMEGA_CLIMB = 11.0;
    static final double ISO_ZETA_CLIMB = 0.95;
    static final double ISO_MAX_PITCH = Math.toRadians(6.0);
    static final double ISO_MAX_PITCH_HG = Math.toRadians(7.5);
    static final double ISO_MAX_BACK = 1.2 * CM;
    static final double ISO_SHOULDER_BACK_RATIO = 0.16;
    static final double ISO_SHOULDER_BACK_MAX = 0.75 * CM;
    static final double ISO_CLAVICLE_RETRACT_RATIO = 0.35;
    static final double ISO_CLAVICLE_RETRACT_MAX = 0.40 * CM;
    static final double ISO_CLAVICLE_MAX_RAD = Math.toRadians(1.8);
    static final double ISO_AIM_ATTACK_EXIT_BLEND = 0.20;
    static final long ISO_SHOT_DEDUP_NS = 35_000_000L; // 35 ms cooldown (~1714 RPM ceiling)
    static final long ISO_MUZZLE_CREDIT_NS = 180_000_000L; // delayed ammo-count decrement credit window

    private static volatile TarkovRecoilData recoilData;
    private static boolean recoilAttempted;

    public static volatile long shoulderAdjusts, wristReliefs, bodyClears, bullpupClears,
            seatedFrames, shoveFrames, turnGuards, isoRecoilShots, isoRecoilFrames, reliefDecays;
    public static volatile double maxShoulderUntwistDeg, maxWristReliefBeforeDeg, maxWristReliefAfterDeg,
            maxIsoPitchDeg;

    private ArmStability() {
    }

    /** Bind-pose shoulder parent relations cached per SkinningData. */
    static final class ShoulderBind {
        final double[] relSU; // transpose(R_Spine1_bind) * R_UA_bind
        final double[] relCU; // transpose(R_Clav_bind) * R_UA_bind
        final double[] relSC; // transpose(R_Spine1_bind) * R_Clav_bind
        final int spine1;
        final int[] clav = new int[2];

        ShoulderBind(double[] relSU, double[] relCU, double[] relSC, int spine1, int lc, int rc) {
            this.relSU = relSU;
            this.relCU = relCU;
            this.relSC = relSC;
            this.spine1 = spine1;
            this.clav[0] = lc;
            this.clav[1] = rc;
        }
    }

    static final class ShoulderBindPair {
        final ShoulderBind[] side = new ShoulderBind[2];
    }

    static final ConcurrentHashMap<SkinningData, ShoulderBindPair> SHOULDER_BINDS = new ConcurrentHashMap<>();

    /** Per-character temporal smoothing state across stability passes. */
    static final class CharState {
        // Shared per-frame delta synced to GripIK's request clock (works identically live and in stepped harnesses)
        double frameDt = -1;
        long lastFrameAt;

        // Post-ArmNatural shoulder/forearm twist smoothing
        final double[] du = new double[2];
        final double[] df = new double[2];
        long shAt;

        // Compact-SMG wrist swivel & push smoothing
        double wristSwivel;
        double wristPush;
        double wristW;
        long wristAt;

        // Weapon-to-body/head/thigh clearance smoothing
        Object clearItem;
        double clearFwd, clearUp, clearRight;
        long clearAt;

        // Bullpup right-elbow outward flare smoothing
        double bullpupFlare;
        long bullpupAt;

        // Carry-push smoothed elbow turn tracking
        double carryElbowTurn;
        long carryElbowAt;

        // Seated transition smoothing
        double seatedW;
        long seatedAt;

        // Shove blend smoothing
        double shoveW;
        double shovePhase;
        long shoveAt;

        // Clean non-turn pose anchored in level yaw chest frame
        Object cleanTurnItem;
        boolean cleanTurnAiming;
        String cleanTurnMode;
        double[][] cleanTurnHold;
        double cleanTurnW;
        long cleanTurnAt;

        // Isometric third-person firing recoil state (TarkovRecoil primary + restrained fallback spring)
        Object recoilItem;
        boolean recoilHandgun;
        int lastAmmo = -1;
        boolean muzzleObserved;
        double lastShotEnd = -1;
        float lastRv0 = Float.NaN;
        double lastHeatAt = Double.NaN;
        int muzzleCredit;
        long muzzleCreditUntilNs;
        long lastShotTriggerNs;
        long recoilAt;
        long shotSeq;
        // Authentic TarkovRecoil core state for catalog firearms
        TarkovRecoil isoCore;
        TarkovRecoil.Assembly isoAssembly;
        FpRecoil.Geometry isoGeom;
        double[] isoRootFromProp1;
        String isoKey;
        String isoPartsSig;
        String isoAmmoTpl;
        long isoTicks;
        long isoLastShotTick = -1;
        double isoAccum;
        double isoCycleS = 0.10;
        boolean isoAutoMode;
        boolean isoAiming = true;
        int isoPose = 2;
        long isoSeedBase = 0x5EEDL;
        int isoPendingShots;
        final double[] isoPrevPos = new double[3];
        final double[] isoCurPos = new double[3];
        final double[] isoPrevRot = new double[3];
        final double[] isoCurRot = new double[3];
        // Cached calm aim pose in level chest space to neutralize baked attack-clip kick
        Object isoAimItem;
        boolean isoAimCrouch;
        double[] isoAimP;
        double[] isoAimHR;
        float isoAimVertDeg;
        long isoAimAt;
        // Restrained fallback spring (non-catalog weapons or missing recoil data)
        double pitch, pitchVel;
        double climb, climbVel;
        double back, backVel;
        double yaw, yawVel;
        double roll, rollVel;
    }

    static final Map<IsoGameCharacter, CharState> CHAR_STATES = Collections.synchronizedMap(new WeakHashMap<>());

    static CharState state(IsoGameCharacter c) {
        return CHAR_STATES.computeIfAbsent(c, k -> new CharState());
    }

    static void beginFrame(IsoGameCharacter c, GripIK.Request r, boolean seatedPassive, long t0) {
        if (c == null || r == null) {
            return;
        }
        CharState st = state(c);
        long refAt = r.actWAt != 0 ? r.actWAt : (r.heldAt != 0 ? r.heldAt : st.lastFrameAt);
        st.frameDt = (refAt == 0 || t0 <= refAt || t0 - refAt > GripIK.ARM_RESET_NS)
                ? -1.0 : Math.min(GripIK.ARM_DT_MAX, (t0 - refAt) / 1e9);
        st.lastFrameAt = t0;
        if (!seatedPassive && (st.seatedW != 0 || st.seatedAt != 0)) {
            st.seatedW = 0;
            st.seatedAt = 0;
        }
        if (st.carryElbowAt != 0 && (t0 < st.carryElbowAt || t0 - st.carryElbowAt > GripIK.ARM_RESET_NS)) {
            st.carryElbowAt = 0;
        }
    }

    static double stepDt(CharState st, long prevNs, long nowNs) {
        if (prevNs == 0) {
            return -1.0;
        }
        double raw = dtOf(prevNs, nowNs);
        if (raw < 0) {
            return -1.0;
        }
        return st.frameDt >= 0 ? Math.max(raw, st.frameDt) : raw;
    }

    static double dtOf(long prevNs, long nowNs) {
        if (prevNs == 0 || nowNs <= prevNs || nowNs - prevNs > GripIK.ARM_RESET_NS) {
            return -1;
        }
        return Math.min(GripIK.ARM_DT_MAX, (nowNs - prevNs) / 1e9);
    }

    static double smoothStep(double cur, double goal, double dt, double tauAttack, double tauRelease) {
        if (dt < 0) {
            return goal;
        }
        double tau = Math.abs(goal) > Math.abs(cur) ? tauAttack : tauRelease;
        return cur + (goal - cur) * (1.0 - Math.exp(-dt / Math.max(1e-4, tau)));
    }

    static double rateStep(double cur, double goal, double dt, double speedRadPerSec) {
        if (dt < 0) {
            return goal;
        }
        double maxStep = speedRadPerSec * dt;
        return cur + Math.max(-maxStep, Math.min(maxStep, goal - cur));
    }

    // ------------------------------------------------------------------ 1. Shoulder LBS Twist Guard

    static ShoulderBindPair shoulderBinds(SkinningData sd, FpPose.Skeleton s) {
        ShoulderBindPair pair = SHOULDER_BINDS.get(sd);
        if (pair != null) {
            return pair;
        }
        int sp1 = GripIK.index(sd, "Bip01_Spine1");
        int lc = GripIK.index(sd, "Bip01_L_Clavicle");
        int rc = GripIK.index(sd, "Bip01_R_Clavicle");
        int maxIdx = Math.max(Math.max(sp1, Math.max(lc, rc)), s.n - 1);
        if (sp1 < 0 || lc < 0 || rc < 0 || !ArmNatural.hasBind(sd, maxIdx + 1)) {
            return null;
        }
        double[] rSp1 = ArmNatural.rotation(ArmNatural.bindWorld(sd, sp1));
        double[] rLC = ArmNatural.rotation(ArmNatural.bindWorld(sd, lc));
        double[] rRC = ArmNatural.rotation(ArmNatural.bindWorld(sd, rc));
        double[] rLUA = ArmNatural.rotation(ArmNatural.bindWorld(sd, s.ua));
        double[] rRUA = ArmNatural.rotation(ArmNatural.bindWorld(sd, s.rua));
        pair = new ShoulderBindPair();
        pair.side[0] = new ShoulderBind(
                GripIK.mul3(GripIK.transpose3(rSp1), rLUA),
                GripIK.mul3(GripIK.transpose3(rLC), rLUA),
                GripIK.mul3(GripIK.transpose3(rSp1), rLC),
                sp1, lc, rc);
        pair.side[1] = new ShoulderBind(
                GripIK.mul3(GripIK.transpose3(rSp1), rRUA),
                GripIK.mul3(GripIK.transpose3(rRC), rRUA),
                GripIK.mul3(GripIK.transpose3(rSp1), rRC),
                sp1, lc, rc);
        SHOULDER_BINDS.put(sd, pair);
        return pair;
    }

    /**
     * Share cross-body upper-arm axial twist onto the parent clavicle around the clavicle-to-shoulder
     * bone axis while bounding Spine1-to-Clavicle rear seam twist and keeping the upper arm, forearm,
     * elbow hinge, wrist, and hand exact in model space. Reduces deltoid linear-blend skinning collapse
     * across stances, reloads, and inspects without tearing the posterior deltoid seam.
     */
    static void stabilizeShoulder(IsoGameCharacter c, SkinningData sd, FpPose.Skeleton s,
            double[][] model, double[][] next, boolean[] driver, ArmNatural.Bind[] binds,
            ArmNatural.State natSt, int side, double[] UA, double[] FA, double[] H,
            boolean fresh, double dt, boolean isFp) {
        if (!enabled || !shoulderGuard || c == null || sd == null || s == null || next == null || driver == null) {
            return;
        }
        ShoulderBindPair pair = shoulderBinds(sd, s);
        if (pair == null) {
            return;
        }
        ShoulderBind sb = pair.side[side];
        int clavIdx = sb.clav[side];
        if (sb.spine1 >= model.length || clavIdx >= model.length || clavIdx < 0) {
            return;
        }
        double[] C0 = model[clavIdx];
        double[] csW = GripIK.sub(GripIK.pos(UA), GripIK.pos(C0));
        if (GripIK.norm(csW) < 1e-6) {
            return;
        }
        csW = GripIK.normalize(csW);
        double[] rClav = ArmNatural.rotation(C0);
        double[] rUA = ArmNatural.rotation(UA);
        double[] rSp1 = ArmNatural.rotation(model[sb.spine1]);
        double[] axisC = FpPose.rotate3(GripIK.transpose3(rClav), csW);
        double[] dR = GripIK.mul3(GripIK.transpose3(rClav), GripIK.mul3(rUA, GripIK.transpose3(sb.relCU)));
        double rollC = ArmNatural.twist(dR, axisC);
        double twSC = ArmNatural.twist(
                GripIK.mul3(GripIK.transpose3(sb.relSC), GripIK.mul3(GripIK.transpose3(rSp1), rClav)), axisC);

        boolean female = c.isFemale();
        double freeRad = isFp ? Math.toRadians(45) : Math.toRadians(20);
        double goalRoll = 0;
        if (Math.abs(rollC) > freeRad) {
            double excess = rollC - Math.copySign(freeRad, rollC);
            double share = isFp ? 0.32 : 0.42;
            double maxRoll = isFp ? Math.toRadians(22) : (female ? Math.toRadians(24) : Math.toRadians(15));
            goalRoll = Math.max(-maxRoll, Math.min(maxRoll, share * excess));
            // Bound resulting Spine1->Clavicle twist so posterior deltoid seam triangles never invert
            double maxSpineTwist = isFp ? Math.toRadians(24) : (female ? Math.toRadians(26) : Math.toRadians(17));
            double totalAfter = twSC + goalRoll;
            if (Math.abs(totalAfter) > maxSpineTwist) {
                double clampedTotal = Math.copySign(maxSpineTwist, totalAfter);
                goalRoll = clampedTotal - twSC;
                if (goalRoll * rollC < 0) {
                    goalRoll = 0;
                }
            }
        }

        CharState st = state(c);
        double stepDt = fresh ? dt : -1;
        double appliedRoll = rateStep(st.du[side], goalRoll, stepDt, SHOULDER_SMOOTH_SPEED);
        st.du[side] = appliedRoll;
        st.df[side] = natSt.rho[side];

        if (Math.abs(appliedRoll) > 1e-4) {
            double[] clavNew = C0.clone();
            double[] rNew = GripIK.mul3(rotAxis(csW, appliedRoll), rClav);
            GripIK.setRotation(clavNew, rNew, GripIK.columnScales(C0));
            next[clavIdx] = clavNew;
            driver[clavIdx] = true;
            shoulderAdjusts++;
            maxShoulderUntwistDeg = Math.max(maxShoulderUntwistDeg, Math.toDegrees(Math.abs(appliedRoll)));
        }
    }

    /** Offline/QA helper: evaluate deltoid twist mitigation (elbow swivel + clavicle axial roll) with exact hinge. */
    public static double[] evaluateShoulderGuard(double[] spine1Bind, double[] clavBind, double[] uaBind,
            double[] faBind, double[] handBind, double[] spine1, double[] clav, double[] UA, double[] FA, double[] H) {
        ArmNatural.Bind b = ArmNatural.bind(uaBind, faBind, handBind);
        ArmNatural.State nat0 = new ArmNatural.State();
        double[] u0 = UA.clone(), f0 = FA.clone();
        ArmNatural.solve(u0, f0, H, b, nat0, 0, false, 0, true, null);

        double[] rSp0 = ArmNatural.rotation(spine1Bind), rCl0 = ArmNatural.rotation(clavBind), rU0 = ArmNatural.rotation(uaBind);
        double[] relSU = GripIK.mul3(GripIK.transpose3(rSp0), rU0);
        double[] relCU = GripIK.mul3(GripIK.transpose3(rCl0), rU0);
        double[] rSp = ArmNatural.rotation(spine1), rCl = ArmNatural.rotation(clav);

        double[] rU_before = ArmNatural.rotation(u0);
        double twBefore = 0.55 * ArmNatural.twist(GripIK.mul3(GripIK.transpose3(relSU), GripIK.mul3(GripIK.transpose3(rSp), rU_before)), b.axisU)
                + 0.45 * ArmNatural.twist(GripIK.mul3(GripIK.transpose3(relCU), GripIK.mul3(GripIK.transpose3(rCl), rU_before)), b.axisU);

        // Pre-ArmNatural elbow swivel around shoulder->wrist balancing shoulder twist and wrist twist
        double[] sh = GripIK.pos(UA), wr = GripIK.pos(H);
        double[] swAx = GripIK.normalize(GripIK.sub(wr, sh));
        double bestSw = 0, bestCost = Double.POSITIVE_INFINITY;
        double[] bestU = u0, bestF = f0;
        for (double deg = -55; deg <= 55; deg += 5) {
            double ang = Math.toRadians(deg);
            double[] tr = GripIK.rigid(swAx, ang, sh);
            double[] uT = GripIK.mulNew(tr, UA), fT = GripIK.mulNew(tr, FA);
            ArmNatural.State stT = new ArmNatural.State();
            if (!ArmNatural.solve(uT, fT, H, b, stT, 0, false, 0, true, null)) {
                continue;
            }
            double[] rUT = ArmNatural.rotation(uT);
            double[] dSpT = GripIK.mul3(GripIK.transpose3(relSU), GripIK.mul3(GripIK.transpose3(rSp), rUT));
            double twST = ArmNatural.twist(dSpT, b.axisU);
            double totST = rotAngle(dSpT);
            double cost = 3.2 * sq(Math.max(0, Math.abs(twST) - Math.toRadians(28)))
                    + 1.2 * sq(Math.max(0, totST - Math.toRadians(78)))
                    + 1.5 * sq(Math.max(0, Math.abs(stT.tau[0]) - Math.toRadians(125)))
                    + 0.06 * sq(ang);
            if (cost < bestCost) {
                bestCost = cost;
                bestSw = ang;
                bestU = uT;
                bestF = fT;
            }
        }
        // Post-ArmNatural clavicle axial roll around clavicle->shoulder axis (0 deg hinge error)
        double[] rUA = ArmNatural.rotation(bestU);
        double[] csW = GripIK.normalize(GripIK.sub(GripIK.pos(bestU), GripIK.pos(clav)));
        double[] axisC = FpPose.rotate3(GripIK.transpose3(rCl), csW);
        double rollC = ArmNatural.twist(GripIK.mul3(GripIK.transpose3(rCl), GripIK.mul3(rUA, GripIK.transpose3(relCU))), axisC);
        double clavRoll = Math.abs(rollC) > Math.toRadians(14)
                ? Math.max(-Math.toRadians(30), Math.min(Math.toRadians(30), 0.58 * (rollC - Math.copySign(Math.toRadians(14), rollC))))
                : 0;
        double[] rClAfter = GripIK.mul3(rotAxis(csW, clavRoll), rCl);
        double twAfter = 0.55 * ArmNatural.twist(GripIK.mul3(GripIK.transpose3(relSU), GripIK.mul3(GripIK.transpose3(rSp), rUA)), b.axisU)
                + 0.45 * ArmNatural.twist(GripIK.mul3(GripIK.transpose3(relCU), GripIK.mul3(GripIK.transpose3(rClAfter), rUA)), b.axisU);
        return new double[] {Math.toDegrees(twBefore), Math.toDegrees(twAfter), Math.toDegrees(bestSw), Math.toDegrees(clavRoll)};
    }

    // ------------------------------------------------------------------ 2. Relief Smooth Decay & CarryPush Rate Limit

    /**
     * Smoothly decay r.relief toward zero instead of slamming it to zero on the first frame
     * a stance transition or hold-pole change disables active relief search.
     */
    static void decayRelief(GripIK.Request r, double[] UAn, double[] FAn, double[] Hn,
            double[] elbowSide, long t0, boolean resetNow) {
        if (!enabled || resetNow || r.reliefAt == 0 || Math.abs(r.relief) < 1e-4) {
            r.relief = 0;
            r.reliefAt = 0;
            return;
        }
        double dt = dtOf(r.reliefAt, t0);
        if (dt < 0) {
            r.relief = 0;
            r.reliefAt = 0;
            return;
        }
        double next = rateStep(r.relief, 0, dt, GripIK.CLEAR_SPEED);
        r.relief = next;
        r.reliefAt = Math.abs(next) < 1e-4 ? 0 : t0;
        if (Math.abs(next) > 1e-4) {
            double[] sh = GripIK.pos(UAn);
            double[] axis = GripIK.normalize(GripIK.sub(GripIK.pos(Hn), sh));
            if (GripIK.norm(axis) > 1e-6) {
                double[] turn = GripIK.rigid(axis, next, sh);
                double[] u = GripIK.mulNew(turn, UAn);
                double[] f = GripIK.mulNew(turn, FAn);
                System.arraycopy(u, 0, UAn, 0, 16);
                System.arraycopy(f, 0, FAn, 0, 16);
                if (elbowSide != null) {
                    double[] rotSide = GripIK.rotateVec(axis, next, elbowSide);
                    System.arraycopy(rotSide, 0, elbowSide, 0, 3);
                }
                reliefDecays++;
            }
        }
    }

    /** Rate-limit carryPush elbowTurn update so elbow orientation never jumps in a single frame. */
    static double smoothElbowTurn(double prevTurn, double goalTurn, long prevAt, long nowNs, boolean instant) {
        if (!enabled || instant || prevAt == 0) {
            return goalTurn;
        }
        double dt = dtOf(prevAt, nowNs);
        return rateStep(prevTurn, goalTurn, dt, GripIK.CLEAR_SPEED);
    }

    /**
     * Rate-limit carryPush elbowTurn and rotate (UAn, FAn, elbowSide) by (smoothTurn - resTurn)
     * on the same frame so rendered upper-arm and forearm bones follow the smoothed angle rather
     * than jumping to carryClearedPose's unsmoothed output.
     */
    static void applySmoothedElbowTurn(IsoGameCharacter c, GripIK.Request r,
            double[] UAn, double[] FAn, double[] Hn, double[] elbowSide,
            double resTurn, long t0, boolean instant) {
        if (r == null) {
            return;
        }
        CharState st = c != null ? state(c) : null;
        double smoothTurn;
        if (!enabled || instant) {
            smoothTurn = resTurn;
        } else {
            double dt;
            double prev;
            if (st != null && st.carryElbowAt != 0 && dtOf(st.carryElbowAt, t0) >= 0) {
                dt = stepDt(st, st.carryElbowAt, t0);
                prev = st.carryElbowTurn;
            } else if (st != null && st.frameDt > 0) {
                dt = st.frameDt;
                prev = r.elbowTurn;
            } else {
                dt = dtOf(r.elbowAt, t0);
                prev = r.elbowTurn;
            }
            smoothTurn = rateStep(prev, resTurn, dt, GripIK.CLEAR_SPEED);
        }
        double delta = smoothTurn - resTurn;
        if (Math.abs(delta) > 1e-5 && UAn != null && FAn != null && Hn != null) {
            double[] sh = GripIK.pos(UAn);
            double[] axis = GripIK.normalize(GripIK.sub(GripIK.pos(Hn), sh));
            if (GripIK.norm(axis) > 1e-6) {
                double[] turn = GripIK.rigid(axis, delta, sh);
                double[] u = GripIK.mulNew(turn, UAn);
                double[] f = GripIK.mulNew(turn, FAn);
                System.arraycopy(u, 0, UAn, 0, 16);
                System.arraycopy(f, 0, FAn, 0, 16);
                if (elbowSide != null) {
                    double[] rotSide = GripIK.rotateVec(axis, delta, elbowSide);
                    System.arraycopy(rotSide, 0, elbowSide, 0, 3);
                }
            }
        }
        r.elbowTurn = smoothTurn;
        if (Math.abs(r.elbowTurn) > 1e-4) {
            r.elbowSide = Math.signum(r.elbowTurn);
        }
        if (st != null) {
            st.carryElbowTurn = smoothTurn;
            st.carryElbowAt = t0;
        }
    }

    // ------------------------------------------------------------------ 3. Compact SMG Wrist Flexion Relief

    /**
     * Jointly relieve extreme compact-SMG wrist flexion and cross-body left-shoulder deltoid twist
     * by swiveling the support elbow about the shoulder->wrist axis within strict torso, belt-box,
     * elevation, and lateral-clearance bounds, preserving an exact anatomical elbow hinge.
     */
    static void relieveWristFlexion(IsoGameCharacter c, GripIK.Request r, SkinningData sd,
            ArmNatural.Bind armBind, double[][] model, int[] chain,
            double[] Pn, double[] UAn, double[] FAn, double[] Hn, double[] elbowSide,
            double[] upAxis, double armElevCap, double w, double wm, long t0, boolean instant) {
        if (!enabled || (!wristRelief && !shoulderGuard) || c == null || w < 0.5 || wm > 0.05
                || safeIsAiming(c) || FpPose.requests.containsKey(c)) {
            if (c != null) {
                CharState st0 = CHAR_STATES.get(c);
                if (st0 != null) {
                    st0.wristSwivel = 0;
                    st0.wristW = 0;
                }
            }
            return;
        }
        double[] sh = GripIK.pos(UAn), el = GripIK.pos(FAn), wr = GripIK.pos(Hn);
        double[] hx = GripIK.normalize(new double[] {Hn[0], Hn[4], Hn[8]});
        double[] foreDir = GripIK.normalize(GripIK.sub(wr, el));
        double bend0 = Math.acos(clamp1(GripIK.dot(foreDir, hx)));
        CharState st = state(c);
        boolean snapEquip = r != null && (r.equipPending
                || (r.equipEnterAt != 0 && (!r.equipSettledFitDone || r.equipPostSettleFrames <= 8))
                || (r.equipWindowUntil != 0 && t0 <= r.equipWindowUntil));
        boolean freshWrist = instant || snapEquip || st.wristAt == 0 || t0 - st.wristAt > GripIK.ARM_RESET_NS || st.wristW < 0.5;
        double dt = freshWrist ? -1 : stepDt(st, st.wristAt, t0);
        st.wristAt = t0;
        st.wristW = w;

        double[] axis = GripIK.normalize(GripIK.sub(wr, sh));
        boolean bodyOk = chain != null && chain.length >= 4 && chain[0] >= 0 && chain[1] >= 0 && chain[2] >= 0 && chain[3] >= 0;
        double[][] vanTorso = c.isFemale() ? GripIK.TORSO_F : GripIK.TORSO_M;
        double[][] detTorso = c.isFemale() ? TORSO_DETAILED_F : TORSO_DETAILED_M;

        // Evaluate initial shoulder twist (when SkinningData and bind are available)
        ShoulderBind sb = null;
        double[] rSp1 = null;
        double twS0 = 0, totS0 = 0;
        FpPose.Skeleton skel = sd != null ? FpPose.skeleton(sd, model.length) : null;
        if (shoulderGuard && sd != null && armBind != null && skel != null) {
            ShoulderBindPair pair = shoulderBinds(sd, skel);
            if (pair != null && pair.side[0] != null && pair.side[0].spine1 < model.length) {
                sb = pair.side[0];
                rSp1 = ArmNatural.rotation(model[sb.spine1]);
                double[] u0 = UAn.clone(), f0 = FAn.clone();
                ArmNatural.State tmp0 = new ArmNatural.State();
                if (ArmNatural.solve(u0, f0, Hn, armBind, tmp0, 0, false, 0, true, null)) {
                    double[] dSp0 = GripIK.mul3(GripIK.transpose3(sb.relSU),
                            GripIK.mul3(GripIK.transpose3(rSp1), ArmNatural.rotation(u0)));
                    twS0 = ArmNatural.twist(dSp0, armBind.axisU);
                    totS0 = rotAngle(dSp0);
                }
            }
        }

        double elev0 = GripIK.dot(GripIK.sub(el, sh), upAxis);
        double[] chestM0 = bodyOk ? model[chain[2]] : null;
        double[] leftAxis0 = chestM0 != null ? GripIK.normalize(new double[] {chestM0[1], chestM0[5], chestM0[9]}) : null;
        double[] chestPos0 = chestM0 != null ? GripIK.pos(chestM0) : null;
        double chestLat0 = leftAxis0 != null ? GripIK.dot(GripIK.sub(el, chestPos0), leftAxis0) : 1.0;

        boolean isLmg = r != null && (r.obstacle != null || (r.p != null && r.p.length > 28 && r.p[28] > 0.5));
        boolean reliefClear = Math.abs(r.relief) <= Math.toRadians(90);
        boolean needWrist = wristRelief && !isLmg && reliefClear && bend0 > WRIST_RELIEF_START;
        boolean needOutwardLow = bodyOk && !isLmg && reliefClear && r.obstacle == null && elev0 <= 0.5 * CM && chestLat0 < 10.8 * CM;
        boolean needShoulder = shoulderGuard && !isLmg && sb != null && r.obstacle == null
                && Math.abs(r.relief) <= Math.toRadians(35)
                && (Math.abs(twS0) > Math.toRadians(58) || (totS0 > Math.toRadians(92) && Math.abs(twS0) > Math.toRadians(42)));

        double dVan0 = bodyOk ? GripIK.clearDepth(model, chain, sh, el, wr, vanTorso) : -1;
        double dDet0 = bodyOk ? GripIK.clearDepth(model, chain, sh, el, wr, detTorso) : -1;
        double dOb0 = r.obstacle != null ? GripIK.obDepth(Pn, r.obstacle, sh, el, wr) : -1;
        double allowVan = Math.max(0.0, dVan0) + 0.02 * CM;
        double allowDet = Math.max(0.0, dDet0) + 0.05 * CM;
        double allowOb = Math.max(0.0, dOb0) + 0.05 * CM;

        double goalSwivel = 0;
        if ((needWrist || needShoulder || needOutwardLow) && GripIK.norm(axis) > 1e-6) {
            if (needWrist) {
                maxWristReliefBeforeDeg = Math.max(maxWristReliefBeforeDeg, Math.toDegrees(bend0));
            }
            double elevCap = needWrist
                    ? Math.min(armElevCap, -1.0 * CM)
                    : Math.min(elev0 <= 0.05 * CM ? Math.min(0.0, armElevCap) : Math.min(armElevCap, 2.0 * CM),
                            elev0 + 0.25 * CM);
            double[] leftAxis = leftAxis0;
            double[] chestPos = chestPos0;
            boolean keepOutward = !needWrist && leftAxis != null && elev0 <= 0.5 * CM && chestLat0 >= 9.5 * CM;
            double minChestLat = Math.min(chestLat0, 10.5 * CM);
            if (dVan0 > 1.5 * CM && !needOutwardLow) {
                return;
            }
            double bendCap = Math.max(WRIST_RELIEF_CAP, Math.min(bend0 + Math.toRadians(2), Math.toRadians(82)));
            double maxSearchDeg = needWrist ? 80.0 : 55.0;

            double bestCost = Double.POSITIVE_INFINITY;
            double bestAng = 0;
            ArmNatural.State tmpSt = new ArmNatural.State();

            for (int pass = 0; pass < 2; pass++) {
                double loDeg = pass == 0 ? -maxSearchDeg : Math.max(-maxSearchDeg, Math.toDegrees(bestAng) - 4);
                double hiDeg = pass == 0 ? maxSearchDeg : Math.min(maxSearchDeg, Math.toDegrees(bestAng) + 4);
                double stepDeg = pass == 0 ? 5.0 : 1.0;
                for (double deg = loDeg; deg <= hiDeg + 1e-6; deg += stepDeg) {
                    double ang = Math.toRadians(deg);
                    double[] eT = GripIK.add(sh, GripIK.rotateVec(axis, ang, GripIK.sub(el, sh)));
                    double elev = GripIK.dot(GripIK.sub(eT, sh), upAxis);
                    if (elev > elevCap) {
                        continue;
                    }
                    double chestLatT = leftAxis != null ? GripIK.dot(GripIK.sub(eT, chestPos), leftAxis) : 1.0;
                    if (keepOutward && chestLatT < minChestLat) {
                        continue;
                    }
                    double[] fT = GripIK.normalize(GripIK.sub(wr, eT));
                    double bT = Math.acos(clamp1(GripIK.dot(fT, hx)));
                    if (bT > bendCap) {
                        continue;
                    }
                    double dVan = bodyOk ? GripIK.clearDepth(model, chain, sh, eT, wr, vanTorso) : -1;
                    if (dVan > allowVan) {
                        continue;
                    }
                    if (bodyOk && Math.abs(r.relief) > 1e-3 && dVan > 0) {
                        double[] ePre = GripIK.add(sh, GripIK.rotateVec(axis, -r.relief, GripIK.sub(eT, sh)));
                        double dPre = GripIK.clearDepth(model, chain, sh, ePre, wr, vanTorso);
                        if (dVan > Math.max(0.0, dPre) + 0.05 * CM) {
                            continue;
                        }
                    }
                    double dDet = bodyOk ? GripIK.clearDepth(model, chain, sh, eT, wr, detTorso) : -1;
                    if (dDet > allowDet) {
                        continue;
                    }
                    double dOb = r.obstacle != null ? GripIK.obDepth(Pn, r.obstacle, sh, eT, wr) : -1;
                    if (r.obstacle != null && dOb > allowOb) {
                        continue;
                    }

                    double shCost = 0;
                    if (sb != null && armBind != null) {
                        double[] tr = GripIK.rigid(axis, ang, sh);
                        double[] uT = GripIK.mulNew(tr, UAn);
                        double[] faT = GripIK.mulNew(tr, FAn);
                        if (ArmNatural.solve(uT, faT, Hn, armBind, tmpSt, 0, false, 0, true, null)) {
                            double[] dSpT = GripIK.mul3(GripIK.transpose3(sb.relSU),
                                    GripIK.mul3(GripIK.transpose3(rSp1), ArmNatural.rotation(uT)));
                            double twST = ArmNatural.twist(dSpT, armBind.axisU);
                            double totST = rotAngle(dSpT);
                            shCost = 3.2 * sq(Math.max(0, Math.abs(twST) - Math.toRadians(28)))
                                    + 1.2 * sq(Math.max(0, totST - Math.toRadians(78)))
                                    + 1.5 * sq(Math.max(0, Math.abs(tmpSt.tau[0]) - Math.toRadians(125)));
                        }
                    }
                    double latCost = needOutwardLow ? 25.0 * sq(Math.max(0, (11.2 * CM - chestLatT) / CM)) : 0;
                    double cost = 22.0 * sq(Math.max(0, bT - WRIST_RELIEF_TARGET))
                            + shCost
                            + latCost
                            + 2.5 * sq(Math.max(0, elev / CM))
                            + 0.06 * sq(ang);
                    if (cost < bestCost) {
                        bestCost = cost;
                        bestAng = ang;
                    }
                }
            }
            goalSwivel = bestAng;
            if (needWrist && !needShoulder && !needOutwardLow) {
                goalSwivel *= smooth((bend0 - WRIST_RELIEF_START) / Math.toRadians(8));
            }
        }

        double applied = rateStep(st.wristSwivel, goalSwivel, dt, GripIK.CLEAR_SPEED);
        st.wristSwivel = applied;

        if (Math.abs(applied) > 1e-4 && GripIK.norm(axis) > 1e-6) {
            double[] turn = GripIK.rigid(axis, applied, sh);
            double[] u = GripIK.mulNew(turn, UAn);
            double[] f = GripIK.mulNew(turn, FAn);
            System.arraycopy(u, 0, UAn, 0, 16);
            System.arraycopy(f, 0, FAn, 0, 16);
            if (elbowSide != null) {
                double[] rotSide = GripIK.rotateVec(axis, applied, elbowSide);
                System.arraycopy(rotSide, 0, elbowSide, 0, 3);
            }
            wristReliefs++;
        }

        // Palm-pivoted ergonomic wrist relief when extreme short-forend geometry still exceeds WRIST_RELIEF_CAP:
        // pivots Hn around the palm grip contact point (WRIST_PALM_PIVOT_X along hand +X) and re-solves
        // the two-bone left arm to the shifted wrist so the palm and fingers stay seated on the forend
        // while wrist flexion stays strictly anatomical instead of saturating the 85-deg hard wall.
        if (wristRelief && !isLmg && dVan0 <= 1.5 * CM) {
            double[] fAfter = GripIK.normalize(GripIK.sub(GripIK.pos(Hn), GripIK.pos(FAn)));
            double[] hxAfter = GripIK.normalize(new double[] {Hn[0], Hn[4], Hn[8]});
            double bendAfter = Math.acos(clamp1(GripIK.dot(fAfter, hxAfter)));
            if (bendAfter > WRIST_RELIEF_CAP) {
                double[] palmPos = GripIK.point(Hn, WRIST_PALM_PIVOT_X, 0, 0);
                double l1 = GripIK.dist(GripIK.pos(FAn), sh);
                double l2 = GripIK.dist(GripIK.pos(Hn), GripIK.pos(FAn));
                double maxReach = (l1 + l2) * 0.988;
                boolean solvedPalm = false;
                for (int iter = 0; iter < 2; iter++) {
                    double[] fNow = GripIK.normalize(GripIK.sub(GripIK.pos(Hn), GripIK.pos(FAn)));
                    double[] hxNow = GripIK.normalize(new double[] {Hn[0], Hn[4], Hn[8]});
                    double bNow = Math.acos(clamp1(GripIK.dot(fNow, hxNow)));
                    if (bNow <= WRIST_RELIEF_CAP + Math.toRadians(0.5)) {
                        break;
                    }
                    double[] rotAx = GripIK.cross(hxNow, fNow);
                    if (GripIK.norm(rotAx) < 1e-6) {
                        break;
                    }
                    rotAx = GripIK.normalize(rotAx);
                    double want = Math.min(Math.toRadians(48), bNow - WRIST_RELIEF_CAP);
                    double[] bestU = null, bestF = null, bestH = null;
                    double lo = 0.0, hi = 1.0, bestS = 0.0;
                    for (int step = 0; step < 7; step++) {
                        double s = step == 0 ? 1.0 : 0.5 * (lo + hi);
                        double[] piv = GripIK.rigid(rotAx, want * s, palmPos);
                        double[] hCand = GripIK.mulNew(piv, Hn);
                        double[] wrCand = GripIK.pos(hCand);
                        boolean ok = GripIK.dist(wrCand, sh) <= maxReach;
                        double[] uCand = null, fCand = null, hOut = null;
                        if (ok) {
                            uCand = new double[16];
                            fCand = new double[16];
                            hOut = new double[16];
                            GripIK.solveArm(UAn, FAn, hCand, hCand, uCand, fCand, hOut);
                            double[] eCand = GripIK.pos(fCand);
                            double[] wCand = GripIK.pos(hOut);
                            if (GripIK.dot(GripIK.sub(eCand, sh), upAxis) > Math.max(elev0, armElevCap)) {
                                ok = false;
                            }
                            if (ok && bodyOk) {
                                double dV = GripIK.clearDepth(model, chain, sh, eCand, wCand, vanTorso);
                                double dD = GripIK.clearDepth(model, chain, sh, eCand, wCand, detTorso);
                                if (dV > allowVan + 0.15 * CM || dD > allowDet + 0.15 * CM) {
                                    ok = false;
                                }
                            }
                            if (ok && r.obstacle != null && GripIK.obDepth(Pn, r.obstacle, sh, eCand, wCand) > allowOb + 0.15 * CM) {
                                ok = false;
                            }
                        }
                        if (ok) {
                            bestS = s;
                            bestU = uCand;
                            bestF = fCand;
                            bestH = hOut;
                            if (step == 0) {
                                break;
                            }
                            lo = s;
                        } else {
                            hi = s;
                        }
                    }
                    if (bestS > 0.05 && bestU != null) {
                        System.arraycopy(bestU, 0, UAn, 0, 16);
                        System.arraycopy(bestF, 0, FAn, 0, 16);
                        System.arraycopy(bestH, 0, Hn, 0, 16);
                        if (elbowSide != null) {
                            double[] sw = GripIK.normalize(GripIK.sub(GripIK.pos(Hn), sh));
                            double[] elRel = GripIK.sub(GripIK.pos(FAn), sh);
                            double[] perp = GripIK.sub(elRel, GripIK.scale(sw, GripIK.dot(elRel, sw)));
                            if (GripIK.norm(perp) > 1e-6) {
                                double[] nPerp = GripIK.normalize(perp);
                                System.arraycopy(nPerp, 0, elbowSide, 0, 3);
                            }
                        }
                        solvedPalm = true;
                        wristReliefs++;
                    } else {
                        break;
                    }
                }
                double[] fEnd = GripIK.normalize(GripIK.sub(GripIK.pos(Hn), GripIK.pos(FAn)));
                double[] hxEnd = GripIK.normalize(new double[] {Hn[0], Hn[4], Hn[8]});
                bendAfter = Math.acos(clamp1(GripIK.dot(fEnd, hxEnd)));
                if (!solvedPalm && bendAfter > WRIST_RELIEF_CAP) {
                    double excess = Math.min(Math.toRadians(16), bendAfter - WRIST_RELIEF_CAP);
                    double[] rotAx = GripIK.cross(hxEnd, fEnd);
                    if (GripIK.norm(rotAx) > 1e-6) {
                        double[] qRot = GripIK.unitRotation(GripIK.rigid(GripIK.normalize(rotAx), excess, new double[3]));
                        double[] hRot = GripIK.mul3(qRot, GripIK.unitRotation(Hn));
                        GripIK.setRotation(Hn, hRot, GripIK.columnScales(Hn));
                        bendAfter -= excess;
                        wristReliefs++;
                    }
                }
            }
            if (bend0 > WRIST_RELIEF_START) {
                maxWristReliefAfterDeg = Math.max(maxWristReliefAfterDeg, Math.toDegrees(bendAfter));
            }
        }
    }

    // ------------------------------------------------------------------ 4. LMG High Ready & Pole Safety

    /** Ensure belt-fed LMG high-ready override points the muzzle clearly upward rather than horizontal. */
    static double adjustHighReadyElevation(double elevRad) {
        if (!enabled) {
            return elevRad;
        }
        return Math.max(elevRad, LMG_HIGH_MIN_ELEV);
    }

    /** Prevent weapon-space LMG elbow pole from inverting the support elbow above shoulder level. */
    static double[] sanitizeLmgPole(double[] pole, double[] upAxis) {
        if (!enabled || pole == null || upAxis == null) {
            return pole;
        }
        double upComp = GripIK.dot(pole, upAxis);
        if (upComp > 0.10) {
            // Project onto the horizontal plane and set final vertical component to -0.06 (~3.5 deg below shoulder)
            // so the elbow sits cleanly outside the belt box without vaulting overhead or smashing into the box.
            double[] horiz = GripIK.sub(pole, GripIK.scale(upAxis, upComp));
            if (GripIK.norm(horiz) > 1e-6) {
                horiz = GripIK.normalize(horiz);
                double targetY = -0.06;
                double horizScale = Math.sqrt(1.0 - targetY * targetY);
                return GripIK.normalize(GripIK.add(GripIK.scale(horiz, horizScale), GripIK.scale(upAxis, targetY)));
            }
        }
        return pole;
    }

    // ------------------------------------------------------------------ 5. Weapon-to-Body / Chin / Bust / Thigh / Box Clearance

    /**
     * Clear weapon buttstocks from chin/collarbone (Low Ready, Sneak, Sprint), clear magazines,
     * belt boxes, and bulky cylinders from TombM/TombF chest and bust, and keep weapons/arms above
     * raised thighs during Sprint, Run, Sneak, SprintToStop, and InTrees.
     * Moves Pn and right hand together while preserving natural bent-arm reach on both arms.
     */
    static boolean clearWeaponBody(IsoGameCharacter c, AnimationPlayer ap, GripIK.Request r, double[] q,
            double[][] model, SkinningData sd, int[] chain, double[] Pn, double[] rH,
            int rua, int rfa, double[] HR0, int ua, int fa, int lh,
            double aimW, boolean seatedPassive, boolean mounted, boolean acting, long t0) {
        if (!enabled || !bodyClearance || c == null || mounted || acting || seatedPassive || rH == HR0) {
            return false;
        }
        FpPose.Request fp = FpPose.requests.get(c);
        if (fp != null && fp.fpW > 0.5) {
            return false; // First-person view has its own camera/obstacle solver
        }
        if (chain == null || chain.length < 4 || chain[0] < 0 || chain[1] < 0 || chain[2] < 0 || chain[3] < 0) {
            return false;
        }
        int headIdx = GripIK.index(sd, "Bip01_Head");
        int lThigh = GripIK.index(sd, "Bip01_L_Thigh");
        int lCalf = GripIK.index(sd, "Bip01_L_Calf");
        int rThigh = GripIK.index(sd, "Bip01_R_Thigh");
        int rCalf = GripIK.index(sd, "Bip01_R_Calf");

        double[] pelvisPos = GripIK.pos(model[chain[0]]);
        double[] chestPos = GripIK.pos(model[chain[2]]);
        double[] neckPos = GripIK.pos(model[chain[3]]);
        double[][] cf = charFrame(pelvisPos, neckPos, GripIK.pos(model[ua]), GripIK.pos(model[rua]),
                GripIK.sub(GripIK.pos(Pn), chestPos));
        double[] left = cf[0], up = cf[1], fwd = cf[2];

        double[][] torso = c.isFemale() ? TORSO_DETAILED_F : TORSO_DETAILED_M;
        double thighR = c.isFemale() ? THIGH_CLEAR_RADIUS_F : THIGH_CLEAR_RADIUS_M;
        boolean sprinting = isSprintingOrStop(c, ap);
        boolean inTrees = hasTrackSub(ap, "Trees");
        boolean sprintStop = hasTrackSub(ap, "SprintToStop");
        boolean sneaking = safeIsSneaking(c);
        boolean running = safeIsRunning(c);
        boolean aimingNow = safeIsAiming(c);
        boolean isLmg = r.obstacle != null || q[28] > 0.5;
        double[] boreDir = GripIK.normalize(new double[] {Pn[1], Pn[5], Pn[9]});
        boolean lowBore = GripIK.dot(boreDir, up) < -0.22;
        // Raw shoulder-pocket proximity ws stays high in Low Ready even when not aiming;
        // gate non-aim chin/body clearance on actual aiming state or clearly lowered bore.
        boolean nonAim = !aimingNow || lowBore;

        double needFwd = 0, needUp = 0, needRight = 0;
        double worstHeadPen = 0;

        // (A) Chin / Face / Collarbone clearance for buttstock, top comb, and rear receiver (Low Ready, Sneak, InTrees, Sprint)
        if (nonAim && r.hg == null && (q[62] < 0.5 || sprinting || inTrees || sneaking)
                && headIdx >= 0 && headIdx < model.length) {
            double[] headPos = GripIK.pos(model[headIdx]);
            double[] chinPos = GripIK.add(headPos, GripIK.add(GripIK.scale(up, -1.8 * CM), GripIK.scale(fwd, 5.5 * CM)));
            double[] facePos = GripIK.add(headPos, GripIK.add(GripIK.scale(up, 4.0 * CM), GripIK.scale(fwd, 6.0 * CM)));
            double[] buttLocal = q[18] > 0.5 ? new double[] {q[19], q[20], q[21]} : new double[] {0, -26 * CM, 0};
            double[][] headSamples = {
                GripIK.point(Pn, buttLocal[0], buttLocal[1], buttLocal[2]),
                GripIK.point(Pn, buttLocal[0], buttLocal[1] * 1.05, buttLocal[2] + 6.5 * CM),
                GripIK.point(Pn, buttLocal[0], buttLocal[1] * 0.55, buttLocal[2] + 7.0 * CM),
                GripIK.point(Pn, 0, 0, 7.5 * CM),
                GripIK.pos(Pn)
            };
            for (double[] pt : headSamples) {
                double dChin = HEAD_CLEAR_RADIUS - GripIK.dist(pt, chinPos);
                double dFace = FACE_CLEAR_RADIUS - GripIK.dist(pt, facePos);
                double dNeck = NECK_CLEAR_RADIUS - distToSegment(pt, chestPos, chinPos);
                worstHeadPen = Math.max(worstHeadPen, Math.max(Math.max(dChin, dFace), dNeck));
            }
            if (worstHeadPen > 0) {
                double headFwdCap = isLmg ? 4.2 * CM : 5.5 * CM;
                needFwd = Math.max(needFwd, Math.min(headFwdCap, worstHeadPen + 1.4 * CM));
                // Do not push heavy patrol-carried LMGs downward toward the floor
                if (!(isLmg && q[62] > 0.5)) {
                    needUp = Math.min(needUp, -Math.min(isLmg ? 2.5 * CM : 4.2 * CM, worstHeadPen * 0.70 + 1.0 * CM));
                }
            }
        }

        // (B) Chest & Bust clearance for receiver, belt boxes, installed magazines, and bulky cylinders (MSGL)
        // Never push an actively aimed weapon (including belt-fed LMGs) forward off the shoulder pocket.
        if (nonAim || inTrees) {
            boolean patrolStationary = q[62] > 0.5 && !sprinting && !inTrees && !sneaking && !running
                    && r.obstacle == null && q[28] < 0.5;
            double worstTorsoPen = 0;
            // Receiver & forend samples along Prop1 Y (skip slim Patrol receivers so carryPush owns wrist clearance)
            double receiverRadius = r.wrap != null ? estimateWrapRadius(r.wrap) : 2.6 * CM;
            if (!patrolStationary || receiverRadius > 4.2 * CM) {
                double bodyRad = Math.max(2.6 * CM, receiverRadius);
                for (double yCm : new double[] {-14, -4, 6, 16}) {
                    double[] pt = GripIK.point(Pn, 0, yCm * CM, 0);
                    worstTorsoPen = Math.max(worstTorsoPen, torsoPointDepth(model, chain, pt, bodyRad, torso));
                }
            }
            // Belt box corners and face centers
            if (r.obstacle != null) {
                worstTorsoPen = Math.max(worstTorsoPen, obstacleTorsoDepth(Pn, r.obstacle, model, chain, torso));
            } else if (q[28] > 0.5) {
                // PKM/PKP bare box hold footprint
                double[] pkBox = {-7.5 * CM, -1.0 * CM, -11.5 * CM, 7.5 * CM, 13.0 * CM, -1.0 * CM};
                worstTorsoPen = Math.max(worstTorsoPen, obstacleTorsoDepth(Pn, pkBox, model, chain, torso));
            }
            // Installed magazines / drums / 40mm cylinders
            double magRad = r.mags != null ? maxMagRadius(r.mags) : 0;
            if (r.mags != null && (!patrolStationary || magRad > 4.2 * CM)) {
                worstTorsoPen = Math.max(worstTorsoPen, magsTorsoDepth(Pn, r.mags, model, chain, torso));
            }
            if (worstTorsoPen > 0) {
                boolean bulkyMag = magRad > 4.2 * CM || receiverRadius > 4.2 * CM;
                double extra = inTrees ? 2.0 * CM : (isLmg || bulkyMag ? 0.9 * CM : 1.4 * CM);
                double pushCap = isLmg ? LMG_BODY_PUSH_MAX : (bulkyMag && !inTrees && !sprinting ? 4.8 * CM : BODY_PUSH_MAX);
                needFwd = Math.max(needFwd, Math.min(pushCap, worstTorsoPen + extra));
                if (isLmg && c.isFemale()) {
                    needRight = Math.max(needRight, Math.min(1.5 * CM, worstTorsoPen * 0.25));
                }
            }
        }

        // (C) Thigh & Knee clearance during Sprint, Run, Sneak, SprintToStop, and handgun knee-dip
        boolean dynamicLocomotion = sprinting || running || sprintStop;
        if ((dynamicLocomotion || (sneaking && !isLmg)) && lThigh >= 0 && lCalf >= 0 && rThigh >= 0 && rCalf >= 0) {
            double[] lT = GripIK.pos(model[lThigh]), lC = GripIK.pos(model[lCalf]);
            double[] rT = GripIK.pos(model[rThigh]), rC = GripIK.pos(model[rCalf]);
            double worstThighPen = 0;

            double[] rhPos = GripIK.pos(rH);
            double[] pPos = GripIK.pos(Pn);
            double[] forePt = GripIK.point(Pn, 0, 22 * CM, 0);
            double[] magLow = GripIK.point(Pn, 0, 4 * CM, -12 * CM);
            double[][] thighSamples = {rhPos, pPos, forePt, magLow};
            for (double[] pt : thighSamples) {
                double dL = (thighR + 2.2 * CM) - distToSegment(pt, lT, lC);
                double dR = (thighR + 2.2 * CM) - distToSegment(pt, rT, rC);
                worstThighPen = Math.max(worstThighPen, Math.max(dL, dR));
            }
            if (r.obstacle != null) {
                double[] obBot = GripIK.point(Pn, (r.obstacle[0] + r.obstacle[3]) * 0.5,
                        (r.obstacle[1] + r.obstacle[4]) * 0.5, r.obstacle[2]);
                worstThighPen = Math.max(worstThighPen, (thighR + 2.5 * CM) - Math.min(
                        distToSegment(obBot, lT, lC), distToSegment(obBot, rT, rC)));
            }
            // Prevent handgun SprintToStop / Sprint knee-sink without lifting long rifles vertically against the face
            if (r.hg != null && (sprintStop || sprinting)) {
                double minH = GripIK.dot(GripIK.sub(pPos, pelvisPos), up);
                double floor = 10.0 * CM;
                if (minH < floor) {
                    worstThighPen = Math.max(worstThighPen, floor - minH);
                }
            }
            if (worstThighPen > 0) {
                if (worstHeadPen > 0 || (sneaking && !dynamicLocomotion)) {
                    // Stationary crouch or active chin conflict: clear forward instead of lifting buttstock into chin
                    needFwd = Math.max(needFwd, Math.min(isLmg ? LMG_BODY_PUSH_MAX : BODY_PUSH_MAX, worstThighPen + 2.0 * CM));
                } else {
                    double liftCap = r.hg != null ? BODY_LIFT_MAX : 5.5 * CM;
                    needUp = Math.max(needUp, Math.min(liftCap, worstThighPen + 1.5 * CM));
                    needFwd = Math.max(needFwd, Math.min(4.5 * CM, worstThighPen * 0.45));
                }
            }
        }

        // Smooth displacement over time (snap immediately during equip settle; reset on weapon swap)
        CharState st = state(c);
        if (st.clearItem != r.item) {
            st.clearItem = r.item;
            st.clearFwd = st.clearUp = st.clearRight = 0;
            st.clearAt = 0;
        }
        boolean snapEquip = r.equipPending
                || (r.equipEnterAt != 0 && (!r.equipSettledFitDone || r.equipPostSettleFrames <= 8))
                || (r.equipWindowUntil != 0 && t0 <= r.equipWindowUntil);
        double dt = snapEquip ? -1 : stepDt(st, st.clearAt, t0);
        st.clearAt = t0;
        double fNow = smoothStep(st.clearFwd, needFwd, dt, GripIK.CLEAR_ATTACK_S, GripIK.CLEAR_FREE_S);
        double uNow = smoothStep(st.clearUp, needUp, dt, GripIK.CLEAR_ATTACK_S, GripIK.CLEAR_FREE_S);
        double rNow = smoothStep(st.clearRight, needRight, dt, GripIK.CLEAR_ATTACK_S, GripIK.CLEAR_FREE_S);
        st.clearFwd = fNow;
        st.clearUp = uNow;
        st.clearRight = rNow;

        if (Math.abs(fNow) < 1e-5 && Math.abs(uNow) < 1e-5 && Math.abs(rNow) < 1e-5) {
            return false;
        }
        double[] shift = GripIK.add(GripIK.add(GripIK.scale(fwd, fNow), GripIK.scale(up, uNow)),
                GripIK.scale(left, -rNow));

        // Clamp shift so BOTH arms retain natural elbow bend without zeroing tangential clearance
        double[] rSh = GripIK.pos(model[rua]);
        double[] rBase = GripIK.pos(rH);
        double rMaxFrac = isLmg ? 0.88 : 0.93;
        double rMax = (GripIK.dist(GripIK.pos(model[rfa]), rSh) + GripIK.dist(GripIK.pos(HR0), GripIK.pos(model[rfa]))) * rMaxFrac;
        double rAllowed = Math.max(rMax, GripIK.dist(rBase, rSh));
        double[] rTarget = GripIK.add(rBase, shift);
        double rDist = GripIK.dist(rTarget, rSh);
        if (rDist > rAllowed && rDist > 1e-6) {
            double[] clamped = GripIK.add(rSh, GripIK.scale(GripIK.sub(rTarget, rSh), rAllowed / rDist));
            shift = GripIK.sub(clamped, rBase);
        }
        if (r.hg == null && ua >= 0 && fa >= 0 && lh >= 0 && lh < model.length) {
            double[] lSh = GripIK.pos(model[ua]);
            double[] lBase = GripIK.pos(model[lh]);
            double lMaxFrac = isLmg ? 0.90 : 0.93;
            double lMax = (GripIK.dist(GripIK.pos(model[fa]), lSh) + GripIK.dist(lBase, GripIK.pos(model[fa]))) * lMaxFrac;
            double lAllowed = Math.max(lMax, GripIK.dist(lBase, lSh));
            double[] lTarget = GripIK.add(lBase, shift);
            double lDist = GripIK.dist(lTarget, lSh);
            if (lDist > lAllowed && lDist > 1e-6) {
                double[] clamped = GripIK.add(lSh, GripIK.scale(GripIK.sub(lTarget, lSh), lAllowed / lDist));
                shift = GripIK.sub(clamped, lBase);
            }
        }
        if (GripIK.norm(shift) < 1e-5) {
            return false;
        }
        GripIK.setPos(Pn, GripIK.add(GripIK.pos(Pn), shift));
        GripIK.setPos(rH, GripIK.add(GripIK.pos(rH), shift));
        bodyClears++;
        return true;
    }

    // ------------------------------------------------------------------ 6. Bullpup Rear-Magazine Right-Forearm Clearance

    /**
     * Detect rear-mounted bullpup magazines geometrically from r.mags (magazine behind right grip)
     * and flare the right elbow outward so the right forearm clears the magazine body in all stances.
     */
    static boolean clearBullpupRightArm(IsoGameCharacter c, GripIK.Request r, double[] Pn,
            double[] rUA, double[] rFA, double[] rH, double[][] model, int[] chain, long t0) {
        if (!enabled || !bullpupClearance || c == null || r.mags == null || r.mags.length == 0 || r.right == null) {
            return false;
        }
        double[] invP = GripIK.inverse(Pn);
        double[] eLocal = GripIK.point(invP, rFA[3], rFA[7], rFA[11]);
        double[] wLocal = GripIK.point(invP, rH[3], rH[7], rH[11]);

        // Check whether any installed magazine sits behind the right grip (bullpup layout)
        double depth0 = rearMagForearmDepth(r.mags, r.right[1], eLocal, wLocal);
        CharState st = state(c);
        boolean snapEquip = r.equipPending
                || (r.equipEnterAt != 0 && (!r.equipSettledFitDone || r.equipPostSettleFrames <= 8))
                || (r.equipWindowUntil != 0 && t0 <= r.equipWindowUntil);
        double dt = snapEquip ? -1 : stepDt(st, st.bullpupAt, t0);
        st.bullpupAt = t0;

        double goalFlare = 0;
        if (depth0 > 0) {
            double[] rSh = GripIK.pos(rUA), rEl = GripIK.pos(rFA), rWr = GripIK.pos(rH);
            double[] axis = GripIK.normalize(GripIK.sub(rWr, rSh));
            double[] chestM = chain != null && chain.length > 2 && chain[2] >= 0 ? model[chain[2]] : null;
            double[] rightOut = chestM != null ? GripIK.normalize(new double[] {-chestM[1], -chestM[5], -chestM[9]})
                    : new double[] {-1, 0, 0};
            if (GripIK.norm(axis) > 1e-6) {
                double bestD = depth0;
                double bestAng = 0;
                // Choose sign that moves right elbow outward (+rightOut)
                double[] ePlus = GripIK.add(rSh, GripIK.rotateVec(axis, Math.toRadians(15), GripIK.sub(rEl, rSh)));
                double outSign = GripIK.dot(GripIK.sub(ePlus, rEl), rightOut) >= 0 ? 1.0 : -1.0;
                for (double deg = 4; deg <= 45; deg += 3) {
                    double ang = outSign * Math.toRadians(deg);
                    double[] eT = GripIK.add(rSh, GripIK.rotateVec(axis, ang, GripIK.sub(rEl, rSh)));
                    double[] eLoc = GripIK.point(invP, eT[0], eT[1], eT[2]);
                    double d = rearMagForearmDepth(r.mags, r.right[1], eLoc, wLocal);
                    if (d <= 0) {
                        bestAng = ang;
                        bestD = 0;
                        break;
                    }
                    if (d < bestD) {
                        bestD = d;
                        bestAng = ang;
                    }
                }
                goalFlare = bestAng;
            }
        }

        double applied = rateStep(st.bullpupFlare, goalFlare, dt, GripIK.CLEAR_SPEED);
        st.bullpupFlare = applied;
        if (Math.abs(applied) < 1e-4) {
            return false;
        }
        double[] rSh = GripIK.pos(rUA);
        double[] axis = GripIK.normalize(GripIK.sub(GripIK.pos(rH), rSh));
        if (GripIK.norm(axis) < 1e-6) {
            return false;
        }
        double[] turn = GripIK.rigid(axis, applied, rSh);
        double[] uNew = GripIK.mulNew(turn, rUA);
        double[] fNew = GripIK.mulNew(turn, rFA);
        System.arraycopy(uNew, 0, rUA, 0, 16);
        System.arraycopy(fNew, 0, rFA, 0, 16);
        bullpupClears++;
        return true;
    }

    /** Penetration depth (>0) of right forearm capsule inside any rear-mounted magazine behind gripY. */
    static double rearMagForearmDepth(double[][] mags, double gripY, double[] eProp, double[] wProp) {
        double worst = -1;
        for (double[] m : mags) {
            int n = (m.length - 13) / 4;
            if (n <= 0) {
                continue;
            }
            // Check magazine center in Prop1 Y: bullpup magazine lies behind right wrist (y < gripY - 1.5 cm)
            // Compute inverse of Prop1->part translation rough check using the magazine slices transformed
            boolean hasRear = false;
            for (int si = 0; si <= 4; si++) {
                double t = si * 0.25;
                double px = eProp[0] + (wProp[0] - eProp[0]) * t;
                double py = eProp[1] + (wProp[1] - eProp[1]) * t;
                double pz = eProp[2] + (wProp[2] - eProp[2]) * t;
                if (py >= gripY - 1.5 * CM) {
                    continue; // forward of pistol grip: not a bullpup rear magwell
                }
                hasRear = true;
                double mx = m[0] * px + m[1] * py + m[2] * pz + m[3];
                double my = m[4] * px + m[5] * py + m[6] * pz + m[7];
                double mz = m[8] * px + m[9] * py + m[10] * pz + m[11];
                int k = (int) Math.floor((my - m[12]) / GripIK.MAG_SLICE + 0.5);
                if (k < 0 || k >= n) {
                    continue;
                }
                int b = 13 + 4 * k;
                if (m[b] == 0 && m[b + 1] == 0 && m[b + 2] == 0 && m[b + 3] == 0) {
                    continue;
                }
                double dx = Math.max(0, Math.max(m[b] - mx, mx - m[b + 1]));
                double dz = Math.max(0, Math.max(m[b + 2] - mz, mz - m[b + 3]));
                double outside = Math.hypot(dx, dz);
                double inside = Math.min(Math.min(mx - m[b], m[b + 1] - mx), Math.min(mz - m[b + 2], m[b + 3] - mz));
                double sd = outside > 0 ? outside : -inside;
                worst = Math.max(worst, BULLPUP_FORE_MARGIN - sd);
            }
            if (!hasRear) {
                continue;
            }
        }
        return worst;
    }

    // ------------------------------------------------------------------ 7. Ground Sit & Chair Sit Two-Handed Lap Hold

    /**
     * True whenever a character is passively seated (ground or chair) and not aiming or performing a
     * reload/rack/inspect/throw action; residual carry-stance clips (TW_Contact_ or TW_HGCarry_) do not
     * suppress the seated lap hold.
     */
    static boolean isSeatedHoldEligible(IsoGameCharacter c, AnimationPlayer ap, boolean seatedPassive) {
        if (!enabled || !seatedHold || c == null) {
            return seatedPassive;
        }
        if (seatedPassive) {
            return true;
        }
        if (!GripIK.isSeated(c) || safeIsAiming(c) || GripIK.mags.get(c) != null) {
            return false;
        }
        if (safeVarBool(c, "isLoading") || safeVarBool(c, "isRacking") || safeVarBool(c, "isUnloading")
                || safeVarBool(c, "TWMagCheck") || safeVarBool(c, "TWMagDrop")) {
            return false;
        }
        java.util.List<AnimationTrack> tracks = safeTracks(ap);
        if (tracks != null) {
            for (AnimationTrack tr : tracks) {
                if (tr == null || tr.getClip() == null || tr.getBlendWeight() <= 1e-3) {
                    continue;
                }
                String name = tr.getClip().name;
                if (name == null) {
                    continue;
                }
                if (name.startsWith("TW_Contact_") || name.startsWith("TW_HGCarry_")) {
                    continue; // Passive carry blend does not block seated lap hold
                }
                if (name.startsWith("TW_") || name.startsWith("TWRound_") || name.startsWith("TWL_")
                        || name.contains("Reload") || name.contains("Unload") || name.contains("Rack")) {
                    return false;
                }
            }
        }
        return true;
    }

    /**
     * Keep every weapon cleanly held across the lap (long guns) or resting above the right thigh
     * (handguns) during Sit_Ground and Sit_Chair so GripIK never abandons the weapon piercing shins,
     * thighs, floor, or chair back.
     */
    static boolean solveSeated(IsoGameCharacter c, AnimationPlayer ap, SkinningData sd,
            AnimatorsBoneTransform[] bt, Matrix4f tmp, GripIK.Request r, double[] q,
            double[][] model, int[] chain, int lc, int ua, int fa, int lh,
            int rc, int rua, int rfa, int rh, int prop, double[] P0, double[] HR0, double[] HL,
            long t0) {
        if (!enabled || !seatedHold || c == null) {
            return false;
        }
        if (chain == null || chain.length < 4 || chain[0] < 0 || chain[2] < 0 || chain[3] < 0) {
            return false;
        }
        CharState st = state(c);
        boolean gettingUp = "getup".equalsIgnoreCase(safeActionState(c))
                || safeVarBool(c, "forceGetUp");
        double goalW = gettingUp ? 0.0 : 1.0;
        double dt = st.seatedAt == 0 ? (st.frameDt > 0 ? st.frameDt : 1.0 / 60.0) : stepDt(st, st.seatedAt, t0);
        if (dt < 0) {
            dt = 1.0 / 60.0;
        }
        st.seatedAt = t0;
        double sw = smoothStep(st.seatedW, goalW, dt, SEATED_BLEND_S, SEATED_BLEND_S);
        st.seatedW = sw;
        if (sw < 1e-3) {
            return false;
        }

        double[] pelvis = GripIK.pos(model[chain[0]]);
        double[] chest = GripIK.pos(model[chain[2]]);
        double[] neck = GripIK.pos(model[chain[3]]);
        double[] rSh = GripIK.pos(model[rua]);
        double[] lSh = GripIK.pos(model[ua]);
        int lThigh = GripIK.index(sd, "Bip01_L_Thigh");
        int lCalf = GripIK.index(sd, "Bip01_L_Calf");
        int rThigh = GripIK.index(sd, "Bip01_R_Thigh");
        int rCalf = GripIK.index(sd, "Bip01_R_Calf");
        double[] fwdHint = (lThigh >= 0 && lCalf >= 0 && lCalf < model.length)
                ? GripIK.sub(GripIK.pos(model[lCalf]), GripIK.pos(model[lThigh])) : null;
        double[][] cf = charFrame(pelvis, neck, lSh, rSh, fwdHint);
        double[] left = cf[0], up = cf[1], fwd = cf[2];

        boolean isGround = safeIsSitOnGround(c);
        // Compute highest point of both thighs (and raised knees on ground sit) so weapons/mags/boxes clear legs
        double lapTop = GripIK.dot(pelvis, up) + 14.0 * CM;
        if (lThigh >= 0 && lCalf >= 0 && rThigh >= 0 && rCalf >= 0 && rCalf < model.length) {
            double thighR = c.isFemale() ? THIGH_CLEAR_RADIUS_F : THIGH_CLEAR_RADIUS_M;
            for (double tLeg : (isGround ? new double[] {0.45, 0.85} : new double[] {0.45})) {
                double[] lPt = GripIK.lerp(GripIK.pos(model[lThigh]), GripIK.pos(model[lCalf]), tLeg);
                double[] rPt = GripIK.lerp(GripIK.pos(model[rThigh]), GripIK.pos(model[rCalf]), tLeg);
                lapTop = Math.max(lapTop, Math.max(GripIK.dot(lPt, up), GripIK.dot(rPt, up)) + thighR);
            }
        }

        double rReach = (GripIK.dist(GripIK.pos(model[rfa]), rSh) + GripIK.dist(GripIK.pos(HR0), GripIK.pos(model[rfa]))) * 0.92;
        double lReach = (GripIK.dist(GripIK.pos(model[fa]), lSh) + GripIK.dist(GripIK.pos(HL), GripIK.pos(model[fa]))) * 0.92;

        double[] Pn;
        double[] rGoal;
        double[] lGoal = null;
        double[] rPole = GripIK.normalize(GripIK.add(GripIK.scale(up, -0.75), GripIK.scale(left, -0.65)));
        double[] lPole = GripIK.normalize(GripIK.add(GripIK.scale(up, -0.75), GripIK.scale(left, 0.65)));

        if (r.hg != null) {
            // Handgun: right hand holds pistol cleanly above right thigh, bore angled forward-left.
            // Handguns use rolled Prop1 convention (-wLeft, bore, -wTop).
            int sx = c.isFemale() ? 1 : 0;
            double[] bore = GripIK.normalize(GripIK.add(GripIK.add(GripIK.scale(fwd, 0.78), GripIK.scale(left, 0.58)),
                    GripIK.scale(up, -0.18)));
            double[] wTop = GripIK.normalize(GripIK.sub(up, GripIK.scale(bore, GripIK.dot(up, bore))));
            double[] wLeft = GripIK.normalize(GripIK.cross(bore, wTop));
            Pn = makeFrame(GripIK.scale(wLeft, -1), bore, GripIK.scale(wTop, -1), new double[3]);

            double[] baseOrigin = GripIK.add(pelvis, GripIK.add(
                    GripIK.scale(fwd, (isGround ? 23.0 : 25.0) * CM),
                    GripIK.scale(left, -10.5 * CM)));
            double curH = GripIK.dot(baseOrigin, up);
            double wantH = lapTop + 5.5 * CM;
            if (curH < wantH) {
                baseOrigin = GripIK.add(baseOrigin, GripIK.scale(up, wantH - curH));
            }
            GripIK.setPos(Pn, baseOrigin);

            double[] anchorR = GripIK.sub(GripIK.SUPINE_HG_POS[sx], new double[] {q[0], q[1], q[2]});
            if (GripIK.handgunGrip && r.hgShift != null) {
                anchorR = GripIK.add(anchorR, r.hgShift[1]);
            }
            rGoal = mulRotPos(Pn, GripIK.SUPINE_HG_ROT[sx], anchorR);
            clampPosToReach(rGoal, Pn, rSh, rReach);
        } else {
            // Long gun: relaxed diagonal across-the-lap two-handed hold clear of thighs, shins, chest, and chair back
            int sx = c.isFemale() ? 1 : 0;
            boolean isLmgSeat = r.obstacle != null || q[28] > 0.5;
            double magDrop = isLmgSeat ? 6.8 * CM : (r.mags != null ? 5.0 * CM : 3.5 * CM);
            double[] bore = GripIK.normalize(GripIK.add(GripIK.add(GripIK.scale(left, 0.76), GripIK.scale(fwd, 0.62)),
                    GripIK.scale(up, 0.15)));
            // Tilt receiver so bottom (-wTop, magazine/box) angles outward forward away from torso and thighs
            double[] upTilt = GripIK.normalize(GripIK.add(GripIK.scale(up, 0.90), GripIK.scale(fwd, -0.44)));
            double[] wTop = GripIK.normalize(GripIK.sub(upTilt, GripIK.scale(bore, GripIK.dot(upTilt, bore))));
            double[] wLeft = GripIK.normalize(GripIK.cross(bore, wTop));
            Pn = makeFrame(wLeft, bore, wTop, new double[3]);

            double fwdOff = (isGround ? 20.0 : 22.5) * CM + (isLmgSeat ? 1.5 * CM : 0);
            double[] baseOrigin = GripIK.add(pelvis, GripIK.add(
                    GripIK.scale(fwd, fwdOff),
                    GripIK.scale(left, (isLmgSeat ? -7.5 : -5.5) * CM)));
            if (isLmgSeat) {
                lPole = GripIK.normalize(GripIK.add(GripIK.add(GripIK.scale(up, -0.75), GripIK.scale(left, 0.62)),
                        GripIK.scale(fwd, 0.22)));
            }
            double curH = GripIK.dot(baseOrigin, up);
            double wantH = lapTop + magDrop;
            if (curH < wantH) {
                baseOrigin = GripIK.add(baseOrigin, GripIK.scale(up, wantH - curH));
            }
            // Keep below collarbone/chin (allow slightly higher clearance on ground sit above raised knee)
            double maxH = GripIK.dot(chest, up) + (isGround ? 8.0 : 4.0) * CM;
            double finalH = GripIK.dot(baseOrigin, up);
            if (finalH > maxH) {
                baseOrigin = GripIK.add(baseOrigin, GripIK.scale(up, maxH - finalH));
            }
            GripIK.setPos(Pn, baseOrigin);

            boolean rocket = r.source != null && r.source.len() == 0;
            double[] rAnchor = rocket ? GripIK.SUPINE_RSHG2_POS
                    : GripIK.sub(GripIK.SUPINE_RIFLE_POS[sx], new double[] {q[0], q[1], q[2]});
            rGoal = mulRotPos(Pn, GripIK.SUPINE_RIFLE_ROT[sx], rAnchor);
            clampPosToReach(rGoal, Pn, rSh, rReach);

            // Left hand onto weapon's exact support hold (skip on one-hand empty-params launcher)
            lGoal = rocket ? null : buildSupportHandTarget(r, q, Pn, HL, P0);
            if (lGoal != null) {
                // Slide support hand gently back along bore if too far for relaxed seated reach
                double dL = GripIK.dist(GripIK.pos(lGoal), lSh);
                if (dL > lReach) {
                    double slide = GripIK.slideBack(GripIK.pos(lGoal), lSh, lReach, bore);
                    if (slide > 0) {
                        GripIK.setPos(lGoal, GripIK.sub(GripIK.pos(lGoal), GripIK.scale(bore, slide)));
                    }
                }
            }
        }

        // Smooth blend with clip pose during sit entry/exit
        double e = smooth(sw);
        double[] pOut = P0.clone();
        GripIK.setPos(pOut, GripIK.lerp(GripIK.pos(P0), GripIK.pos(Pn), e));
        GripIK.setRotation(pOut, GripIK.slerp(GripIK.unitRotation(P0), GripIK.unitRotation(Pn), e), GripIK.columnScales(P0));

        double[] rGoalOut = HR0.clone();
        GripIK.setPos(rGoalOut, GripIK.lerp(GripIK.pos(HR0), GripIK.pos(rGoal), e));
        GripIK.setRotation(rGoalOut, GripIK.slerp(GripIK.unitRotation(HR0), GripIK.unitRotation(rGoal), e), GripIK.columnScales(HR0));

        double[] rUA = new double[16], rFA = new double[16], rH = new double[16];
        GripIK.solveArm(model[rua], model[rfa], HR0, rGoalOut, rUA, rFA, rH, rPole, e);
        ArmNatural.solved(c, 1, GripIK.armPole(model[rua], model[rfa], rGoalOut, rPole, e));

        double[] tmpL = new double[16];
        GripIK.mul(GripIK.inverse(model[rc]), rUA, tmpL);
        bt[rua].set(GripIK.write(tmpL, tmp));
        GripIK.mul(GripIK.inverse(rUA), rFA, tmpL);
        bt[rfa].set(GripIK.write(tmpL, tmp));
        GripIK.mul(GripIK.inverse(rFA), rH, tmpL);
        bt[rh].set(GripIK.write(tmpL, tmp));

        if (lGoal != null) {
            double[] lGoalOut = HL.clone();
            GripIK.setPos(lGoalOut, GripIK.lerp(GripIK.pos(HL), GripIK.pos(lGoal), e));
            GripIK.setRotation(lGoalOut, GripIK.slerp(GripIK.unitRotation(HL), GripIK.unitRotation(lGoal), e), GripIK.columnScales(HL));
            double[] lUA = new double[16], lFA = new double[16], lH = new double[16];
            GripIK.solveArm(model[ua], model[fa], HL, lGoalOut, lUA, lFA, lH, lPole, e);
            double[] lPoleUsed = GripIK.armPole(model[ua], model[fa], lGoalOut, lPole, e);
            ArmNatural.solved(c, 0, lPoleUsed);
            GripIK.limitWrist(lFA, lH);
            GripIK.mul(GripIK.inverse(model[lc]), lUA, tmpL);
            bt[ua].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(lUA), lFA, tmpL);
            bt[fa].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(lFA), lH, tmpL);
            bt[lh].set(GripIK.write(tmpL, tmp));

            if (GripIK.fingerFit && (q[63] > 0.5 || r.hold != null || r.wrap != null)) {
                GripIK.fitFingers(sd, bt, lh, c.isFemale(), e, tmp, r, lH, pOut, t0);
            }
        } else if (GripIK.fingerFit && r.hg != null) {
            r.hgW[0] = 0;
            r.hgW[1] = e;
            GripIK.handgunFingers(sd, bt, -1, rh, r.hg, r.hgW, tmp);
        }

        GripIK.mul(GripIK.inverse(model[GripIK.parent(sd, prop)]), pOut, tmpL);
        bt[prop].set(GripIK.write(tmpL, tmp));
        if (ap != null) {
            GripIK.handPost.put(ap, new double[][] {{rh, prop}, rH.clone(), pOut.clone()});
            GripIK.expected.remove(ap);
        }
        r.turnW = 0;
        r.turnHold = null;
        r.held = null;
        seatedFrames++;
        return true;
    }

    // ------------------------------------------------------------------ 8. Aimed & Unaimed Two-Handed Buttstock Strike / Shove

    /** Detect active shove or buttstroke state/track. */
    static double[] shoveTrackPhaseWeight(IsoGameCharacter c, AnimationPlayer ap) {
        if (c == null) {
            return null;
        }
        double bestW = 0;
        double bestPhase = 0;
        java.util.List<AnimationTrack> tracks = safeTracks(ap);
        if (tracks != null) {
            for (AnimationTrack tr : tracks) {
                if (tr == null || tr.getClip() == null || tr.getBlendWeight() <= 0.005) {
                    continue;
                }
                String name = tr.getClip().name;
                if (name != null && (name.contains("Shove") || name.contains("RifleButt")
                        || name.contains("Buttstroke") || name.contains("GSA_Rifle") || name.contains("GSA_Pistol"))) {
                    if (tr.getBlendWeight() > bestW) {
                        bestW = tr.getBlendWeight();
                        float dur = tr.getDuration();
                        bestPhase = dur > 1e-4f ? Math.max(0, Math.min(1, tr.getCurrentTimeValue() / dur)) : 0.30;
                    }
                }
            }
        }
        if (bestW > 0.005) {
            return new double[] {bestPhase, bestW};
        }
        if (safeIsDoShove(c) || safeVarBool(c, "ShoveAnim")) {
            return new double[] {0.30, 1.0};
        }
        return null;
    }

    /**
     * Horizontal upright character facing frame {left, up, fwd} immune to spine pitch lean and torso twist:
     * anchors horizontal left from the hips (fallback shoulders) with true vertical up = (0, 1, 0).
     */
    static double[][] facingFrame(double[][] model, SkinningData sd, double[] lSh, double[] rSh) {
        double[] up = {0, 1, 0};
        double[] rawLeft = null;
        if (sd != null && model != null) {
            int lTh = GripIK.index(sd, "Bip01_L_Thigh");
            int rTh = GripIK.index(sd, "Bip01_R_Thigh");
            if (lTh >= 0 && rTh >= 0 && lTh < model.length && rTh < model.length) {
                rawLeft = GripIK.sub(GripIK.pos(model[lTh]), GripIK.pos(model[rTh]));
            }
        }
        if (rawLeft == null || Math.hypot(rawLeft[0], rawLeft[2]) < 1e-4) {
            rawLeft = GripIK.sub(lSh, rSh);
        }
        double[] hLeft = {rawLeft[0], 0, rawLeft[2]};
        hLeft = GripIK.norm(hLeft) > 1e-5 ? GripIK.normalize(hLeft) : new double[] {1, 0, 0};
        double[] fwd = GripIK.normalize(GripIK.cross(up, hLeft));
        double[] left = GripIK.normalize(GripIK.cross(fwd, up));
        return new double[][] {left, up, fwd};
    }

    /** Piece-wise smooth keyframe interpolation across normalized strike phase u in [0, 1]. */
    static double evalKeyCurve(double u, double[] ts, double[] vs) {
        if (u <= ts[0]) {
            return vs[0];
        }
        for (int i = 1; i < ts.length; i++) {
            if (u <= ts[i]) {
                double span = Math.max(1e-6, ts[i] - ts[i - 1]);
                double f = smooth((u - ts[i - 1]) / span);
                return vs[i - 1] + (vs[i] - vs[i - 1]) * f;
            }
        }
        return vs[vs.length - 1];
    }

    /**
     * Execute a physically grounded two-handed buttstock strike for all long guns (both aimed and unaimed)
     * and a crisp close-quarters pistol-whip for handguns:
     *   - Windup (0.00..0.14): coils buttstock back-right as torso loads;
     *   - Strike (0.14..0.32): explosive forward-left swing driving the buttstock straight into target
     *     while keeping both hands locked on pistol grip and forend with zero upside-down flip or shoulder collapse;
     *   - Follow-through (0.32..0.54) and smooth return (0.54..0.94) seamlessly back into ready/aim pose.
     */
    static boolean solveShove(IsoGameCharacter c, AnimationPlayer ap, SkinningData sd,
            AnimatorsBoneTransform[] bt, Matrix4f tmp, GripIK.Request r, double[] q,
            double[][] model, int[] chain, int lc, int ua, int fa, int lh,
            int rc, int rua, int rfa, int rh, int prop, double[] P0, double[] HR0, double[] HL,
            long t0) {
        if (!enabled || !shoveHold || c == null) {
            return false;
        }
        double[] pw = shoveTrackPhaseWeight(c, ap);
        CharState st = state(c);
        double dt = st.shoveAt == 0 ? (st.frameDt > 0 ? st.frameDt : 1.0 / 60.0) : stepDt(st, st.shoveAt, t0);
        if (dt < 0) {
            dt = 1.0 / 60.0;
        }
        st.shoveAt = t0;
        double phase;
        double goalW;
        if (pw != null) {
            phase = pw[0];
            goalW = Math.max(0.0, Math.min(1.0, pw[1]));
            st.shovePhase = phase;
        } else {
            phase = st.shovePhase;
            goalW = 0.0;
        }
        double sw = smoothStep(st.shoveW, goalW, dt, 0.035, 0.095);
        if (sw < 1e-3) {
            st.shoveW = 0;
            return false;
        }
        st.shoveW = sw;
        if (chain == null || chain.length < 4 || chain[0] < 0 || chain[2] < 0 || chain[3] < 0) {
            return false;
        }

        double u = Math.max(0.0, Math.min(1.0, phase));
        double e = smooth(sw);

        double[] chest = GripIK.pos(model[chain[2]]);
        double[] lSh = GripIK.pos(model[ua]);
        double[] rSh = GripIK.pos(model[rua]);
        double[][] ff = facingFrame(model, sd, lSh, rSh);
        double[] left = ff[0], up = ff[1], fwd = ff[2];

        double rReach = (GripIK.dist(GripIK.pos(model[rfa]), rSh) + GripIK.dist(GripIK.pos(HR0), GripIK.pos(model[rfa]))) * 0.94;
        double lReach = (GripIK.dist(GripIK.pos(model[fa]), lSh) + GripIK.dist(GripIK.pos(HL), GripIK.pos(model[fa]))) * 0.94;
        double[] rPole = GripIK.normalize(GripIK.add(GripIK.scale(up, -0.72), GripIK.scale(left, -0.68)));
        double[] lPole = GripIK.normalize(GripIK.add(
                GripIK.add(GripIK.scale(up, -0.70), GripIK.scale(left, 0.66)),
                GripIK.scale(fwd, -0.24)));
        double[] tmpL = new double[16];

        int sx = c.isFemale() ? 1 : 0;
        if (r.hg != null) {
            // Crisp diagonal pistol-whip / close-quarters frame strike with right hand locked on pistol grip
            // and left hand tucked in a tight defensive chest guard (no detached waving palm).
            double[] hgT = {0.00, 0.14, 0.30, 0.48, 0.88, 1.00};
            double hgYaw = Math.toRadians(evalKeyCurve(u, hgT, new double[] {0.0, -24.0, 52.0, 58.0, 4.0, 0.0}));
            double hgPitch = Math.toRadians(evalKeyCurve(u, hgT, new double[] {0.0, 26.0, -18.0, -22.0, 0.0, 0.0}));
            double hgFwd = evalKeyCurve(u, hgT, new double[] {22.0, 14.0, 34.0, 29.0, 23.0, 22.0}) * CM;
            double hgLeft = evalKeyCurve(u, hgT, new double[] {-8.0, -18.5, 4.0, 8.0, -7.5, -8.0}) * CM;
            double hgUp = evalKeyCurve(u, hgT, new double[] {5.0, 12.0, 4.5, -1.0, 4.5, 5.0}) * CM;

            double[] hDir = GripIK.add(GripIK.scale(fwd, Math.cos(hgYaw)), GripIK.scale(left, Math.sin(hgYaw)));
            double[] bore = GripIK.normalize(GripIK.add(GripIK.scale(hDir, Math.cos(hgPitch)), GripIK.scale(up, Math.sin(hgPitch))));
            double[] wTop = GripIK.normalize(GripIK.sub(up, GripIK.scale(bore, GripIK.dot(up, bore))));
            double[] wLeft = GripIK.normalize(GripIK.cross(bore, wTop));
            double[] Pn = makeFrame(GripIK.scale(wLeft, -1), bore, GripIK.scale(wTop, -1), GripIK.add(chest, GripIK.add(
                    GripIK.add(GripIK.scale(fwd, hgFwd), GripIK.scale(left, hgLeft)),
                    GripIK.scale(up, hgUp))));

            double[] anchorR = GripIK.sub(GripIK.SUPINE_HG_POS[sx], new double[] {q[0], q[1], q[2]});
            if (GripIK.handgunGrip && r.hgShift != null) {
                anchorR = GripIK.add(anchorR, r.hgShift[1]);
            }
            double[] rGoal = mulRotPos(Pn, GripIK.SUPINE_HG_ROT[sx], anchorR);
            clampPosToReach(rGoal, Pn, rSh, rReach);

            // Left hand stays tight in a braced close-quarters defensive guard at sternum-left
            double guardPull = evalKeyCurve(u, hgT, new double[] {0.0, 0.6, 1.0, 0.8, 0.1, 0.0});
            double[] lPos = GripIK.add(chest, GripIK.add(
                    GripIK.add(GripIK.scale(fwd, (18.0 - 3.0 * guardPull) * CM), GripIK.scale(left, (8.0 + 4.5 * guardPull) * CM)),
                    GripIK.scale(up, (2.0 - 3.5 * guardPull) * CM)));
            double dL = GripIK.dist(lPos, lSh);
            if (dL > lReach && dL > 1e-6) {
                lPos = GripIK.add(lSh, GripIK.scale(GripIK.sub(lPos, lSh), lReach / dL));
            }
            double[] lGoal = HL.clone();
            GripIK.setPos(lGoal, lPos);

            double[] pOut = blendPose(P0, Pn, e);
            double[] rGoalOut = blendPose(HR0, rGoal, e);
            double[] lGoalOut = blendPose(HL, lGoal, e);

            double[] rUA = new double[16], rFA = new double[16], rH = new double[16];
            GripIK.solveArm(model[rua], model[rfa], HR0, rGoalOut, rUA, rFA, rH, rPole, e);
            ArmNatural.solved(c, 1, GripIK.armPole(model[rua], model[rfa], rGoalOut, rPole, e));

            double[] lUA = new double[16], lFA = new double[16], lH = new double[16];
            GripIK.solveArm(model[ua], model[fa], HL, lGoalOut, lUA, lFA, lH, lPole, e);
            ArmNatural.solved(c, 0, GripIK.armPole(model[ua], model[fa], lGoalOut, lPole, e));
            GripIK.limitWrist(lFA, lH);

            GripIK.mul(GripIK.inverse(model[rc]), rUA, tmpL); bt[rua].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(rUA), rFA, tmpL); bt[rfa].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(rFA), rH, tmpL); bt[rh].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(model[lc]), lUA, tmpL); bt[ua].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(lUA), lFA, tmpL); bt[fa].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(lFA), lH, tmpL); bt[lh].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(model[GripIK.parent(sd, prop)]), pOut, tmpL); bt[prop].set(GripIK.write(tmpL, tmp));
            if (GripIK.fingerFit) {
                r.hgW[0] = 0;
                r.hgW[1] = e;
                GripIK.handgunFingers(sd, bt, -1, rh, r.hg, r.hgW, tmp);
            }
            if (ap != null) {
                GripIK.handPost.put(ap, new double[][] {{rh, prop}, rH.clone(), pOut.clone()});
                GripIK.expected.remove(ap);
            }
            shoveFrames++;
            return true;
        }

        // Long gun two-handed buttstock strike synchronized with Bob_AttackRifleButt01_Hit:
        // Windup (0..0.12) coils stock back-right; fast drive (0.12..0.27) whips bore back-left
        // (psi = +152 deg, +144 deg on heavy LMGs) and holds peak forward buttstock impact through
        // follow-through (0.27..0.48) before returning smoothly to stance while keeping both hands locked.
        boolean isHeavy = r.obstacle != null || q[28] > 0.5;
        double[] kt = {0.00, 0.12, 0.27, 0.48, 0.78, 1.00};
        double psiPeak = isHeavy ? 144.0 : 152.0;
        double psiFollow = isHeavy ? 146.0 : 154.0;
        double psi = Math.toRadians(evalKeyCurve(u, kt, new double[] {12.0, 42.0, psiPeak, psiFollow, 20.0, 12.0}));
        double theta = Math.toRadians(evalKeyCurve(u, kt, new double[] {-2.0, 16.0, -10.0, -12.0, 2.0, -2.0}));
        double roll = Math.toRadians(evalKeyCurve(u, kt, new double[] {6.0, 22.0, 46.0, 50.0, 12.0, 6.0}));

        double fwdCm = evalKeyCurve(u, kt, new double[] {21.0, 15.0, isHeavy ? 34.5 : 38.5, isHeavy ? 30.0 : 34.0, 22.5, 21.0});
        double leftCm = evalKeyCurve(u, kt, new double[] {-7.5, -14.5, 5.5, 7.5, -5.0, -7.5});
        double upCm = evalKeyCurve(u, kt, new double[] {4.5, 2.5, isHeavy ? 7.5 : 9.0, 4.0, 4.5, 4.5});

        double[] boreH = GripIK.add(GripIK.scale(fwd, Math.cos(psi)), GripIK.scale(left, Math.sin(psi)));
        double[] bore = GripIK.normalize(GripIK.add(GripIK.scale(boreH, Math.cos(theta)), GripIK.scale(up, Math.sin(theta))));
        double[] wTop0 = GripIK.normalize(GripIK.sub(up, GripIK.scale(bore, GripIK.dot(up, bore))));
        double[] wLeft0 = GripIK.normalize(GripIK.cross(bore, wTop0));
        // Tilt top (+wTop) slightly inward toward +wLeft0 so underside (-wTop, magazine/belt box) faces outward clear of chest
        double[] wTop = GripIK.normalize(GripIK.add(GripIK.scale(wTop0, Math.cos(roll)), GripIK.scale(wLeft0, Math.sin(roll))));
        double[] wLeft = GripIK.normalize(GripIK.cross(bore, wTop));

        double[] weapPos = GripIK.add(chest, GripIK.add(
                GripIK.add(GripIK.scale(fwd, fwdCm * CM), GripIK.scale(left, leftCm * CM)),
                GripIK.scale(up, upCm * CM)));
        double[] Pn = makeFrame(wLeft, bore, wTop, weapPos);

        boolean rocket = r.source != null && r.source.len() == 0;
        double[] rAnchor = rocket ? GripIK.SUPINE_RSHG2_POS
                : GripIK.sub(GripIK.SUPINE_RIFLE_POS[sx], new double[] {q[0], q[1], q[2]});
        double[] rGoal = mulRotPos(Pn, GripIK.SUPINE_RIFLE_ROT[sx], rAnchor);
        clampPosToReach(rGoal, Pn, rSh, rReach);

        double[] lGoal = rocket ? null : buildSupportHandTarget(r, q, Pn, HL, P0);
        if (lGoal != null) {
            double dL = GripIK.dist(GripIK.pos(lGoal), lSh);
            if (dL > lReach) {
                // Pull coupled weapon + both hands gently toward left shoulder so neither arm detaches or pinches
                double[] toL = GripIK.normalize(GripIK.sub(lSh, GripIK.pos(lGoal)));
                double[] pull = GripIK.scale(toL, Math.min(dL - lReach, 10.0 * CM));
                GripIK.setPos(Pn, GripIK.add(GripIK.pos(Pn), pull));
                GripIK.setPos(rGoal, GripIK.add(GripIK.pos(rGoal), pull));
                GripIK.setPos(lGoal, GripIK.add(GripIK.pos(lGoal), pull));
                clampPosToReach(rGoal, Pn, rSh, rReach);
                double dL2 = GripIK.dist(GripIK.pos(lGoal), lSh);
                if (dL2 > lReach) {
                    double slide = GripIK.slideBack(GripIK.pos(lGoal), lSh, lReach, bore);
                    if (slide > 0) {
                        GripIK.setPos(lGoal, GripIK.sub(GripIK.pos(lGoal), GripIK.scale(bore, slide)));
                    }
                }
            }
        }

        double[] pOut = blendPose(P0, Pn, e);
        double[] rGoalOut = blendPose(HR0, rGoal, e);

        double[] rUA = new double[16], rFA = new double[16], rH = new double[16];
        GripIK.solveArm(model[rua], model[rfa], HR0, rGoalOut, rUA, rFA, rH, rPole, e);
        ArmNatural.solved(c, 1, GripIK.armPole(model[rua], model[rfa], rGoalOut, rPole, e));

        GripIK.mul(GripIK.inverse(model[rc]), rUA, tmpL); bt[rua].set(GripIK.write(tmpL, tmp));
        GripIK.mul(GripIK.inverse(rUA), rFA, tmpL); bt[rfa].set(GripIK.write(tmpL, tmp));
        GripIK.mul(GripIK.inverse(rFA), rH, tmpL); bt[rh].set(GripIK.write(tmpL, tmp));

        if (lGoal != null) {
            double[] lGoalOut = blendPose(HL, lGoal, e);
            double[] lUA = new double[16], lFA = new double[16], lH = new double[16];
            GripIK.solveArm(model[ua], model[fa], HL, lGoalOut, lUA, lFA, lH, lPole, e);
            double[] lPoleUsed = GripIK.armPole(model[ua], model[fa], lGoalOut, lPole, e);
            if (!isHeavy) {
                relieveWristFlexion(c, r, sd, ArmNatural.bindOf(sd, ua, fa, lh), model, chain, pOut, lUA, lFA, lH, lPoleUsed, up, 2.0 * CM, e, 0.0, t0, true);
            }
            ArmNatural.solved(c, 0, lPoleUsed);
            GripIK.limitWrist(lFA, lH);

            GripIK.mul(GripIK.inverse(model[lc]), lUA, tmpL); bt[ua].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(lUA), lFA, tmpL); bt[fa].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(lFA), lH, tmpL); bt[lh].set(GripIK.write(tmpL, tmp));
            if (GripIK.fingerFit && (q[63] > 0.5 || r.hold != null || r.wrap != null)) {
                int tombPrev = TombHandFit.enterBody(c, ap, sd);
                try {
                    GripIK.fitFingers(sd, bt, lh, c.isFemale(), e, tmp, r, lH, pOut, t0);
                } finally {
                    TombHandFit.exitBody(tombPrev);
                }
            }
        }

        GripIK.mul(GripIK.inverse(model[GripIK.parent(sd, prop)]), pOut, tmpL);
        bt[prop].set(GripIK.write(tmpL, tmp));
        if (ap != null) {
            GripIK.handPost.put(ap, new double[][] {{rh, prop}, rH.clone(), pOut.clone()});
            GripIK.expected.remove(ap);
        }
        r.turnW = 0;
        r.turnHold = null;
        shoveFrames++;
        return true;
    }

    // ------------------------------------------------------------------ 9. Turn-In-Place Upper-Body Guard

    /** True whenever any vanilla turning track (90/180/TurnAround) has active blend weight. */
    static boolean hasTurnTrack(AnimationPlayer ap) {
        java.util.List<AnimationTrack> tracks = safeTracks(ap);
        if (tracks == null) {
            return false;
        }
        for (AnimationTrack tr : tracks) {
            if (tr == null || tr.getClip() == null || tr.getBlendWeight() <= 0.002) {
                continue;
            }
            String name = tr.getClip().name;
            if (name != null && (name.contains("Turn90") || name.contains("Turn180") || name.contains("TurnAround"))) {
                return true;
            }
        }
        return false;
    }

    /**
     * Hold both arms and the weapon rock-steady in the character's chest frame across 90/180 turns,
     * engaging immediately on frame 1 of any turn track (including sub-state aim turns and idle patrol
     * turns) and blending out smoothly once the turn track finishes. Prevents 1-hand aim drops and
     * vertical sky-teleports.
     */
    static boolean applyTurnHold(IsoGameCharacter c, AnimationPlayer ap, SkinningData sd,
            AnimatorsBoneTransform[] bt, Matrix4f tmp, GripIK.Request r,
            double[][] model, int chestBone, int[] ids, double[][] now,
            double[][] outPost, long t0) {
        if (!enabled || !turnGuard || c == null || chestBone < 0 || chestBone >= model.length) {
            return false;
        }
        boolean trackTurn = hasTurnTrack(ap);
        boolean stateTurn = c.isTurning90() || c.isTurningAround()
                || safeVarBool(c, "isTurning90") || safeVarBool(c, "isTurningAround")
                || "turning".equals(c.getCurrentActionContextStateName());
        boolean turning = trackTurn || stateTurn;
        CharState st = state(c);
        Object curItem = safePrimaryHandItem(c);
        boolean curAiming = safeIsAiming(c);
        String curMode = safeVarStr(c, "TWCarryMode");
        boolean modeChanged = !turning && (st.cleanTurnMode == null ? curMode != null : !st.cleanTurnMode.equals(curMode));
        // Remote grip transfer treats an unknown timed action as active to let the support hand move.
        // A turn needs the last clean carry pose until an actual replicated action takes ownership.
        boolean acting = r != null && r.acting && (!(c instanceof zombie.characters.IsoPlayer player)
                || player.isLocalPlayer() || FpAimRing.observedWeaponAction(player));
        if (st.cleanTurnItem != curItem || st.cleanTurnAiming != curAiming || modeChanged || acting) {
            st.cleanTurnItem = curItem;
            st.cleanTurnAiming = curAiming;
            st.cleanTurnMode = curMode;
            st.cleanTurnHold = null;
            st.cleanTurnW = 0;
        }
        if (acting && c instanceof zombie.characters.IsoPlayer player && !player.isLocalPlayer()) {
            st.cleanTurnAt = t0;
            r.turnW = 0;
            return false;
        }
        double dt = dtOf(st.cleanTurnAt, t0);
        st.cleanTurnAt = t0;

        // Build a level yaw-aligned chest anchor so bogus pitch/roll from vanilla turn clips
        // never tilts or launches the held weapon skyward.
        double[] chestAnchor = levelChestFrame(model[chestBone]);

        if (!turning) {
            if (st.cleanTurnW > 0) {
                double step = dt >= 0 ? dt : GripIK.ARM_DT_MAX;
                st.cleanTurnW = Math.max(0.0, st.cleanTurnW - step / TURN_OUT_SMOOTH_S);
            }
            if (st.cleanTurnW <= 1e-4) {
                st.cleanTurnW = 0;
                st.cleanTurnMode = curMode;
                double[] toChest = GripIK.inverse(chestAnchor);
                double[][] hold = new double[ids.length][];
                for (int k = 0; k < ids.length; k++) {
                    hold[k] = GripIK.mulNew(toChest, now[k]);
                }
                st.cleanTurnHold = hold;
                r.turnW = 0;
                return false;
            }
        } else {
            // Engage immediately at full weight on frame 1 so vanilla turn tracks cannot leak through
            st.cleanTurnW = 1.0;
        }

        if (st.cleanTurnHold == null || st.cleanTurnW <= 1e-4) {
            return false;
        }
        double e = smooth(st.cleanTurnW);
        double[][] out = new double[ids.length][];
        for (int k = 0; k < ids.length; k++) {
            double[] kept = GripIK.mulNew(chestAnchor, st.cleanTurnHold[k]);
            out[k] = now[k].clone();
            GripIK.setPos(out[k], GripIK.lerp(GripIK.pos(now[k]), GripIK.pos(kept), e));
            GripIK.setRotation(out[k], GripIK.slerp(GripIK.unitRotation(now[k]), GripIK.unitRotation(kept), e),
                    GripIK.columnScales(now[k]));
        }
        double[] tmpL = new double[16];
        double[][] parents = {
            model[GripIK.parent(sd, ids[0])], out[0], out[1], out[2],
            model[GripIK.parent(sd, ids[4])], out[4], out[5], out[6],
            model[GripIK.parent(sd, ids[8])]
        };
        for (int k = 0; k < ids.length; k++) {
            GripIK.mul(GripIK.inverse(parents[k]), out[k], tmpL);
            bt[ids[k]].set(GripIK.write(tmpL, tmp));
        }
        outPost[0] = out[7];
        outPost[1] = out[8];
        r.turnW = st.cleanTurnW;
        GripIK.turnHolds++;
        turnGuards++;
        return true;
    }

    /** Extract a right-handed horizontal-yaw + position anchor from Bip01_Spine1 (det = +1). */
    static double[] levelChestFrame(double[] chest) {
        double[] up = {0, 1, 0};
        // Bip01_Spine1 local Y points left (+left in PZ model space)
        double[] left = {chest[1], 0, chest[9]};
        if (GripIK.norm(left) < 1e-5) {
            left = new double[] {1, 0, 0};
        } else {
            left = GripIK.normalize(left);
        }
        // Right-handed SO(3): cross(up, left) = (0,0,-1) = +fwd; right = -left = (-1,0,0) -> det([right, up, fwd]) = +1
        double[] fwd = GripIK.normalize(GripIK.cross(up, left));
        double[] right = GripIK.scale(left, -1);
        return makeFrame(right, up, fwd, GripIK.pos(chest));
    }

    // ------------------------------------------------------------------ 10. Isometric Third-Person Firing Recoil

    /**
     * Neutralize excessive baked weapon kick from isometric attack clips by holding the weapon
     * and shooting hand at the character's own calm aim pose in level chest space while an attack
     * track is active. Authentic firing recoil is then applied cleanly by isoRecoilDelta().
     */
    static double[][] stabilizeIsoAttackPose(AnimationPlayer ap, IsoGameCharacter c, GripIK.Request r,
            double[][] model, SkinningData sd, double[] P, double[] HR, long t0) {
        if (!enabled || !isoRecoil || c == null || r == null || model == null || sd == null
                || ViewpointBridge.state() != 0) {
            return null;
        }
        int spine1 = GripIK.index(sd, "Bip01_Spine1");
        if (spine1 < 0 || spine1 >= model.length) {
            return null;
        }
        CharState st = state(c);
        Object item = safePrimaryHandItem(c);
        boolean crouch = safeIsSneaking(c);
        boolean turning = hasTurnTrack(ap) || safeIsTurning(c);
        boolean acting = r.acting || GripIK.mags.get(c) != null || isSprintingOrStop(c, ap);
        if (st.isoAimItem != item || st.isoAimCrouch != crouch || acting || turning) {
            st.isoAimItem = item;
            st.isoAimCrouch = crouch;
            st.isoAimP = null;
            st.isoAimHR = null;
            return null;
        }

        double attackW = isoAttackTrackWeight(ap);
        double[] chest = levelChestFrame(model[spine1]);
        float vertDeg = safeVarFloat(c, "verticalAimAngle");
        boolean aiming = safeIsAiming(c);

        if (attackW < 0.005) {
            if (aiming && isoAimTrackWeight(ap) >= 0.35) {
                double[] invChest = GripIK.inverse(chest);
                st.isoAimP = GripIK.mulNew(invChest, P);
                st.isoAimHR = GripIK.mulNew(invChest, HR);
                st.isoAimVertDeg = vertDeg;
                st.isoAimAt = t0;
            } else if (!aiming) {
                st.isoAimP = null;
                st.isoAimHR = null;
            }
            return null;
        }

        if (st.isoAimP == null || st.isoAimHR == null) {
            return null;
        }
        if (st.isoAimAt != 0 && t0 > st.isoAimAt && t0 - st.isoAimAt > 12_000_000_000L) {
            st.isoAimP = null;
            st.isoAimHR = null;
            return null;
        }
        // Hold full aim stabilization while actively aiming so frame-1 attack blends leak zero baked kick;
        // smoothly fade only if the player releases aim mid-attack.
        double w = aiming ? 1.0 : smooth(Math.min(1.0, attackW / ISO_AIM_ATTACK_EXIT_BLEND));
        double vertDiff = Math.abs(vertDeg - st.isoAimVertDeg);
        if (vertDiff > 6.0) {
            w *= 1.0 - smooth((vertDiff - 6.0) / 6.0);
        }
        if (w <= 1e-4) {
            return null;
        }
        st.isoAimAt = t0;
        double[] targetP = GripIK.mulNew(chest, st.isoAimP);
        double[] targetHR = GripIK.mulNew(chest, st.isoAimHR);
        return new double[][] {blendPose(P, targetP, w), blendPose(HR, targetHR, w)};
    }

    /** Total blend weight of active isometric ranged-attack clips (excluding melee, shove, rack, reload, and held clips). */
    static double isoAttackTrackWeight(AnimationPlayer ap) {
        List<AnimationTrack> tracks = safeTracks(ap);
        if (tracks == null) {
            return 0.0;
        }
        double sum = 0.0;
        for (AnimationTrack tr : tracks) {
            if (tr == null || tr.getClip() == null) {
                continue;
            }
            double w = tr.getBlendWeight();
            if (w <= 0.005) {
                continue;
            }
            String name = tr.getClip().name;
            if (name == null || !name.contains("Attack")) {
                continue;
            }
            if (name.contains("Butt") || name.contains("Shove") || name.contains("Melee")
                    || name.contains("Reload") || name.contains("Rack") || name.contains("Pump")
                    || name.contains("Unload") || name.contains("Empty") || name.contains("TWTp_")
                    || name.contains("Bolt") || name.contains("Cycle")) {
                continue;
            }
            sum += w;
        }
        return Math.min(1.0, sum);
    }

    /** Total blend weight of active calm aim tracks (excluding attack, action, and turn tracks). */
    static double isoAimTrackWeight(AnimationPlayer ap) {
        List<AnimationTrack> tracks = safeTracks(ap);
        if (tracks == null) {
            return 1.0;
        }
        double sum = 0.0;
        for (AnimationTrack tr : tracks) {
            if (tr == null || tr.getClip() == null) {
                continue;
            }
            double w = tr.getBlendWeight();
            if (w <= 0.005) {
                continue;
            }
            String name = tr.getClip().name;
            if (name != null && name.contains("Aim")
                    && !name.contains("Attack") && !name.contains("Reload")
                    && !name.contains("Rack") && !name.contains("Turn")) {
                sum += w;
            }
        }
        return Math.min(1.0, sum);
    }

    /**
     * Isometric third-person firing recoil matching Viewpoint third-person realism:
     *   - Primary path: exact TarkovRecoil core channels in Prop1 space (same model as FpRecoil.thirdPerson),
     *     with butt-pocket anchoring retaining a subtle shoulder cushion for shouldered long guns
     *     and full hand translation for handguns;
     *   - Fallback path (non-catalog weapons or missing recoil data): restrained spring-damper;
     *   - Subtle coupled right-clavicle shoulder cushion via isoShoulderRecoil().
     */
    static double[] isoRecoilDelta(AnimationPlayer ap, IsoGameCharacter c, GripIK.Request r, double[] q,
            double[] P, double[] HR, long t0) {
        if (!enabled || !isoRecoil || c == null || ViewpointBridge.state() != 0) {
            return null;
        }
        CharState st = state(c);
        Object item = safePrimaryHandItem(c);
        checkAndInjectIsoShot(ap, c, r, item, t0);

        st.isoAiming = safeIsAiming(c);
        st.isoPose = safeIsProne(c) ? 0 : (safeIsSneaking(c) ? 1 : 2);
        double dt = dtOf(st.recoilAt, t0);
        st.recoilAt = t0;
        if (dt > 0) {
            stepOscillator(st, dt);
        }

        if (st.isoCore != null && st.isoGeom != null) {
            double[] propDelta = isoPropRecoilDelta(st);
            if (propDelta == null) {
                return null;
            }
            double ang = rotAngle(GripIK.unitRotation(propDelta));
            double shift = Math.sqrt(sq(propDelta[3]) + sq(propDelta[7]) + sq(propDelta[11]));
            if (ang < 1e-4 && shift < 1e-5) {
                return null;
            }
            double[] worldKick = GripIK.mulNew(GripIK.mulNew(P, propDelta), GripIK.inverse(P));
            boolean isHg = r != null && r.hg != null;
            if (!isHg && q != null && q.length > 21 && q[18] > 0.5) {
                double[] buttBefore = GripIK.point(P, q[19], q[20], q[21]);
                double[] pKicked = GripIK.mulNew(worldKick, P);
                double[] buttAfter = GripIK.point(pKicked, q[19], q[20], q[21]);
                double[] boreAfter = GripIK.normalize(new double[] {pKicked[1], pKicked[5], pKicked[9]});
                double buttBack = GripIK.dot(GripIK.sub(buttBefore, buttAfter), boreAfter);
                if (buttBack > 0) {
                    double cushion = Math.min(ISO_SHOULDER_BACK_MAX, buttBack * ISO_SHOULDER_BACK_RATIO);
                    double cancel = buttBack - cushion;
                    worldKick[3] += boreAfter[0] * cancel;
                    worldKick[7] += boreAfter[1] * cancel;
                    worldKick[11] += boreAfter[2] * cancel;
                    st.back = cushion;
                } else {
                    st.back = 0;
                }
            } else {
                st.back = Math.max(0.0, -propDelta[7]);
            }
            isoRecoilFrames++;
            maxIsoPitchDeg = Math.max(maxIsoPitchDeg, Math.toDegrees(ang));
            return worldKick;
        }

        double totalPitch = effectiveIsoPitch(st);
        if (Math.abs(totalPitch) < 1e-4 && Math.abs(st.back) < 1e-5
                && Math.abs(st.yaw) < 1e-4 && Math.abs(st.roll) < 1e-4) {
            return null;
        }

        // Restrained fallback rigid recoil delta pivoted at buttstock (long guns) or wrist heel (handguns)
        double[] bore = GripIK.normalize(new double[] {P[1], P[5], P[9]});
        double[] up = {0, 1, 0};
        double[] pitchAxis = GripIK.cross(bore, up);
        if (GripIK.norm(pitchAxis) < 1e-6) {
            pitchAxis = new double[] {1, 0, 0};
        } else {
            pitchAxis = GripIK.normalize(pitchAxis);
        }
        boolean isHg = r != null && r.hg != null;
        double[] pivot = (!isHg && q != null && q.length > 21 && q[18] > 0.5)
                ? GripIK.point(P, q[19], q[20], q[21])
                : GripIK.sub(GripIK.pos(HR), GripIK.scale(bore, 3.0 * CM));

        double[] dPitch = GripIK.rigid(pitchAxis, totalPitch, pivot);
        double[] dYaw = GripIK.rigid(up, st.yaw, pivot);
        double[] dRoll = GripIK.rigid(bore, st.roll, pivot);
        double[] delta = GripIK.mulNew(dPitch, GripIK.mulNew(dYaw, dRoll));
        delta[3] -= bore[0] * st.back;
        delta[7] -= bore[1] * st.back;
        delta[11] -= bore[2] * st.back;

        isoRecoilFrames++;
        maxIsoPitchDeg = Math.max(maxIsoPitchDeg, Math.toDegrees(Math.abs(totalPitch)));
        return delta;
    }

    /** Own Prop1-space recoil transform matching FpRecoil.Track.recoilDelta(s). */
    static double[] isoPropRecoilDelta(CharState st) {
        if (st == null || st.isoCore == null || st.isoGeom == null || st.isoRootFromProp1 == null) {
            return null;
        }
        double alpha = Math.max(0.0, Math.min(1.0, st.isoAccum / TarkovRecoil.TICK_SECONDS));
        double[] pos = mix3(st.isoPrevPos, st.isoCurPos, alpha);
        double[] rot = mix3(st.isoPrevRot, st.isoCurRot, alpha);
        if (Math.abs(pos[0]) < 1e-7 && Math.abs(pos[1]) < 1e-7 && Math.abs(pos[2]) < 1e-7
                && Math.abs(rot[0]) < 1e-5 && Math.abs(rot[1]) < 1e-5 && Math.abs(rot[2]) < 1e-5) {
            return null;
        }
        double[] ck = st.isoGeom.recoilCentre();
        double[] rr = GripIK.mulNew(GripIK.mulNew(FpRecoil.rotY(rot[1]), FpRecoil.rotX(rot[0])), FpRecoil.rotZ(rot[2]));
        double[] w = GripIK.mulNew(FpRecoil.translation(pos), aboutPoint(rr, ck));
        return GripIK.mulNew(GripIK.mulNew(st.isoGeom.prop1FromRoot(), w), st.isoRootFromProp1);
    }

    /** Current effective recoil angle in radians (TarkovRecoil rotation angle or fallback pitch). */
    static double effectiveIsoPitch(CharState st) {
        if (st.isoCore != null) {
            double[] propDelta = isoPropRecoilDelta(st);
            return propDelta == null ? 0.0 : rotAngle(GripIK.unitRotation(propDelta));
        }
        double maxP = st.recoilHandgun ? ISO_MAX_PITCH_HG : ISO_MAX_PITCH;
        double raw = st.pitch + st.climb;
        if (raw <= 0) {
            return Math.max(-Math.toRadians(1.0), raw);
        }
        return maxP * Math.tanh(raw / maxP);
    }

    /**
     * Synchronized subtle right-clavicle cushion absorbing part of shouldered long-gun recoil
     * so the shoulder responds softly without yanking the stock out of the pocket.
     */
    static double[] isoShoulderRecoil(IsoGameCharacter c, GripIK.Request r, double[][] model,
            SkinningData sd, int rc, int rua, double[] bore) {
        if (!enabled || !isoRecoil || c == null || r == null || r.hg != null || rc < 0 || rua < 0) {
            return null;
        }
        CharState st = CHAR_STATES.get(c);
        if (st == null || st.back < 0.08 * CM) {
            return null;
        }
        double[] rcM = model[rc];
        double[] rcPos = GripIK.pos(rcM);
        double[] shPos = GripIK.pos(model[rua]);
        double lever = GripIK.dist(shPos, rcPos);
        if (lever < 2.0 * CM) {
            return null;
        }
        double retract = Math.min(ISO_CLAVICLE_RETRACT_MAX, st.back * ISO_CLAVICLE_RETRACT_RATIO);
        double[] shDir = GripIK.normalize(GripIK.sub(shPos, rcPos));
        double[] kickDir = GripIK.scale(bore, -1.0);
        double[] axis = GripIK.cross(shDir, kickDir);
        if (GripIK.norm(axis) < 1e-4) {
            return null;
        }
        double ang = Math.min(ISO_CLAVICLE_MAX_RAD, retract / lever);
        double[] rot = GripIK.rigid(GripIK.normalize(axis), ang, rcPos);
        return GripIK.mulNew(rot, rcM);
    }

    /**
     * Detect a real shot via synchronous MuzzleFx shooter/heat triggers or attack-guarded ammo
     * decrement, with 35 ms cooldown and muzzle-credit deduplication so asynchronous next-frame
     * overheat updates or delayed ammo decrements never double-count a single shot.
     */
    static boolean checkAndInjectIsoShot(AnimationPlayer ap, IsoGameCharacter c, GripIK.Request r, Object item, long t0) {
        CharState st = state(c);
        if (st.recoilItem != item) {
            st.recoilItem = item;
            st.recoilHandgun = r != null && r.hg != null;
            st.lastAmmo = item instanceof HandWeapon hw ? safeAmmoCount(hw) : -1;
            st.muzzleObserved = false;
            st.lastShotEnd = -1;
            st.lastRv0 = Float.NaN;
            st.lastHeatAt = Double.NaN;
            st.muzzleCredit = 0;
            st.muzzleCreditUntilNs = 0;
            st.lastShotTriggerNs = 0;
            resetIsoCore(st);
            st.pitch = st.pitchVel = st.climb = st.climbVel = st.back = st.backVel = st.yaw = st.yawVel = st.roll = st.rollVel = 0;
            st.recoilAt = t0;
        }

        boolean muzzleFired = false;
        try {
            MuzzleFx.Shooter sh = MuzzleFx.shooters.get(c);
            if (sh != null) {
                boolean shotChanged = st.muzzleObserved && (
                        (sh.shotEnd > 0 && sh.shotEnd != st.lastShotEnd)
                        || (!Float.isNaN(st.lastRv0) && sh.rv[0] != st.lastRv0));
                st.muzzleObserved = true;
                st.lastShotEnd = sh.shotEnd;
                st.lastRv0 = sh.rv[0];
                if (shotChanged) {
                    muzzleFired = true;
                }
            }
            MuzzleFx.Heat ht = item != null ? MuzzleFx.heats.get(item) : null;
            if (ht != null) {
                if (!Double.isNaN(st.lastHeatAt) && ht.at > st.lastHeatAt + 1e-9) {
                    muzzleFired = true;
                }
                st.lastHeatAt = ht.at;
            }
        } catch (Throwable ignored) {
        }

        boolean ammoFired = false;
        if (item instanceof HandWeapon hw) {
            int ammo = safeAmmoCount(hw);
            if (muzzleFired) {
                if (st.lastAmmo >= 0 && ammo == st.lastAmmo) {
                    st.muzzleCredit = Math.min(4, st.muzzleCredit + 1);
                    st.muzzleCreditUntilNs = t0 + ISO_MUZZLE_CREDIT_NS;
                }
            } else if (st.lastAmmo >= 0 && ammo < st.lastAmmo) {
                int drop = st.lastAmmo - ammo;
                if (st.muzzleCredit > 0 && t0 <= st.muzzleCreditUntilNs) {
                    int covered = Math.min(st.muzzleCredit, drop);
                    st.muzzleCredit -= covered;
                    drop -= covered;
                } else {
                    st.muzzleCredit = 0;
                }
                if (drop > 0) {
                    boolean unloadingOrRacking = (r != null && r.acting)
                            || GripIK.mags.get(c) != null
                            || hasTrackSub(ap, "Reload") || hasTrackSub(ap, "Unload")
                            || hasTrackSub(ap, "Rack") || hasTrackSub(ap, "Chamber");
                    boolean attacking = (c instanceof IsoPlayer pl && safeIsAttackStarted(pl))
                            || safeIsPerformingAttack(c) || hasTrackSub(ap, "Attack");
                    if (!unloadingOrRacking && attacking) {
                        ammoFired = true;
                    }
                }
            }
            st.lastAmmo = ammo;
        }

        boolean fired = muzzleFired || ammoFired;
        if (fired && (st.lastShotTriggerNs == 0 || t0 < st.lastShotTriggerNs || t0 - st.lastShotTriggerNs >= ISO_SHOT_DEDUP_NS)) {
            st.lastShotTriggerNs = t0;
            injectIsoShot(st, c, item, r);
            return true;
        }
        return false;
    }

    static void resetIsoCore(CharState st) {
        st.isoCore = null;
        st.isoAssembly = null;
        st.isoGeom = null;
        st.isoRootFromProp1 = null;
        st.isoKey = null;
        st.isoPartsSig = null;
        st.isoAmmoTpl = null;
        st.isoTicks = 0;
        st.isoLastShotTick = -1;
        st.isoAccum = 0;
        st.isoPendingShots = 0;
        Arrays.fill(st.isoPrevPos, 0);
        Arrays.fill(st.isoCurPos, 0);
        Arrays.fill(st.isoPrevRot, 0);
        Arrays.fill(st.isoCurRot, 0);
    }

    /** Ensure the TarkovRecoil core and Prop1 geometry match the character's current catalog weapon assembly. */
    static boolean ensureIsoCore(CharState st, IsoGameCharacter c, Object item, GripIK.Request r) {
        TarkovRecoilData data = recoilData();
        String key = resolveRecoilKey(c, item, data);
        if (data == null || key == null) {
            return false;
        }
        FpPose.Request fp = c != null ? FpPose.requests.get(c) : null;
        boolean fpMatch = fp != null && fp.item == item && key.equals(fp.recoilKey);
        List<String> tpls = new ArrayList<>();
        if (fpMatch && fp.parts != null) {
            for (String part : fp.parts) {
                int eq = part.indexOf('=');
                if (eq > 0 && eq + 1 < part.length()) {
                    String tpl = part.substring(eq + 1);
                    if (data.modifiers.containsKey(tpl)) {
                        tpls.add(tpl);
                    }
                }
            }
        }
        double gripOffset = fpMatch ? fp.gripOffset : 0.0;
        boolean rolled = fpMatch ? fp.rolled : (r != null && r.hg != null);
        String ammoTpl = null;
        if (c != null) {
            FpRecoil.Player fpRec = FpRecoil.players.get(c);
            if (fpRec != null && fpRec.ammo != null && data.ammo.containsKey(fpRec.ammo)) {
                ammoTpl = fpRec.ammo;
            }
        }
        if (ammoTpl == null) {
            ammoTpl = (String) TarkovRecoilData.map(data.weapons, key).get("defaultAmmoTpl");
        }
        if (ammoTpl == null || !data.ammo.containsKey(ammoTpl)) {
            return false;
        }

        String sig = key + "|" + String.join(";", tpls) + "|" + gripOffset + "|" + rolled;
        if (st.isoCore == null || !key.equals(st.isoKey) || !sig.equals(st.isoPartsSig)) {
            TarkovRecoil.Assembly asm = data.assembly(key, tpls, false, 0f, 0);
            FpRecoil.Geometry geom = FpRecoil.Geometry.of(data, key, gripOffset, rolled);
            boolean newWeapon = st.isoCore == null || !key.equals(st.isoKey);
            if (newWeapon) {
                long seed = c != null
                        ? (System.nanoTime() * 0x9E3779B97F4A7C15L) ^ System.identityHashCode(item)
                        : (0x5EEDL ^ (item != null ? System.identityHashCode(item) : 0x1234L));
                st.isoCore = new TarkovRecoil(data, asm, seed);
                st.isoSeedBase = c != null ? seed : 0x5EEDL;
                st.isoTicks = 0;
                st.isoAccum = 0;
                st.isoLastShotTick = -1;
                Arrays.fill(st.isoPrevPos, 0);
                Arrays.fill(st.isoCurPos, 0);
                Arrays.fill(st.isoPrevRot, 0);
                Arrays.fill(st.isoCurRot, 0);
            } else {
                st.isoCore.setAssembly(asm);
            }
            st.isoAssembly = asm;
            st.isoGeom = geom;
            st.isoRootFromProp1 = GripIK.inverse(geom.prop1FromRoot());
            st.isoKey = key;
            st.isoPartsSig = sig;
        }

        st.isoAmmoTpl = ammoTpl;
        st.isoCycleS = (fpMatch && fp.rpm > 0) ? (60.0 / fp.rpm) : 0.10;
        boolean autoFromRec = false;
        if (c != null) {
            FpRecoil.Player fpRec = FpRecoil.players.get(c);
            if (fpRec != null) {
                autoFromRec = fpRec.autoMode;
            }
        }
        boolean autoFromItem = (item instanceof HandWeapon) ? isAutoFireMode(safeFireMode(item)) : (c == null);
        st.isoAutoMode = autoFromRec || autoFromItem;
        st.isoAiming = c == null || safeIsAiming(c);
        st.isoPose = c == null ? 2 : (safeIsProne(c) ? 0 : (safeIsSneaking(c) ? 1 : 2));
        return true;
    }

    /** Inject one shot into the TarkovRecoil core (or restrained fallback spring for non-catalog items). */
    static void injectIsoShot(CharState st, IsoGameCharacter c, Object item, GripIK.Request r) {
        boolean handgun = r != null && r.hg != null;
        st.recoilHandgun = handgun;
        long seq = ++st.shotSeq;
        isoRecoilShots++;
        if (ensureIsoCore(st, c, item, r)) {
            st.isoPendingShots++;
            return;
        }

        double scale = weaponRecoilScale(c, item, r);
        double hash = Math.sin(seq * 12.9898 + 78.233) * 43758.5453;
        double frac = (hash - Math.floor(hash)) * 2.0 - 1.0;

        double pitchImp = Math.toRadians((handgun ? 2.4 : 1.6) * scale);
        double climbImp = Math.toRadians((handgun ? 0.8 : 0.7) * scale);
        double backImp = (handgun ? 1.5 : 0.7) * CM * scale;
        double yawImp = Math.toRadians((handgun ? 0.20 : 0.15) * scale) * frac;
        double rollImp = Math.toRadians((handgun ? 0.30 : 0.20) * scale) * (frac >= 0 ? 1.0 : -1.0);

        st.pitch += pitchImp * 0.16;
        st.pitchVel += pitchImp * ISO_OMEGA * 2.28;
        st.climbVel += climbImp * ISO_OMEGA_CLIMB * 2.05;
        st.back = Math.min(ISO_MAX_BACK, st.back + backImp * 0.20);
        st.backVel += backImp * ISO_OMEGA_BACK * 2.18;
        st.yawVel += yawImp * ISO_OMEGA * 0.90;
        st.rollVel += rollImp * ISO_OMEGA * 0.85;
    }

    /** QA/offline entry: inject one isometric third-person recoil impulse without consuming ammo. */
    public static void qaIsoShot(IsoGameCharacter c) {
        if (c != null) {
            CharState st = state(c);
            st.lastShotTriggerNs = System.nanoTime();
            GripIK.Request r = GripIK.requests.get(c);
            injectIsoShot(st, c, safePrimaryHandItem(c), r);
        }
    }

    static void setRecoilData(TarkovRecoilData data) {
        recoilData = data;
        recoilAttempted = true;
    }

    static synchronized TarkovRecoilData recoilData() {
        if (!recoilAttempted) {
            recoilAttempted = true;
            try {
                ChooseGameInfo.Mod mod = ChooseGameInfo.getModDetails("EscapeFromZomboidFirearms");
                if (mod != null) {
                    for (String root : new String[] {mod.getVersionDir(), mod.getCommonDir(), mod.getDir()}) {
                        if (root == null || root.isBlank()) {
                            continue;
                        }
                        Path p = Path.of(root).resolve(TarkovRecoilData.RESOURCE);
                        if (Files.isRegularFile(p)) {
                            recoilData = TarkovRecoilData.load(p);
                            break;
                        }
                    }
                }
            } catch (Throwable ignored) {
            }
        }
        return recoilData;
    }

    static String resolveRecoilKey(IsoGameCharacter c, Object item, TarkovRecoilData data) {
        if (data == null) {
            return null;
        }
        if (c != null) {
            FpPose.Request fp = FpPose.requests.get(c);
            if (fp != null && fp.item == item && fp.recoilKey != null && data.weapons.containsKey(fp.recoilKey)) {
                return fp.recoilKey;
            }
        }
        if (item instanceof HandWeapon hw) {
            try {
                String t = hw.getType();
                if (t != null && data.weapons.containsKey(t)) {
                    return t;
                }
                String ft = hw.getFullType();
                if (ft != null) {
                    int dot = ft.lastIndexOf('.');
                    String shortName = dot >= 0 ? ft.substring(dot + 1) : ft;
                    if (data.weapons.containsKey(shortName)) {
                        return shortName;
                    }
                }
            } catch (Throwable ignored) {
            }
        } else if (item instanceof String s && data.weapons.containsKey(s)) {
            return s;
        }
        return null;
    }

    static double recoilScaleForKey(TarkovRecoilData data, String key, boolean lmg, boolean handgun) {
        if (data == null || key == null || !data.weapons.containsKey(key)) {
            return -1;
        }
        Map<String, Object> w = TarkovRecoilData.map(data.weapons, key);
        Map<String, Object> props = TarkovRecoilData.map(w, "props");
        double up = TarkovRecoilData.number(props, "RecoilForceUp", 119f);
        double back = TarkovRecoilData.number(props, "RecoilForceBack", 342f);
        // Normalized energy index anchored to 5.56 carbine baseline (up=119, back=342 -> 1.00)
        double norm = Math.max(0.25, (up + 0.55 * back) / 307.1);
        double scale = Math.pow(norm, 0.36);
        if (handgun) {
            scale *= 1.08;
        }
        if (lmg) {
            scale = Math.max(scale, 1.24);
        }
        return Math.max(0.80, Math.min(1.65, scale));
    }

    /** Calibrate fallback recoil intensity from TarkovRecoilData with HandWeapon metric fallback. */
    static double weaponRecoilScale(IsoGameCharacter c, Object item, GripIK.Request r) {
        boolean lmg = r != null && (r.obstacle != null || (r.p != null && r.p.length > 28 && r.p[28] > 0.5));
        boolean handgun = r != null && r.hg != null;
        TarkovRecoilData data = recoilData();
        String key = resolveRecoilKey(c, item, data);
        if (key != null) {
            double s = recoilScaleForKey(data, key, lmg, handgun);
            if (s > 0) {
                return s;
            }
        }
        if (lmg) {
            return 1.32;
        }
        if (handgun) {
            return 1.24;
        }
        if (item instanceof HandWeapon hw) {
            try {
                double delay = Math.max(0.0, hw.getRecoilDelay());
                double dmg = Math.max(0.5, hw.getMaxDamage());
                double est = 0.85 + Math.min(0.45, delay / 60.0) + Math.min(0.25, (dmg - 1.0) * 0.12);
                return Math.max(0.80, Math.min(1.60, est));
            } catch (Throwable ignored) {
            }
        }
        return 1.05;
    }

    static boolean isoAtRest(CharState st) {
        for (int i = 0; i < 3; i++) {
            if (Math.abs(st.isoPrevPos[i]) > 1e-6 || Math.abs(st.isoCurPos[i]) > 1e-6
                    || Math.abs(st.isoPrevRot[i]) > 1e-4 || Math.abs(st.isoCurRot[i]) > 1e-4) {
                return false;
            }
        }
        return true;
    }

    static void stepOscillator(CharState st, double dt) {
        if (st.isoCore != null) {
            if (st.isoPendingShots == 0 && st.isoLastShotTick < 0) {
                st.back = 0;
                return;
            }
            double clamped = Math.min(0.25, Math.max(0.0, dt));
            st.isoAccum += clamped;
            int count = (int) Math.floor((st.isoAccum + 1e-9) / TarkovRecoil.TICK_SECONDS);
            if (count > 0) {
                st.isoAccum -= count * TarkovRecoil.TICK_SECONDS;
                if (Math.abs(st.isoAccum) < 1e-12) {
                    st.isoAccum = 0;
                }
                TarkovRecoilData data = recoilData();
                for (int i = 0; i < count; i++) {
                    if (st.isoPendingShots == 0 && st.isoLastShotTick >= 0
                            && (st.isoTicks - st.isoLastShotTick) > 240 && isoAtRest(st)) {
                        st.isoTicks += (count - i);
                        break;
                    }
                    boolean auto = st.isoAutoMode && st.isoLastShotTick >= 0
                            && (st.isoTicks - st.isoLastShotTick) * TarkovRecoil.TICK_SECONDS <= st.isoCycleS + FpRecoil.BURST_MARGIN_S;
                    st.isoCore.inputs(new TarkovRecoil.Inputs(st.isoAiming, auto, st.isoPose,
                            TarkovRecoil.Motion.STILL, TarkovRecoil.Condition.HEALTHY, TarkovRecoil.Activity.QUIET));
                    if (st.isoPendingShots > 0) {
                        if (data != null && st.isoAmmoTpl != null && data.ammo.containsKey(st.isoAmmoTpl)) {
                            st.isoCore.shot(st.isoAssembly, data.ammunition(st.isoAmmoTpl), st.isoSeedBase + 7919L * st.shotSeq);
                        }
                        st.isoPendingShots--;
                        st.isoLastShotTick = st.isoTicks;
                    }
                    TarkovRecoil.Output o = st.isoCore.update(TarkovRecoil.TICK_SECONDS);
                    System.arraycopy(st.isoCurPos, 0, st.isoPrevPos, 0, 3);
                    System.arraycopy(st.isoCurRot, 0, st.isoPrevRot, 0, 3);
                    TarkovRecoil.Vec3 p = o.recoilPositionMetres();
                    TarkovRecoil.Vec3 rot = o.recoilRotationDegrees();
                    TarkovRecoil.Vec3 hip = o.hipOffsetDegrees();
                    st.isoCurPos[0] = p.x();
                    st.isoCurPos[1] = p.y();
                    st.isoCurPos[2] = p.z();
                    st.isoCurRot[0] = rot.x() - hip.x();
                    st.isoCurRot[1] = rot.y() - hip.y();
                    st.isoCurRot[2] = rot.z() - hip.z();
                    st.isoTicks++;
                }
            }
            double[] propDelta = isoPropRecoilDelta(st);
            if (propDelta != null) {
                double rawBack = Math.max(0.0, -propDelta[7]);
                st.back = st.recoilHandgun ? rawBack : Math.min(ISO_SHOULDER_BACK_MAX, rawBack * ISO_SHOULDER_BACK_RATIO);
            } else {
                st.back = 0;
            }
            return;
        }

        // Restrained fallback spring-damper sub-stepped via semi-implicit Euler
        int steps = Math.max(1, (int) Math.ceil(dt / 0.008));
        double h = dt / steps;
        double kp = ISO_OMEGA * ISO_OMEGA;
        double dp = 2.0 * ISO_ZETA * ISO_OMEGA;
        double kb = ISO_OMEGA_BACK * ISO_OMEGA_BACK;
        double db = 2.0 * ISO_ZETA_BACK * ISO_OMEGA_BACK;
        double kc = ISO_OMEGA_CLIMB * ISO_OMEGA_CLIMB;
        double dc = 2.0 * ISO_ZETA_CLIMB * ISO_OMEGA_CLIMB;
        for (int i = 0; i < steps; i++) {
            double ap = -kp * st.pitch - dp * st.pitchVel;
            st.pitchVel += ap * h;
            st.pitch = Math.max(-Math.toRadians(1.0), Math.min(Math.toRadians(9.0), st.pitch + st.pitchVel * h));

            double ac = -kc * st.climb - dc * st.climbVel;
            st.climbVel += ac * h;
            st.climb = Math.max(0.0, Math.min(Math.toRadians(7.0), st.climb + st.climbVel * h));

            double ab = -kb * st.back - db * st.backVel;
            st.backVel += ab * h;
            st.back = Math.max(-0.2 * CM, Math.min(ISO_MAX_BACK, st.back + st.backVel * h));

            double ay = -kp * st.yaw - dp * st.yawVel;
            st.yawVel += ay * h;
            st.yaw += st.yawVel * h;

            double ar = -kp * st.roll - dp * st.rollVel;
            st.rollVel += ar * h;
            st.roll += st.rollVel * h;
        }
    }

    private static double[] mix3(double[] a, double[] b, double t) {
        return new double[] {a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t};
    }

    private static double[] aboutPoint(double[] rot, double[] c) {
        return GripIK.mulNew(GripIK.mulNew(FpRecoil.translation(c), rot),
                FpRecoil.translation(new double[] {-c[0], -c[1], -c[2]}));
    }

    // ------------------------------------------------------------------ Geometry Helpers

    static double[] buildSupportHandTarget(GripIK.Request r, double[] q, double[] Pn, double[] HL, double[] P0) {
        if (r.holdT != null) {
            return GripIK.mulNew(Pn, r.holdT);
        }
        if (q[50] > 0.5) {
            double[] hold = {q[51], q[52], q[53], q[15], q[54], q[55], q[56], q[16], q[57], q[58], q[59], q[17], 0, 0, 0, 1};
            double[] A = {q[3], q[4], q[5], q[6], q[7], q[8], q[9], q[10], q[11], q[12], q[13], q[14], 0, 0, 0, 1};
            double[] AX = new double[16];
            GripIK.mul(A, hold, AX);
            return GripIK.mulNew(Pn, AX);
        }
        double[] X = new double[16];
        GripIK.mul(GripIK.inverse(P0), HL, X);
        double[] A = {q[3], q[4], q[5], q[6], q[7], q[8], q[9], q[10], q[11], q[12], q[13], q[14], 0, 0, 0, 1};
        double[] AX = new double[16];
        GripIK.mul(A, X, AX);
        return GripIK.mulNew(Pn, AX);
    }

    /**
     * Build right-handed upright horizontal character frame {left, up, fwd} in PZ model space
     * (+X = left, +Y = world up, -Z = horizontal forward) from shoulder span:
     *   up     = (0, 1, 0) (never tilted by crouch/sprint/shove spine lean)
     *   shLeft = horizontal projection of (lSh - rSh)
     *   fwd    = normalize(cross(up, shLeft))
     *   left   = normalize(cross(fwd, up))
     * Guarantees dot(left, lSh - rSh) > 0 and level horizontal forward displacement during lean.
     */
    static double[][] charFrame(double[] pelvis, double[] neck, double[] lSh, double[] rSh, double[] fwdHint) {
        double[] up = {0, 1, 0};
        double[] shLeft = {lSh[0] - rSh[0], 0, lSh[2] - rSh[2]};
        shLeft = GripIK.norm(shLeft) > 1e-6 ? GripIK.normalize(shLeft) : new double[] {1, 0, 0};
        double[] fwd = GripIK.cross(up, shLeft);
        fwd = GripIK.norm(fwd) > 1e-6 ? GripIK.normalize(fwd) : new double[] {0, 0, -1};
        double[] left = GripIK.normalize(GripIK.cross(fwd, up));
        return new double[][] {left, up, fwd};
    }

    static double[] blendPose(double[] a, double[] b, double e) {
        double[] out = a.clone();
        GripIK.setPos(out, GripIK.lerp(GripIK.pos(a), GripIK.pos(b), e));
        GripIK.setRotation(out, GripIK.slerp(GripIK.unitRotation(a), GripIK.unitRotation(b), e), GripIK.columnScales(a));
        return out;
    }

    static double[] makeFrame(double[] cx, double[] cy, double[] cz, double[] pos) {
        return new double[] {
            cx[0], cy[0], cz[0], pos[0],
            cx[1], cy[1], cz[1], pos[1],
            cx[2], cy[2], cz[2], pos[2],
            0, 0, 0, 1
        };
    }

    static double[] mulRotPos(double[] Pn, double[] localRot, double[] localPos) {
        double[] R = GripIK.mul3(GripIK.unitRotation(Pn), localRot);
        double[] p = GripIK.point(Pn, localPos[0], localPos[1], localPos[2]);
        return new double[] {
            R[0], R[1], R[2], p[0],
            R[3], R[4], R[5], p[1],
            R[6], R[7], R[8], p[2],
            0, 0, 0, 1
        };
    }

    static void clampPosToReach(double[] handGoal, double[] Pn, double[] sh, double maxReach) {
        double d = GripIK.dist(GripIK.pos(handGoal), sh);
        if (d > maxReach && d > 1e-6) {
            double[] delta = GripIK.scale(GripIK.sub(sh, GripIK.pos(handGoal)), (d - maxReach) / d);
            GripIK.setPos(handGoal, GripIK.add(GripIK.pos(handGoal), delta));
            GripIK.setPos(Pn, GripIK.add(GripIK.pos(Pn), delta));
        }
    }

    static double estimateWrapRadius(GripIK.Wrap w) {
        if (w == null || w.poly == null || w.poly.length == 0) {
            return 2.6 * CM;
        }
        double maxR = 2.6 * CM;
        for (double[] poly : w.poly) {
            if (poly == null || poly.length < 4) {
                continue;
            }
            double minX = Double.POSITIVE_INFINITY, maxX = Double.NEGATIVE_INFINITY;
            double minZ = Double.POSITIVE_INFINITY, maxZ = Double.NEGATIVE_INFINITY;
            for (int i = 0; i + 1 < poly.length; i += 2) {
                minX = Math.min(minX, poly[i]);
                maxX = Math.max(maxX, poly[i]);
                minZ = Math.min(minZ, poly[i + 1]);
                maxZ = Math.max(maxZ, poly[i + 1]);
            }
            double halfSpan = Math.min(maxX - minX, maxZ - minZ) * 0.5;
            maxR = Math.max(maxR, halfSpan);
        }
        return Math.min(8.0 * CM, maxR);
    }

    static double obstacleTorsoDepth(double[] Pn, double[] ob, double[][] model, int[] chain, double[][] torso) {
        double worst = -1;
        double mx = (ob[0] + ob[3]) * 0.5, my = (ob[1] + ob[4]) * 0.5, mz = (ob[2] + ob[5]) * 0.5;
        for (int ix = 0; ix < 2; ix++) {
            double x = ix == 0 ? ob[0] : ob[3];
            for (int iy = 0; iy < 2; iy++) {
                double y = iy == 0 ? ob[1] : ob[4];
                for (int iz = 0; iz < 2; iz++) {
                    double z = iz == 0 ? ob[2] : ob[5];
                    worst = Math.max(worst, torsoPointDepth(model, chain, GripIK.point(Pn, x, y, z), 0.5 * CM, torso));
                }
            }
        }
        worst = Math.max(worst, torsoPointDepth(model, chain, GripIK.point(Pn, mx, my, mz), 3.0 * CM, torso));
        return worst;
    }

    static double maxMagRadius(double[][] mags) {
        double maxR = 0;
        for (double[] m : mags) {
            int n = (m.length - 13) / 4;
            for (int k = 0; k < n; k++) {
                int b = 13 + 4 * k;
                if (m[b] == 0 && m[b + 1] == 0 && m[b + 2] == 0 && m[b + 3] == 0) {
                    continue;
                }
                double rad = Math.min((m[b + 1] - m[b]) * 0.5, (m[b + 3] - m[b + 2]) * 0.5);
                if (rad > maxR) {
                    maxR = rad;
                }
            }
        }
        return maxR;
    }

    static double magsTorsoDepth(double[] Pn, double[][] mags, double[][] model, int[] chain, double[][] torso) {
        double worst = -1;
        for (double[] m : mags) {
            int n = (m.length - 13) / 4;
            if (n <= 0) {
                continue;
            }
            // Invert part-to-Prop1 transform (m[0..11] is Prop1->part orthonormal rotation + translation)
            double[] invR = {m[0], m[4], m[8], m[1], m[5], m[9], m[2], m[6], m[10]};
            int step = Math.max(1, n / 4);
            for (int k = 0; k < n; k += step) {
                int b = 13 + 4 * k;
                if (m[b] == 0 && m[b + 1] == 0 && m[b + 2] == 0 && m[b + 3] == 0) {
                    continue;
                }
                double cx = (m[b] + m[b + 1]) * 0.5;
                double cy = m[12] + k * GripIK.MAG_SLICE;
                double cz = (m[b + 2] + m[b + 3]) * 0.5;
                double rad = Math.max((m[b + 1] - m[b]) * 0.5, (m[b + 3] - m[b + 2]) * 0.5);
                double dx = cx - m[3], dy = cy - m[7], dz = cz - m[11];
                double px = invR[0] * dx + invR[1] * dy + invR[2] * dz;
                double py = invR[3] * dx + invR[4] * dy + invR[5] * dz;
                double pz = invR[6] * dx + invR[7] * dy + invR[8] * dz;
                double[] worldPt = GripIK.point(Pn, px, py, pz);
                worst = Math.max(worst, torsoPointDepth(model, chain, worldPt, Math.min(6.5 * CM, rad), torso));
            }
        }
        return worst;
    }

    /** Signed penetration depth (>0 inside) of a sphere (pt, rad) into the 3-segment torso ellipse chain. */
    static double torsoPointDepth(double[][] model, int[] chain, double[] pt, double rad, double[][] torso) {
        double worst = -1;
        for (int seg = 0; seg < 3; seg++) {
            double[] a = GripIK.pos(model[chain[seg]]);
            double[] b = GripIK.pos(model[chain[seg + 1]]);
            double[] ab = GripIK.sub(b, a);
            double len2 = GripIK.dot(ab, ab);
            if (len2 < 1e-9) {
                continue;
            }
            double t = Math.max(0.0, Math.min(1.0, GripIK.dot(GripIK.sub(pt, a), ab) / len2));
            double[] closest = GripIK.add(a, GripIK.scale(ab, t));
            double[] M = model[chain[seg]];
            double[] rel = GripIK.sub(pt, closest);
            // Local spine frame: Y = left/right width, +Z = front (ahead), -Z = back
            double[] ly = GripIK.normalize(new double[] {M[1], M[5], M[9]});
            double[] lz = GripIK.normalize(new double[] {M[2], M[6], M[10]});
            double y = GripIK.dot(rel, ly);
            double z = GripIK.dot(rel, lz);
            double rx = torso[seg][0] * CM;
            double rz = (z > 0 ? torso[seg][1] : torso[seg][2]) * CM;
            double q = Math.hypot(y / Math.max(1e-5, rx), z / Math.max(1e-5, rz));
            double effR = q > 1e-6 ? Math.hypot(y, z) / q : Math.min(rx, rz);
            double dist = Math.hypot(y, z);
            worst = Math.max(worst, (effR + rad) - dist);
        }
        return worst;
    }

    static double distToSegment(double[] p, double[] a, double[] b) {
        double[] ab = GripIK.sub(b, a);
        double l2 = GripIK.dot(ab, ab);
        if (l2 < 1e-9) {
            return GripIK.dist(p, a);
        }
        double t = Math.max(0.0, Math.min(1.0, GripIK.dot(GripIK.sub(p, a), ab) / l2));
        return GripIK.dist(p, GripIK.add(a, GripIK.scale(ab, t)));
    }

    static boolean isSprintingOrStop(IsoGameCharacter c, AnimationPlayer ap) {
        return safeIsSprinting(c) || hasTrackSub(ap, "Sprint");
    }

    static boolean hasTrackSub(AnimationPlayer ap, String token) {
        java.util.List<AnimationTrack> tracks = safeTracks(ap);
        if (tracks == null) {
            return false;
        }
        for (AnimationTrack tr : tracks) {
            if (tr != null && tr.getClip() != null && tr.getBlendWeight() > 0.01) {
                String name = tr.getClip().name;
                if (name != null && name.contains(token)) {
                    return true;
                }
            }
        }
        return false;
    }

    static java.util.List<AnimationTrack> safeTracks(AnimationPlayer ap) {
        if (ap == null) {
            return null;
        }
        try {
            AnimationMultiTrack mt = ap.getMultiTrack();
            return mt == null ? null : mt.getTracks();
        } catch (Throwable ignored) {
            return null;
        }
    }

    static boolean safeVarBool(IsoGameCharacter c, String key) {
        try {
            return c != null && c.getVariableBoolean(key);
        } catch (Throwable ignored) {
            return false;
        }
    }

    static String safeVarStr(IsoGameCharacter c, String key) {
        try {
            return c != null ? c.getVariableString(key) : null;
        } catch (Throwable ignored) {
            return null;
        }
    }

    static boolean safeIsAiming(IsoGameCharacter c) {
        try {
            return c != null && c.isAiming();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean safeIsSneaking(IsoGameCharacter c) {
        try {
            return c != null && c.isSneaking();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean safeIsRunning(IsoGameCharacter c) {
        try {
            return c != null && c.isRunning();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean safeIsSprinting(IsoGameCharacter c) {
        try {
            return c != null && c.isSprinting();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean safeIsSitOnGround(IsoGameCharacter c) {
        try {
            return c != null && c.isSitOnGround();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean safeIsDoShove(IsoGameCharacter c) {
        try {
            return c instanceof IsoPlayer pl && pl.isDoShove();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static String safeActionState(IsoGameCharacter c) {
        try {
            return c != null ? c.getCurrentActionContextStateName() : null;
        } catch (Throwable ignored) {
            return null;
        }
    }

    static Object safePrimaryHandItem(IsoGameCharacter c) {
        try {
            return c != null ? c.getPrimaryHandItem() : null;
        } catch (Throwable ignored) {
            return null;
        }
    }

    static int safeAmmoCount(HandWeapon hw) {
        try {
            return hw != null ? hw.getCurrentAmmoCount() : -1;
        } catch (Throwable ignored) {
            return -1;
        }
    }

    static boolean safeIsAttackStarted(IsoPlayer pl) {
        try {
            return pl != null && pl.isAttackStarted();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean safeIsPerformingAttack(IsoGameCharacter c) {
        try {
            return c != null && c.isPerformingAttackAnimation();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean safeIsTurning(IsoGameCharacter c) {
        try {
            return c != null && (c.isTurning90() || c.isTurningAround()
                    || safeVarBool(c, "isTurning90") || safeVarBool(c, "isTurningAround")
                    || "turning".equals(c.getCurrentActionContextStateName()));
        } catch (Throwable ignored) {
            return false;
        }
    }

    static float safeVarFloat(IsoGameCharacter c, String key) {
        try {
            return c != null ? c.getVariableFloat(key, 0.0f) : 0.0f;
        } catch (Throwable ignored) {
            return 0.0f;
        }
    }

    static boolean safeIsProne(IsoGameCharacter c) {
        try {
            return c != null && c.isProne();
        } catch (Throwable ignored) {
            return false;
        }
    }

    static String safeFireMode(Object item) {
        if (item instanceof HandWeapon hw) {
            try {
                return hw.getFireMode();
            } catch (Throwable ignored) {
            }
        }
        return null;
    }

    static boolean isAutoFireMode(String mode) {
        if (mode == null || mode.isEmpty()) {
            return false;
        }
        String low = mode.toLowerCase(Locale.ROOT);
        return !low.contains("semi") && (low.contains("auto") || low.contains("burst"));
    }

    static double[] rotAxis(double[] axis, double angle) {
        double[] k = GripIK.normalize(axis);
        double c = Math.cos(angle), s = Math.sin(angle), t = 1.0 - c;
        double x = k[0], y = k[1], z = k[2];
        return new double[] {
            t * x * x + c, t * x * y - s * z, t * x * z + s * y,
            t * x * y + s * z, t * y * y + c, t * y * z - s * x,
            t * x * z - s * y, t * y * z + s * x, t * z * z + c
        };
    }

    static double rotAngle(double[] R) {
        double tr = R[0] + R[4] + R[8];
        return Math.acos(clamp1((tr - 1.0) * 0.5));
    }

    static double clamp1(double v) {
        return Math.max(-1.0, Math.min(1.0, v));
    }

    static double sq(double v) {
        return v * v;
    }

    static double smooth(double x) {
        x = Math.max(0.0, Math.min(1.0, x));
        return x * x * (3.0 - 2.0 * x);
    }

    public static String stats() {
        return "enabled=" + enabled
                + " shoulderAdjusts=" + shoulderAdjusts
                + " maxShoulderUntwistDeg=" + Math.round(maxShoulderUntwistDeg * 10.0) / 10.0
                + " wristReliefs=" + wristReliefs
                + " maxWristBeforeDeg=" + Math.round(maxWristReliefBeforeDeg * 10.0) / 10.0
                + " maxWristAfterDeg=" + Math.round(maxWristReliefAfterDeg * 10.0) / 10.0
                + " bodyClears=" + bodyClears
                + " bullpupClears=" + bullpupClears
                + " seatedFrames=" + seatedFrames
                + " shoveFrames=" + shoveFrames
                + " turnGuards=" + turnGuards
                + " reliefDecays=" + reliefDecays
                + " isoRecoilShots=" + isoRecoilShots
                + " isoRecoilFrames=" + isoRecoilFrames
                + " maxIsoPitchDeg=" + Math.round(maxIsoPitchDeg * 10.0) / 10.0;
    }
}
