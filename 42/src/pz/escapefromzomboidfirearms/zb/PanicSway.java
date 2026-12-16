package pz.escapefromzomboidfirearms.zb;

import java.util.WeakHashMap;
import me.zed_0xff.zombie_buddy.Exposer;
import se.krka.kahlua.vm.KahluaTable;
import zombie.Lua.LuaManager;
import zombie.characters.IsoPlayer;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.inventory.InventoryItem;

/** Local shooter's moodles to a frozen frame of visible/physical aim. */
@Exposer.LuaClass
public final class PanicSway {
    public record Sample(double yawDegrees, double pitchDegrees, double multiplier, int stress, int panic, long frame,
                         double handRightMetres, double handUpMetres) { }
    public static final Sample ZERO = new Sample(0, 0, 0, 0, 0, Long.MIN_VALUE, 0, 0);
    private static final WeakHashMap<IsoPlayer, Local> players = new WeakHashMap<>();
    private static boolean failed;
    public static long errors;
    private static final class Local {
        final TarkovHandling.PanicMotion motion = new TarkovHandling.PanicMotion();
        Sample sample = ZERO;
        InventoryItem item;
        FpPose.Request pose;
        long steps, poseAt;
        double driftRight, driftUp, tremorRight, tremorUp;
        double rightRad, upRad, poseYawDeg, posePitchDeg;
        boolean visualActive;
    }
    private static final double[] ZERO_DECOMPOSED = {0, 0, 0, 0};
    private static final double[] ZERO_ANGLES = {0, 0};
    private PanicSway() { }
    public static void update(IsoPlayer p, int stress, int panic, double strength, boolean on, double dt) {
        updateHands(p, stress, panic, strength, on, dt, 100, 100);
    }
    public static void updateHands(IsoPlayer p, int stress, int panic, double strength, boolean on, double dt,
                                   double driftPercent, double tremorPercent) {
        FpAimRing.restoreIsoReticle();
        if (p == null) return;
        if (failed || !on || !p.isLocalPlayer() || p.isDead()) { players.remove(p); return; }
        if (stress < 0 || stress > 4 || panic < 0 || panic > 4 || !Double.isFinite(strength) || strength < 0 || strength > 2
                || !Double.isFinite(dt) || dt < 0 || dt > 1
                || !Double.isFinite(driftPercent) || !Double.isFinite(tremorPercent)) return;
        double dp = Math.max(0, Math.min(100, driftPercent));
        double tp = Math.max(0, Math.min(100, tremorPercent));
        Local local = players.computeIfAbsent(p, k -> new Local());
        local.visualActive = dp > 0 || tp > 0;
        long frame = FpRecoil.worldFrame();
        if (local.sample.frame == frame) return;
        var offset = local.motion.advance(dt, stress, panic, strength, dp / 100.0, tp / 100.0);
        local.sample = new Sample(offset.yawDegrees(), offset.pitchDegrees(), offset.multiplier(), stress, panic, frame,
                offset.handRightMetres(), offset.handUpMetres());
        local.driftRight = local.motion.driftRightMetres();
        local.driftUp = local.motion.driftUpMetres();
        local.tremorRight = local.motion.tremorRightMetres();
        local.tremorUp = local.motion.tremorUpMetres();
        if (local.visualActive) {
            double[] ang = TarkovHandling.PanicMotion.unbracedAnglesRad(
                    local.driftRight, local.driftUp, local.tremorRight, local.tremorUp);
            local.rightRad = ang[0];
            local.upRad = ang[1];
        } else {
            local.rightRad = 0;
            local.upRad = 0;
            local.poseYawDeg = 0;
            local.posePitchDeg = 0;
        }
        local.item = p.getPrimaryHandItem(); local.steps++;
    }
    /** Read only, in degrees: no dt, moodle changes, pose writes or second step. */
    public static Sample sample(IsoPlayer p) {
        Local local = p == null ? null : players.get(p);
        return local != null && p.isLocalPlayer() && !p.isDead() && p.getPrimaryHandItem() == local.item
                && FpPose.freshFrame(local.sample.frame, FpRecoil.worldFrame()) ? local.sample : ZERO;
    }
    /** True while the local shooter has PanicSway enabled with at least one non-zero slider. */
    public static boolean visualActive(IsoPlayer p) {
        Local local = p == null ? null : players.get(p);
        return local != null && local.visualActive && p.isLocalPlayer() && !p.isDead();
    }
    /** Fresh {driftRight, driftUp, tremorRight, tremorUp} in metres, or zeros when inactive. */
    public static double[] decomposedMetres(IsoPlayer p) {
        Local local = p == null ? null : players.get(p);
        if (local == null || !local.visualActive || sample(p) == ZERO) return ZERO_DECOMPOSED;
        return new double[] {local.driftRight, local.driftUp, local.tremorRight, local.tremorUp};
    }
    /** Fresh unbraced {rightRadians, upRadians} for hip, third-person, and isometric views; zeros during weapon actions. */
    public static double[] unbracedAnglesRad(IsoPlayer p) {
        Local local = p == null ? null : players.get(p);
        if (local == null || !local.visualActive || sample(p) == ZERO
                || (ViewpointBridge.state() == 0 && !ShotOwner.isometricBallistics(p))
                || OldPointCompat.overhead() || MountPose.activeWeight(p) > 0.5
                || FpAimRing.isWeaponOrReloadAction(p)) {
            return ZERO_ANGLES;
        }
        return new double[] {local.rightRad, local.upRad};
    }
    /** Rotate a B4 metric direction (x east, y up, z south) by shooter-local {rightRad, upRad}. */
    public static TarkovBallistics.Vec3 turnMetric(TarkovBallistics.Vec3 dir, double rightRad, double upRad) {
        if (dir == null || (rightRad == 0 && upRad == 0)) return dir;
        double h = Math.hypot(dir.x(), dir.z());
        double rx = h > 1e-6 ? -dir.z() / h : 0.0;
        double rz = h > 1e-6 ? dir.x() / h : 1.0;
        TarkovBallistics.Vec3 right = new TarkovBallistics.Vec3((float) rx, 0f, (float) rz);
        TarkovBallistics.Vec3 localUp = right.cross(dir).unit();
        TarkovBallistics.Vec3 pitched = dir.times((float) Math.cos(upRad))
                .plus(localUp.times((float) Math.sin(upRad))).unit();
        double cy = Math.cos(rightRad), sy = Math.sin(rightRad);
        return new TarkovBallistics.Vec3(
                (float) (pitched.x() * cy - pitched.z() * sy),
                pitched.y(),
                (float) (pitched.x() * sy + pitched.z() * cy)).unit();
    }
    public static KahluaTable snapshot(IsoPlayer p) {
        Sample s = sample(p);
        KahluaTable out = LuaManager.platform.newTable();
        out.rawset("yaw", s.yawDegrees); out.rawset("pitch", s.pitchDegrees); out.rawset("multiplier", s.multiplier);
        out.rawset("handRightMetres", s.handRightMetres); out.rawset("handUpMetres", s.handUpMetres);
        out.rawset("stress", (double)s.stress); out.rawset("panic", (double)s.panic); out.rawset("frame", (double)s.frame);
        Local local = p == null ? null : players.get(p);
        out.rawset("steps", local == null ? 0.0 : (double)local.steps);
        boolean activeSample = local != null && s != ZERO;
        out.rawset("poseYaw", activeSample ? local.poseYawDeg : 0.0);
        out.rawset("posePitch", activeSample ? local.posePitchDeg : 0.0);
        if (p != null) {
            var controller=p.getBallisticsController();
            if (controller!=null) {
                var direction=controller.getMuzzleDirection();
                out.rawset("nativeX", (double)direction.x);out.rawset("nativeY", (double)direction.y);out.rawset("nativeZ", (double)direction.z);
            }
        }
        return out;
    }
    public static void reset() { FpAimRing.restoreIsoReticle(); players.clear(); }
    public static void off(IsoPlayer p) { FpAimRing.restoreIsoReticle(); players.remove(p); }

    /** Called after final own poses. FP consumes sample() in its pose owner.
     * Third-person and isometric views rotate the trigger arm, weapon prop, and engaged support hand
     * around the shoulder midpoint by the same drift and postural tremor signal.
     */
    public static void onModel(Object self) {
        if (failed) return;
        if (AnimOptOut.blocks(self)) return; // The stress sway of the arms belongs to vanilla/other mods
        try { apply(self); }
        catch (Throwable failure) {
            failed=true;players.clear();errors++;
            System.out.println("[TW-PANIC-SWAY] pose off: "+failure);
        }
    }
    private static void apply(Object self) {
        // The held-weapon test before the reflective camera-state read (every player and animal AnimationPlayer).
        if (!(self instanceof AnimationPlayer ap) || ap.parentPlayer != null
                || !(ap.getIsoGameCharacter() instanceof IsoPlayer p)) return;
        Local local = players.get(p);
        if (!(p.getPrimaryHandItem() instanceof zombie.inventory.types.HandWeapon heldWeapon)
                || !heldWeapon.isRanged() || !heldWeapon.getFullType().startsWith("EscapeFromZomboidFirearms.")
                || ViewpointBridge.state() == 1 || OldPointCompat.overhead()
                || MountPose.activeWeight(p) > 0.5 || FpAimRing.isWeaponOrReloadAction(p)) {
            if (local != null) { local.poseAt = 0; local.poseYawDeg = 0; local.posePitchDeg = 0; }
            return;
        }
        double[] ang = unbracedAnglesRad(p);
        double rightRad = ang[0], upRad = ang[1];
        if (rightRad == 0 && upRad == 0) {
            if (local != null) { local.poseAt = 0; local.poseYawDeg = 0; local.posePitchDeg = 0; }
            return;
        }
        var held = p.primaryHandModel;
        var sd = ap.getSkinningData();
        if (local == null || held == null || held.animPlayer != ap || sd == null
                || ap.boneTransforms == null || FpPose.bodyState(p)) {
            if (local != null) { local.poseAt = 0; local.poseYawDeg = 0; local.posePitchDeg = 0; }
            return;
        }
        FpPose.Skeleton s = FpPose.skeleton(sd, Math.min(ap.boneTransforms.length, ap.getModelTransformsCount()));
        int prop = held.parentBone;
        if (s == null || prop < 0 || prop >= s.n || s.parent[prop] < 0) return;
        if (local.pose == null || local.pose.item != p.getPrimaryHandItem()) {
            local.pose = new FpPose.Request(heldWeapon, LuaManager.platform.newTable());
            local.pose.mode = "tp/iso panic";
        }
        long now = System.nanoTime();
        boolean fresh = local.poseAt == 0 || now - local.poseAt > 250_000_000L;
        double armDt = fresh ? 0 : Math.min(GripIK.ARM_DT_MAX, Math.max(0, (now - local.poseAt) * 1e-9));
        local.poseAt = now;

        double[][] model = new double[s.n][];
        for (int i = 0; i < s.n; i++) model[i] = GripIK.read(ap.getModelTransformAt(i), new double[16]);
        double[] pivot = GripIK.lerp(GripIK.pos(model[s.lc]), GripIK.pos(model[s.rc]), .5);
        Double vpYaw = ViewpointBridge.state() == 2 ? ViewpointBridge.lookYaw() : null;
        double lookYaw = vpYaw != null ? vpYaw : p.getLookAngleRadians();
        double[] heading = FpPose.lookModel(lookYaw, 0, ap.getRenderedAngle());
        double[] up = {0, 1, 0};
        double[] pitchAxis = GripIK.cross(heading, up);
        // Positive model yaw takes lookModel(yaw) toward lookModel(yaw + delta), like turnMetric.
        double[] turn = GripIK.mulNew(GripIK.rigid(up, rightRad, pivot),
                GripIK.rigid(pitchAxis, upRad, pivot));

        double[][] torso = p.isFemale() ? GripIK.TORSO_F : GripIK.TORSO_M;
        double[] rightTarget = GripIK.mulNew(turn, model[s.rh]);
        double[][] right = FpPose.arm(model, s, s.rc, s.rua, s.rfa, rightTarget,
                null, torso, local.pose, 1, fresh, armDt);
        ArmNatural.solved(p, 1, right[4]);
        double[] weapon = GrenadeThrowPose.attach(right[3], model[s.rh], model[prop]);

        // Keep an engaged support hand locked onto the swayed weapon without pulling a free off-hand arm.
        double[] leftGoal = null;
        double[] e = GripIK.expected.get(ap);
        if (e != null && e.length >= 17 && (int) e[6] == s.lh && (int) e[7] == prop) {
            double[] cs = GripIK.columnScales(model[s.lh]);
            double[] onWeapon = {
                e[8] * cs[0], e[9] * cs[1], e[10] * cs[2], e[0],
                e[11] * cs[0], e[12] * cs[1], e[13] * cs[2], e[1],
                e[14] * cs[0], e[15] * cs[1], e[16] * cs[2], e[2],
                0, 0, 0, 1
            };
            leftGoal = GripIK.mulNew(weapon, onWeapon);
        } else if ((p.getSecondaryHandItem() == null || p.getSecondaryHandItem() == heldWeapon)
                && (heldWeapon.isTwoHandWeapon()
                || GripIK.dist(GripIK.pos(model[s.lh]), GripIK.pos(model[s.rh])) < 14 * GripIK.CM)) {
            leftGoal = GripIK.mulNew(weapon, GripIK.mulNew(GripIK.inverse(model[prop]), model[s.lh]));
        }

        double[][] next = new double[s.n][];
        boolean[] driver = new boolean[s.n];
        if (leftGoal != null) {
            double[][] left = FpPose.arm(model, s, s.lc, s.ua, s.fa, leftGoal,
                    null, torso, local.pose, 0, fresh, armDt);
            ArmNatural.solved(p, 0, left[4]);
            next[s.lc] = left[0]; driver[s.lc] = true;
            next[s.ua] = left[1]; driver[s.ua] = true;
            next[s.fa] = left[2]; driver[s.fa] = true;
            next[s.lh] = left[3]; driver[s.lh] = true;
        }
        next[s.rc] = right[0]; driver[s.rc] = true;
        next[s.rua] = right[1]; driver[s.rua] = true;
        next[s.rfa] = right[2]; driver[s.rfa] = true;
        next[s.rh] = right[3]; driver[s.rh] = true;
        next[prop] = weapon; driver[prop] = true;
        FpPose.write(ap, s, model, next, driver);
        local.poseYawDeg = Math.toDegrees(rightRad);
        local.posePitchDeg = Math.toDegrees(upRad);
    }
}
