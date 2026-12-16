package pz.escapefromzomboidfirearms.zb;

/**
 * Whole-body stage of a standing or crouched mount (prone keeps MountPose.leanUpperBody).
 *
 * The weapon rests on the support, so the shoulder has to follow the stock. The body follows it the way a
 * person does: both feet stay where they stand, the pelvis shifts and sinks a little over bent knees, the
 * torso hinges forward at the hips and twists through the waist and chest. Every bone moves rigidly with
 * its group, so no link changes length and the waist is never sheared:
 *
 *   feet / toes   authored matrices, locked to the world for the whole mount (the lock fades with the weight)
 *   legs          two-bone IK from the moved hip joints to the unmoved ankles, knee in its authored plane
 *   carrier       Bip01, Pelvis, dress bones and both hip joints
 *   Spine         lumbar group
 *   Spine1        chest group (backpack)
 *   Neck          shoulder girdle group (clavicles, arms; arms are re-solved by MountPose afterwards)
 *   Head          follows the neck position, keeps most of its level gaze
 *
 * What cannot be reached inside the natural limits is left as a stock-to-shoulder remainder and never
 * forced into the body. MountReach asks for that remainder before a mount begins, and TW/Mount.lua refuses
 * a support the planted body cannot reach.
 */
final class MountBody {
    private MountBody() { }

    static final double CM = 0.578 / 100.0;

    static final double MAX_FLEX = Math.toRadians(35.0);
    static final double MIN_FLEX = Math.toRadians(-4.0);
    static final double MAX_SIDE = Math.toRadians(12.0);
    static final double MAX_PELVIS_TWIST = Math.toRadians(12.0);
    /** Feet stay planted while the look turns this far from the entry facing; beyond it they pivot flat. */
    static final double LOCK_YAW = Math.toRadians(44.0);
    static final double LOCK_SLIDE = 12.0 * CM;

    static final double MAX_BACK = 12.0 * CM;
    static final double MAX_FWD = 8.0 * CM;
    static final double MAX_LATERAL = 10.0 * CM;
    static final double MAX_DROP = 24.0 * CM;
    static final double MAX_RISE = 10.0 * CM;
    /**
     * Hip-to-ankle distance as a share of thigh + calf: never locked straight, never a deep squat. A pose
     * that is already bent further (crouch) may only close by LEG_CLOSE of its own distance.
     */
    static final double LEG_STRAIGHT = 0.998;
    static final double LEG_BENT = 0.705;
    static final double LEG_CLOSE = 0.93;

    // Shares of flex / side lean / remaining twist taken by carrier, Spine, Spine1 and Neck groups.
    static final double[] FLEX_SHARE = {0.60, 0.15, 0.20, 0.05};
    static final double[] SIDE_SHARE = {0.30, 0.25, 0.45, 0.00};
    static final double PELVIS_TWIST_SHARE = 0.30;
    static final double[] TWIST_SHARE = {0.20, 0.50, 0.30};
    static final double HEAD_LEVEL = 0.70;

    /** Share of a forward reach the hips take by shifting over the front foot, and where it levels off. */
    static final double HIPS_FWD = 6.0 * CM;
    static final double HIPS_FWD_SHARE = 0.4;
    /** A support that is too close is answered by the hips going back, hardly by leaning back. */
    static final double HIPS_BACK = 10.0 * CM;
    static final double HIPS_BACK_SHARE = 0.8;
    /** Sway of the pelvis to the side before the trunk leans, and how the two are traded. */
    static final double SWAY = 8.0 * CM;
    static final double SWAY_EASE = 12.0 * CM;
    static final double SIDE_EASE = Math.toRadians(10.0);
    static final double LEAN_HARD = 0.5 * CM;
    /** Height of the stock below the shoulder over which most of the extra hip hinge comes in. */
    static final double LOW_EASE = 15.0 * CM;

    private static final int NONE = -1, CARRIER = 0, SPINE = 1, CHEST = 2, NECK = 3, HEAD = 4, LEG = 5;

    /** Per-mount state: the world lock of the feet and the last solved numbers for diagnostics. */
    static final class State {
        boolean locked;
        double lockAngle, lockX, lockY;
        double flexDeg = Double.NaN, sideDeg = Double.NaN, twistDeg = Double.NaN, dropMm = Double.NaN;
        double forwardMm = Double.NaN, lateralMm = Double.NaN, residualMm = Double.NaN, rideMm = Double.NaN;
        double lockYawDeg = Double.NaN, kneeMinDeg = Double.NaN;
        /** The residual by direction: stock wanted further forward (+, support too far) or back, and to the right (+). */
        double farMm = Double.NaN, asideMm = Double.NaN, unreachedTurnDeg = Double.NaN;

        void release() { locked = false; }

        void invalidate() {
            flexDeg = sideDeg = twistDeg = dropMm = forwardMm = lateralMm = Double.NaN;
            residualMm = rideMm = lockYawDeg = kneeMinDeg = farMm = asideMm = unreachedTurnDeg = Double.NaN;
        }

        boolean hasFiniteMetrics() {
            return Double.isFinite(flexDeg) && Double.isFinite(sideDeg) && Double.isFinite(twistDeg)
                    && Double.isFinite(dropMm) && Double.isFinite(forwardMm) && Double.isFinite(lateralMm)
                    && Double.isFinite(residualMm) && Double.isFinite(rideMm) && Double.isFinite(lockYawDeg)
                    && Double.isFinite(kneeMinDeg) && Double.isFinite(farMm) && Double.isFinite(asideMm)
                    && Double.isFinite(unreachedTurnDeg)
                    && residualMm >= 0.0 && unreachedTurnDeg >= 0.0 && kneeMinDeg >= 0.0;
        }

        /** Feet planted as an actor standing at (x, y) and facing `angle` has them. */
        void plant(double x, double y, double angle) {
            invalidate();
            if (!Double.isFinite(x) || !Double.isFinite(y) || !Double.isFinite(angle)) {
                locked = false;
                return;
            }
            locked = true;
            lockX = x;
            lockY = y;
            lockAngle = angle;
        }
    }

    /** Both legs as {thigh, calf, foot}, found from the hierarchy; null when the skeleton has none. */
    static int[][] legs(int[] parent, int[] chain) {
        int n = parent.length;
        int[][] out = new int[2][];
        int found = 0;
        for (int thigh = 0; thigh < n; thigh++) {
            if (parent[thigh] != chain[1] || thigh == chain[2]) {
                continue;
            }
            int calf = onlyChild(parent, thigh);
            int foot = calf < 0 ? -1 : onlyChild(parent, calf);
            if (foot < 0) {
                continue;
            }
            if (found == 2) {
                return null;
            }
            out[found++] = new int[] {thigh, calf, foot};
        }
        return found == 2 ? out : null;
    }

    private static int onlyChild(int[] parent, int bone) {
        int child = -1;
        for (int i = 0; i < parent.length; i++) {
            if (parent[i] == bone) {
                if (child >= 0) {
                    return -1;
                }
                child = i;
            }
        }
        return child;
    }

    /**
     * Returns the posed model (every bone it moved is marked in driver), or null when the skeleton has no
     * two legs under the spine and the caller has to keep its own torso stage.
     *
     * P is the weapon for this frame, Pfree the unmounted weapon of the same frame; butt is the stock point
     * in Prop1 space (null: a point behind the right grip).
     */
    static double[][] solve(double[][] base, int[] parent, int[] chain, int head,
            double[] P, double[] Pfree, double[] butt, double[] rightGrip,
            double w, double charX, double charY, double renderedAngle, State st, boolean[] driver) {
        return solve(base, parent, chain, head, P, Pfree, butt, rightGrip,
                w, charX, charY, renderedAngle, false, st, driver);
    }

    static double[][] solve(double[][] base, int[] parent, int[] chain, int head,
            double[] P, double[] Pfree, double[] butt, double[] rightGrip,
            double w, double charX, double charY, double renderedAngle, boolean raiseToStand,
            State st, boolean[] driver) {
        return solve(base, parent, chain, head, P, Pfree, butt, rightGrip,
                w, charX, charY, renderedAngle, raiseToStand, false, st, driver);
    }

    static double[][] solve(double[][] base, int[] parent, int[] chain, int head,
            double[] P, double[] Pfree, double[] butt, double[] rightGrip,
            double w, double charX, double charY, double renderedAngle, boolean raiseToStand,
            boolean freezeAngle, State st, boolean[] driver) {
        if (st == null) {
            return null;
        }
        st.invalidate();
        if (chain == null || chain.length < 4 || driver == null
                || !Double.isFinite(w) || !Double.isFinite(charX) || !Double.isFinite(charY) || !Double.isFinite(renderedAngle)
                || !MountPose.validPoseMatrices(base, parent)
                || !MountPose.validModelMatrix(P) || !MountPose.validModelMatrix(Pfree)
                || (butt != null && !MountPose.finiteArray(butt, 3))
                || (butt == null && !MountPose.finiteArray(rightGrip, 3))) {
            return null;
        }
        int n = base.length;
        if (driver.length != n || head < -1 || head >= n) {
            return null;
        }
        for (int k = 0; k < 4; k++) {
            if (chain[k] < 0 || chain[k] >= n) {
                return null;
            }
        }
        int pelvis = chain[0];
        int[][] legs = legs(parent, chain);
        if (legs == null || parent[pelvis] < 0) {
            return null;
        }
        int root = parent[parent[pelvis]] >= 0 ? parent[pelvis] : pelvis;
        int[] group = groups(parent, chain, head, legs, root);

        // Feet (and with them the whole authored pose) stay where they stood when the mount began.
        double[] L = lock(st, w, charX, charY, renderedAngle, freezeAngle);
        if (!MountPose.validModelMatrix(L)) {
            st.invalidate();
            return null;
        }
        double[][] b = new double[n][];
        boolean[] body = new boolean[n];
        for (int i = 0; i < n; i++) {
            body[i] = under(parent, i, root);
            b[i] = body[i] ? GripIK.mulNew(L, base[i]) : base[i].clone();
        }
        Frame fr = frame(base, L, legs, chain, Pfree, bore(P), butt, rightGrip, raiseToStand);
        if (fr == null) {
            st.invalidate();
            return null;
        }
        fr.qT = stock(P, butt, rightGrip);
        if (!MountPose.finiteArray(fr.qT, 3)) {
            st.invalidate();
            return null;
        }
        double[] f0 = fr.f0, r0 = fr.r0, fT = fr.fT, rT = fr.rT;

        Pose best = choose(fr);

        double[][] model = new double[n][];
        double[][] T = {
            rigid(best.R[0], fr.m, GripIK.add(fr.m, best.t)),
            rigid(best.R[1], fr.sp, GripIK.add(best.p[1], best.t)),
            rigid(best.R[2], fr.s1, GripIK.add(best.p[2], best.t)),
            rigid(best.R[3], fr.nk, GripIK.add(best.p[3], best.t))
        };
        // The head rides on the neck but gives back most of the lean, so the gaze stays level on the sights.
        double[] headRot = mul3(best.R[3], mul3(rot3(f0, -HEAD_LEVEL * best.side), rot3(r0, -HEAD_LEVEL * best.flex)));
        double[] headAt = head >= 0 && head < n ? GripIK.point(T[3], b[head][3], b[head][7], b[head][11]) : null;
        double[] Th = headAt == null ? null : rigid(headRot, GripIK.pos(b[head]), headAt);
        for (int i = 0; i < n; i++) {
            int g = group[i];
            if (g >= CARRIER && g <= NECK) {
                model[i] = GripIK.mulNew(T[g], b[i]);
            } else if (g == HEAD && Th != null) {
                model[i] = GripIK.mulNew(Th, b[i]);
            } else {
                model[i] = b[i];
            }
        }

        double kneeMin = Math.PI;
        for (int[] leg : legs) {
            double[] hip = GripIK.point(T[CARRIER], b[leg[0]][3], b[leg[0]][7], b[leg[0]][11]);
            kneeMin = Math.min(kneeMin, solveLeg(b, model, leg, hip, f0));
        }

        st.flexDeg = Math.toDegrees(best.flex);
        st.sideDeg = Math.toDegrees(best.side);
        st.twistDeg = Math.toDegrees(fr.appliedTurn);
        st.unreachedTurnDeg = Math.toDegrees(Math.abs(fr.turn - fr.appliedTurn));
        st.dropMm = -best.t[1] / CM * 10.0;
        st.forwardMm = GripIK.dot(best.t, fT) / CM * 10.0;
        st.lateralMm = GripIK.dot(best.t, rT) / CM * 10.0;
        st.residualMm = best.residual / CM * 10.0;
        st.rideMm = best.ride / CM * 10.0;
        st.farMm = best.far / CM * 10.0;
        st.asideMm = best.aside / CM * 10.0;
        st.kneeMinDeg = Math.toDegrees(kneeMin);
        if (!st.hasFiniteMetrics() || !MountPose.validPoseMatrices(model, parent)) {
            st.invalidate();
            return null;
        }
        for (int i = 0; i < n; i++) {
            driver[i] = driver[i] || body[i];
        }
        return model;
    }

    /**
     * Where the stock sits when the planted body merely turns with a weapon whose bore points along
     * `boreMount` and keeps it in the shoulder: no lean, no shift of the pelvis. MountPose lays the weapon
     * on a top support under this point. Null when the skeleton has no two legs under the spine.
     */
    static double[] restStock(double[][] base, int[] parent, int[] chain, double[] Pfree, double[] boreMount,
            double[] butt, double[] rightGrip,
            double w, double charX, double charY, double renderedAngle, State st) {
        return restStock(base, parent, chain, Pfree, boreMount, butt, rightGrip, w, charX, charY, renderedAngle, false, st);
    }

    static double[] restStock(double[][] base, int[] parent, int[] chain, double[] Pfree, double[] boreMount,
            double[] butt, double[] rightGrip,
            double w, double charX, double charY, double renderedAngle, boolean freezeAngle, State st) {
        if (st == null || chain == null || chain.length < 4
                || !Double.isFinite(w) || !Double.isFinite(charX) || !Double.isFinite(charY) || !Double.isFinite(renderedAngle)
                || !MountPose.validPoseMatrices(base, parent) || !MountPose.validModelMatrix(Pfree)
                || !MountPose.finiteArray(boreMount, 3)) {
            return null;
        }
        int[][] legs = legs(parent, chain);
        if (legs == null || chain[0] < 0 || chain[0] >= parent.length || parent[chain[0]] < 0) {
            return null;
        }
        double[] L = lock(st, w, charX, charY, renderedAngle, freezeAngle);
        if (!MountPose.validModelMatrix(L)) {
            return null;
        }
        Frame fr = frame(base, L, legs, chain, Pfree, boreMount, butt, rightGrip, false);
        if (fr == null) {
            return null;
        }
        double[] q = trunk(fr, 0.0, 0.0).q;
        return MountPose.finiteArray(q, 3) ? q : null;
    }

    /** The planted pose the trunk starts from, and the turn that takes its weapon onto the bore `boreT`. */
    private static Frame frame(double[][] base, double[] L, int[][] legs, int[] chain, double[] Pfree,
            double[] boreT, double[] butt, double[] rightGrip, boolean raiseToStand) {
        double[] freeLocked = GripIK.mulNew(L, Pfree);
        double[] up = {0.0, 1.0, 0.0};
        Frame fr = new Frame();
        fr.f0 = horizontal(bore(freeLocked), new double[] {0.0, 0.0, -1.0});
        fr.fT = horizontal(boreT, fr.f0);
        fr.r0 = GripIK.cross(up, fr.f0);
        fr.rT = GripIK.cross(up, fr.fT);
        fr.turn = FpPose.wrapSigned(azimuth(fr.fT) - azimuth(fr.f0));
        double[] kneeL = at(L, base[legs[0][1]]), kneeR = at(L, base[legs[1][1]]);
        fr.hipL = at(L, base[legs[0][0]]);
        fr.hipR = at(L, base[legs[1][0]]);
        fr.m = GripIK.scale(GripIK.add(fr.hipL, fr.hipR), 0.5);
        fr.sp = at(L, base[chain[1]]);
        fr.s1 = at(L, base[chain[2]]);
        fr.nk = at(L, base[chain[3]]);
        fr.q0 = stock(freeLocked, butt, rightGrip);
        fr.ankleL = at(L, base[legs[0][2]]);
        fr.ankleR = at(L, base[legs[1][2]]);
        double thighL = GripIK.dist(kneeL, fr.hipL), calfL = GripIK.dist(fr.ankleL, kneeL);
        double thighR = GripIK.dist(kneeR, fr.hipR), calfR = GripIK.dist(fr.ankleR, kneeR);
        double spineSpan = GripIK.dist(fr.nk, fr.m);
        if (!Double.isFinite(thighL) || !Double.isFinite(calfL) || !Double.isFinite(thighR) || !Double.isFinite(calfR)
                || !Double.isFinite(spineSpan) || !Double.isFinite(fr.turn)
                || thighL <= 1e-4 || calfL <= 1e-4 || thighR <= 1e-4 || calfR <= 1e-4 || spineSpan <= 1e-4
                || !MountPose.finiteArray(fr.q0, 3)) {
            return null;
        }
        fr.legL = thighL + calfL;
        fr.legR = thighR + calfR;
        double distL = GripIK.dist(fr.hipL, fr.ankleL);
        double distR = GripIK.dist(fr.hipR, fr.ankleR);
        fr.bentL = Math.min(fr.legL * LEG_BENT, distL * LEG_CLOSE);
        fr.bentR = Math.min(fr.legR * LEG_BENT, distR * LEG_CLOSE);
        fr.straightL = Math.max(fr.legL * LEG_STRAIGHT, distL);
        fr.straightR = Math.max(fr.legR * LEG_STRAIGHT, distR);
        fr.raiseToStand = raiseToStand;
        double[] spineVec = GripIK.sub(fr.nk, fr.m);
        double basePitch = Math.atan2(GripIK.dot(spineVec, fr.f0), Math.max(1e-6, spineVec[1]));
        // A forward-hunched aiming torso may straighten upright up to +2 deg forward, never backward.
        fr.minFlex = basePitch > Math.toRadians(6.0)
                ? Math.min(MIN_FLEX, -(basePitch - Math.toRadians(2.0))) : MIN_FLEX;
        fr.appliedTurn = Math.max(-LOCK_YAW, Math.min(LOCK_YAW, fr.turn));
        double pelvisTwist = Math.max(-MAX_PELVIS_TWIST, Math.min(MAX_PELVIS_TWIST, fr.appliedTurn * PELVIS_TWIST_SHARE));
        double restTwist = fr.appliedTurn - pelvisTwist;
        fr.twist = new double[] {pelvisTwist, restTwist * TWIST_SHARE[0], restTwist * TWIST_SHARE[1], restTwist * TWIST_SHARE[2]};
        return fr;
    }

    private static double[] at(double[] L, double[] bone) { return GripIK.point(L, bone[3], bone[7], bone[11]); }

    // ------------------------------------------------------------------ world lock of the feet

    static double[] lock(State st, double w, double x, double y, double angle) {
        return lock(st, w, x, y, angle, false);
    }

    static double[] lock(State st, double w, double x, double y, double angle, boolean freezeAngle) {
        if (!st.locked) {
            st.locked = true;
            st.lockAngle = angle;
            st.lockX = x;
            st.lockY = y;
        }
        double turned = FpPose.wrapSigned(angle - st.lockAngle);
        if (!freezeAngle && Math.abs(turned) > LOCK_YAW) {
            turned = Math.copySign(LOCK_YAW, turned);
            st.lockAngle = angle - turned;
        }
        double[] off = FpPose.worldToModel(st.lockX - x, st.lockY - y, 0.0, angle);
        double slid = Math.hypot(off[0], off[2]);
        if (slid > LOCK_SLIDE) {
            double k = LOCK_SLIDE / slid;
            st.lockX = x + (st.lockX - x) * k;
            st.lockY = y + (st.lockY - y) * k;
            off[0] *= k;
            off[2] *= k;
        }
        st.lockYawDeg = Math.toDegrees(turned);
        // A point fixed in the world turns by -turned about the vertical in the model space of the turned actor.
        double[] R = rot3(new double[] {0.0, 1.0, 0.0}, -turned * w);
        return new double[] {
            R[0], R[1], R[2], off[0] * w,
            R[3], R[4], R[5], 0.0,
            R[6], R[7], R[8], off[2] * w,
            0.0, 0.0, 0.0, 1.0
        };
    }

    // ------------------------------------------------------------------ pose law

    private static final class Frame {
        double[] f0, r0, fT, rT;
        double[] m, sp, s1, nk, q0, qT, hipL, hipR, ankleL, ankleR;
        double legL, legR, bentL, bentR, straightL, straightR, minFlex, turn, appliedTurn;
        boolean raiseToStand;
        double[] twist;
    }

    private static final class Pose {
        double flex, side;
        /** Stock offset left out of the shoulder: across the ground, and up (+) or down along the shoulder. */
        double residual, ride, far, aside;
        /** What the pelvis still has to carry after the trunk rotations: forward, right, up. */
        double nf, nr, ny;
        /** Lowest and highest pelvis shift the planted legs allow in this pose. */
        double lo, hi;
        double[] q, need, t;
        double[][] R = new double[4][];
        double[][] p = new double[4][];
    }

    /**
     * The pose is a continuous function of where the stock has to go, never a search between alternatives:
     * the hinge at the hips follows the reach and a stock below the shoulder, the side lean follows what
     * the hips cannot sway, and the pelvis carries the exact remainder inside the limits of the planted
     * legs. Height the legs do not have stays at the shoulder: the stock rides higher or lower on it.
     */
    private static Pose choose(Frame fr) {
        double reach = trunk(fr, 0.0, 0.0).nf;
        double hips = reach >= 0.0
                ? HIPS_FWD * Math.tanh(HIPS_FWD_SHARE * reach / HIPS_FWD)
                : -HIPS_BACK * Math.tanh(HIPS_BACK_SHARE * -reach / HIPS_BACK);
        double flex = flexFor(fr, hips);
        flex = lowerFor(fr, flex);
        flex = raiseFor(fr, flex);
        double side = sideFor(fr, flex);
        Pose o = trunk(fr, flex, side);
        settle(fr, o);
        return o;
    }

    /**
     * A stock below the shoulder is met by hinging further at the hips while they move back under the
     * weight, together with the knees. The hinge grows smoothly with the missing height towards the one
     * that takes the hips all the way back, so it never jumps and never races the aim.
     */
    private static double lowerFor(Frame fr, double flex) {
        double low = -trunk(fr, flex, 0.0).ny;
        if (low <= 0.0) {
            return flex;
        }
        double most = flexFor(fr, -MAX_BACK);
        return most <= flex ? flex : flex + (most - flex) * Math.tanh(low / LOW_EASE);
    }

    /**
     * A stock above a hunched aiming shoulder is met by smoothly straightening the trunk toward upright
     * (bounded by fr.minFlex so the torso never leans backward).
     */
    private static double raiseFor(Frame fr, double flex) {
        double high = trunk(fr, flex, 0.0).ny;
        if (high <= 0.0) {
            return flex;
        }
        double least = Math.max(fr.minFlex, flexFor(fr, MAX_FWD));
        return least >= flex ? flex : flex + (least - flex) * Math.tanh(high / LOW_EASE);
    }

    /** Hip hinge that leaves `hips` of the reach to the pelvis; the reach only shrinks as the hinge closes. */
    private static double flexFor(Frame fr, double hips) {
        double lo = fr.minFlex, hi = MAX_FLEX;
        if (trunk(fr, lo, 0.0).nf <= hips) {
            return lo;
        }
        if (trunk(fr, hi, 0.0).nf >= hips) {
            return hi;
        }
        for (int i = 0; i < 48; i++) {
            double mid = 0.5 * (lo + hi);
            if (trunk(fr, mid, 0.0).nf > hips) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        return 0.5 * (lo + hi);
    }

    /**
     * Side lean: strictly convex in the lean (its effect on the shoulder is first order in both directions),
     * so the minimum is unique and moves continuously with the weapon.
     */
    private static double sideFor(Frame fr, double flex) {
        double lo = -MAX_SIDE, hi = MAX_SIDE;
        double g = 0.5 * (Math.sqrt(5.0) - 1.0);
        double x1 = hi - g * (hi - lo), x2 = lo + g * (hi - lo);
        double c1 = sideCost(fr, flex, x1), c2 = sideCost(fr, flex, x2);
        for (int i = 0; i < 60; i++) {
            if (c1 <= c2) {
                hi = x2;
                x2 = x1;
                c2 = c1;
                x1 = hi - g * (hi - lo);
                c1 = sideCost(fr, flex, x1);
            } else {
                lo = x1;
                x1 = x2;
                c1 = c2;
                x2 = lo + g * (hi - lo);
                c2 = sideCost(fr, flex, x2);
            }
        }
        return 0.5 * (lo + hi);
    }

    private static double sideCost(Frame fr, double flex, double side) {
        Pose o = trunk(fr, flex, side);
        double wide = Math.max(0.0, Math.abs(o.nr) - SWAY);
        return sq(side / SIDE_EASE) + sq(o.nr / SWAY_EASE) + sq(wide / LEAN_HARD);
    }

    /** Trunk rotations for a flex and a side lean, and the stock offset they leave to the pelvis. */
    private static Pose trunk(Frame fr, double flex, double side) {
        Pose o = new Pose();
        o.flex = flex;
        o.side = side;
        double[] up = {0.0, 1.0, 0.0};
        double[] R = null;
        for (int k = 0; k < 4; k++) {
            // Joint rotation in its own frame: flex first, then side lean, then twist about the long axis.
            double[] d = mul3(rot3(up, fr.twist[k]), mul3(rot3(fr.f0, side * SIDE_SHARE[k]), rot3(fr.r0, flex * FLEX_SHARE[k])));
            R = k == 0 ? d : mul3(R, d);
            o.R[k] = R;
        }
        o.p[0] = fr.m;
        o.p[1] = GripIK.add(o.p[0], app3(o.R[0], GripIK.sub(fr.sp, fr.m)));
        o.p[2] = GripIK.add(o.p[1], app3(o.R[1], GripIK.sub(fr.s1, fr.sp)));
        o.p[3] = GripIK.add(o.p[2], app3(o.R[2], GripIK.sub(fr.nk, fr.s1)));
        o.q = GripIK.add(o.p[3], app3(o.R[3], GripIK.sub(fr.q0, fr.nk)));
        if (fr.qT != null) {
            o.need = GripIK.sub(fr.qT, o.q);
            o.nf = GripIK.dot(o.need, fr.fT);
            o.nr = GripIK.dot(o.need, fr.rT);
            o.ny = o.need[1];
        }
        return o;
    }

    /** Pelvis shift: the exact remainder, as far as the planted legs let it go. */
    private static void settle(Frame fr, Pose o) {
        double tf = Math.max(-MAX_BACK, Math.min(MAX_FWD, o.nf));
        double tr = Math.max(-MAX_LATERAL, Math.min(MAX_LATERAL, o.nr));
        double[] flat = GripIK.add(GripIK.scale(fr.fT, tf), GripIK.scale(fr.rT, tr));
        double[] hipL = GripIK.add(GripIK.add(fr.m, app3(o.R[0], GripIK.sub(fr.hipL, fr.m))), flat);
        double[] hipR = GripIK.add(GripIK.add(fr.m, app3(o.R[0], GripIK.sub(fr.hipR, fr.m))), flat);
        // The planted feet bound the height: no knee past its bend, and above all no leg stretched.
        double lo = Math.min(0.0, Math.max(-MAX_DROP, Math.max(bentHeight(hipL, fr.ankleL, fr.bentL), bentHeight(hipR, fr.ankleR, fr.bentR))));
        double riseCap = fr.raiseToStand ? Math.max(MAX_RISE, Math.max(fr.legL, fr.legR)) : MAX_RISE;
        double hi = Math.min(riseCap, Math.min(straightHeight(hipL, fr.ankleL, fr.straightL), straightHeight(hipR, fr.ankleR, fr.straightR)));
        lo = Math.min(lo, hi);
        double ty = Math.min(Math.max(o.ny, lo), hi);
        o.lo = lo;
        o.hi = hi;
        o.t = new double[] {flat[0], ty, flat[2]};
        o.residual = Math.hypot(o.need[0] - flat[0], o.need[2] - flat[2]);
        o.ride = o.ny - ty;
        o.far = o.nf - tf;
        o.aside = o.nr - tr;
    }

    /** Lowest carrier shift that still keeps the hip at least `min` from the ankle. */
    private static double bentHeight(double[] hip, double[] ankle, double min) {
        double flat = Math.hypot(hip[0] - ankle[0], hip[2] - ankle[2]);
        return flat >= min ? Double.NEGATIVE_INFINITY : ankle[1] + Math.sqrt(min * min - flat * flat) - hip[1];
    }

    /** Highest carrier shift before the leg would have to stretch past its straight limit `max`. */
    private static double straightHeight(double[] hip, double[] ankle, double max) {
        double flat = Math.hypot(hip[0] - ankle[0], hip[2] - ankle[2]);
        return ankle[1] + Math.sqrt(Math.max(0.0, max * max - flat * flat)) - hip[1];
    }

    // ------------------------------------------------------------------ legs

    /** Two-bone IK from the moved hip to the unmoved ankle; returns the interior knee angle. */
    private static double solveLeg(double[][] b, double[][] model, int[] leg, double[] hip, double[] forward) {
        double[] hip0 = GripIK.pos(b[leg[0]]);
        double[] knee0 = GripIK.pos(b[leg[1]]);
        double[] ankle = GripIK.pos(b[leg[2]]);
        double l1 = GripIK.dist(knee0, hip0), l2 = GripIK.dist(ankle, knee0);
        double[] axis0 = GripIK.normalize(GripIK.sub(ankle, hip0));
        double[] bend0 = GripIK.sub(GripIK.sub(knee0, hip0), GripIK.scale(axis0, GripIK.dot(GripIK.sub(knee0, hip0), axis0)));
        if (GripIK.norm(bend0) < 1e-6) {
            bend0 = GripIK.sub(forward, GripIK.scale(axis0, GripIK.dot(forward, axis0)));
        }
        bend0 = GripIK.normalize(bend0);
        if (GripIK.dist(hip, hip0) < 1e-12) {
            return interior(hip0, knee0, ankle);
        }
        double[] toAnkle = GripIK.sub(ankle, hip);
        double d = Math.max(Math.abs(l1 - l2) + 1e-6, Math.min(l1 + l2 - 1e-9, GripIK.norm(toAnkle)));
        double[] axis = GripIK.normalize(toAnkle);
        double[] bend = GripIK.sub(bend0, GripIK.scale(axis, GripIK.dot(bend0, axis)));
        bend = GripIK.norm(bend) < 1e-6 ? bend0 : GripIK.normalize(bend);
        double along = (l1 * l1 - l2 * l2 + d * d) / (2.0 * d);
        double out = Math.sqrt(Math.max(0.0, l1 * l1 - along * along));
        double[] knee = GripIK.add(hip, GripIK.add(GripIK.scale(axis, along), GripIK.scale(bend, out)));
        // The ankle stays exactly where the foot is even when the hip asks for more than the leg has.
        double[] foot = GripIK.add(hip, GripIK.scale(axis, d));
        if (GripIK.dist(foot, ankle) > 1e-9) {
            double[] slip = GripIK.sub(ankle, foot);
            hip = GripIK.add(hip, slip);
            knee = GripIK.add(knee, slip);
        }
        double[] hinge0 = GripIK.normalize(GripIK.cross(axis0, bend0));
        double[] hinge = GripIK.normalize(GripIK.cross(axis, bend));
        double[] thighTurn = turn(GripIK.sub(knee0, hip0), hinge0, GripIK.sub(knee, hip), hinge);
        double[] calfTurn = turn(GripIK.sub(ankle, knee0), hinge0, GripIK.sub(ankle, knee), hinge);
        model[leg[0]] = GripIK.mulNew(rigid(thighTurn, hip0, hip), b[leg[0]]);
        model[leg[1]] = GripIK.mulNew(rigid(calfTurn, knee0, knee), b[leg[1]]);
        return interior(hip, knee, ankle);
    }

    /** Rotation taking the frame (direction a, hinge ha) onto (direction c, hinge hc). */
    private static double[] turn(double[] a, double[] ha, double[] c, double[] hc) {
        double[] x0 = GripIK.normalize(a), x1 = GripIK.normalize(c);
        double[] z0 = GripIK.normalize(GripIK.cross(x0, ha)), z1 = GripIK.normalize(GripIK.cross(x1, hc));
        double[] y0 = GripIK.cross(z0, x0), y1 = GripIK.cross(z1, x1);
        double[] R = new double[9];
        for (int i = 0; i < 3; i++) {
            for (int j = 0; j < 3; j++) {
                R[i * 3 + j] = x1[i] * x0[j] + y1[i] * y0[j] + z1[i] * z0[j];
            }
        }
        return R;
    }

    private static double interior(double[] hip, double[] knee, double[] ankle) {
        double[] a = GripIK.sub(hip, knee), c = GripIK.sub(ankle, knee);
        double den = GripIK.norm(a) * GripIK.norm(c);
        return den < 1e-12 ? Math.PI : Math.acos(Math.max(-1.0, Math.min(1.0, GripIK.dot(a, c) / den)));
    }

    static double baseKneeMinDeg(double[][] base, int[][] legs) {
        if (legs == null) return 0.0;
        double min = Math.PI;
        for (int[] leg : legs) {
            min = Math.min(min, interior(GripIK.pos(base[leg[0]]), GripIK.pos(base[leg[1]]), GripIK.pos(base[leg[2]])));
        }
        return Math.toDegrees(min);
    }

    // ------------------------------------------------------------------ skeleton groups

    private static int[] groups(int[] parent, int[] chain, int head, int[][] legs, int root) {
        int n = parent.length;
        int[] group = new int[n];
        for (int i = 0; i < n; i++) {
            int g = NONE;
            for (int j = i; j >= 0 && g == NONE; j = parent[j]) {
                if (j == head) {
                    g = HEAD;
                } else if (j == chain[3]) {
                    g = NECK;
                } else if (j == chain[2]) {
                    g = CHEST;
                } else if (j == legs[0][0] || j == legs[1][0]) {
                    g = LEG;
                } else if (j == chain[1]) {
                    g = SPINE;
                } else if (j == chain[0]) {
                    g = CARRIER;
                } else if (j == root) {
                    // Bip01 itself rides with the pelvis; its other children (the props) are the caller's.
                    g = i == root ? CARRIER : NONE;
                    break;
                }
            }
            group[i] = g;
        }
        return group;
    }

    private static boolean under(int[] parent, int bone, int root) {
        for (int j = bone; j >= 0; j = parent[j]) {
            if (j == root) {
                return true;
            }
        }
        return false;
    }

    // ------------------------------------------------------------------ small maths

    private static double[] bore(double[] prop) { return new double[] {prop[1], prop[5], prop[9]}; }

    private static double[] horizontal(double[] v, double[] fallback) {
        double len = Math.hypot(v[0], v[2]);
        return len < 1e-6 ? fallback : new double[] {v[0] / len, 0.0, v[2] / len};
    }

    /** Heading about the vertical; grows with a right-handed turn about +Y (model forward is -Z). */
    private static double azimuth(double[] f) { return Math.atan2(-f[0], -f[2]); }

    static double[] stock(double[] prop, double[] butt, double[] rightGrip) {
        if (butt != null) {
            return GripIK.point(prop, butt[0], butt[1], butt[2]);
        }
        double[] grip = GripIK.point(prop, rightGrip[0], rightGrip[1], rightGrip[2]);
        return GripIK.sub(grip, GripIK.scale(GripIK.normalize(bore(prop)), 16.0 * CM));
    }

    private static double sq(double v) { return v * v; }

    /** Right-handed rotation about a unit axis, row-major 3x3. */
    static double[] rot3(double[] a, double angle) {
        double c = Math.cos(angle), s = Math.sin(angle), k = 1.0 - c;
        return new double[] {
            c + a[0] * a[0] * k, a[0] * a[1] * k - a[2] * s, a[0] * a[2] * k + a[1] * s,
            a[1] * a[0] * k + a[2] * s, c + a[1] * a[1] * k, a[1] * a[2] * k - a[0] * s,
            a[2] * a[0] * k - a[1] * s, a[2] * a[1] * k + a[0] * s, c + a[2] * a[2] * k
        };
    }

    static double[] mul3(double[] a, double[] b) {
        double[] o = new double[9];
        for (int i = 0; i < 3; i++) {
            for (int j = 0; j < 3; j++) {
                o[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j];
            }
        }
        return o;
    }

    static double[] app3(double[] R, double[] v) {
        return new double[] {
            R[0] * v[0] + R[1] * v[1] + R[2] * v[2],
            R[3] * v[0] + R[4] * v[1] + R[5] * v[2],
            R[6] * v[0] + R[7] * v[1] + R[8] * v[2]
        };
    }

    /** Rigid transform turning by R about `from` and carrying `from` to `to`. */
    static double[] rigid(double[] R, double[] from, double[] to) {
        double[] rf = app3(R, from);
        return new double[] {
            R[0], R[1], R[2], to[0] - rf[0],
            R[3], R[4], R[5], to[1] - rf[1],
            R[6], R[7], R[8], to[2] - rf[2],
            0.0, 0.0, 0.0, 1.0
        };
    }
}
