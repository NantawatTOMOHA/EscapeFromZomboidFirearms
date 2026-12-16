package pz.escapefromzomboidfirearms.zb;

import zombie.characters.IsoGameCharacter;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.animation.AnimationTrack;

/**
 * Runtime reload, magazine-clearance, charging-handle rack, and sling-equip guards.
 *
 * Isolates magazine well-clearance blending, drum/box torso clearance, exact charging-handle
 * targeting without wrist inversion, and support-hand release during shoulder-sling transitions
 * so GripIK stays concise and backward compatible with existing pose hooks.
 */
final class ReloadRackFix {
    // Keep the magazine anchored to the weapon's own well frame while extracting/seating
    // (MAG_CLEAR_NEAR) before blending to the body-space pouch trajectory (MAG_CLEAR_FAR).
    static final double MAG_CLEAR_NEAR = 8.0 * GripIK.CM;
    static final double MAG_CLEAR_FAR = 24.0 * GripIK.CM;
    static final double MAG_HOLD_NEAR = 1.0 * GripIK.CM;
    static final double MAG_HOLD_FAR = 8.0 * GripIK.CM;
    static final double RACK_MAX_WRIST_BEND_RAD = Math.toRadians(55.0);
    static final double RACK_MAX_SHIFT = 32.0 * GripIK.CM;

    private static final ThreadLocal<Double> LAST_WM = ThreadLocal.withInitial(() -> 0.0);

    private ReloadRackFix() { }

    static double lastWm() {
        return LAST_WM.get();
    }

    /**
     * Smooth 1..0 carry-pose scale during back-sling attach/detach transitions so GripIK releases
     * high-ready, low-lift, butt seating, and body-push without hijacking back-sling animations
     * while leaving handgun holster draw/stow untouched.
     */
    static double slingCarryScale(IsoGameCharacter c, AnimationPlayer ap) {
        if (c == null) return 1.0;
        try {
            String act = c.getVariableString("PerformingAction");
            String slot = c.getVariableString("AttachAnim");
            String sling = c.getVariableString("TWEquipSling");
            if (("AttachItem".equals(act) || "DetachItem".equals(act))
                    && ("back".equalsIgnoreCase(slot) || (sling != null && !sling.isEmpty()))) {
                return 0.0;
            }
            if (ap != null && ap.getMultiTrack() != null) {
                double maxW = 0.0;
                for (AnimationTrack t : ap.getMultiTrack().getTracks()) {
                    if (t == null || t.getClip() == null || t.getClip().name == null) continue;
                    float bw = t.getBlendWeight();
                    if (bw <= 0.01f) continue;
                    String cn = t.getClip().name;
                    if (cn.contains("Equip_Rifle_Back") || cn.contains("TW_Sling_") || cn.contains("Sling_Back")) {
                        maxW = Math.max(maxW, Math.min(1.0, bw));
                    }
                }
                if (maxW > 0.0) {
                    return Math.max(0.0, 1.0 - maxW);
                }
            }
        } catch (Throwable ignored) {
            return 1.0;
        }
        return 1.0;
    }

    /**
     * Scales support-hand foregrip contact weight during actions where the clip itself owns
     * support-hand release (back-sling attach/detach, quick-drop after release, tactical switch,
     * stock folding). Prevents GripIK from pulling the left arm upward into a sling sky-salute.
     */
    static double supportContactScale(IsoGameCharacter c, AnimationPlayer ap) {
        if (c == null) return 1.0;
        try {
            String act = c.getVariableString("PerformingAction");
            if ("AttachItem".equals(act) || "DetachItem".equals(act)) {
                return 0.0;
            }
            if (c.getVariableBoolean("TWStockFolding") || c.getVariableBoolean("TWTacticalSwitching")
                    || c.getVariableBoolean("TWJamInspecting")) {
                return 0.0;
            }
            if (ap != null && ap.getMultiTrack() != null) {
                for (AnimationTrack t : ap.getMultiTrack().getTracks()) {
                    if (t == null || t.getClip() == null || t.getClip().name == null) continue;
                    float bw = t.getBlendWeight();
                    if (bw <= 0.05f) continue;
                    String cn = t.getClip().name;
                    if (cn.contains("Equip_Rifle_Back") || cn.contains("TW_Sling_") || cn.contains("Sling_Back")
                            || cn.contains("StockFold") || cn.contains("TacticalSwitch")
                            || cn.contains("JamInspect")) {
                        return Math.max(0.0, 1.0 - Math.min(1.0, bw * 1.5));
                    }
                    if (cn.contains("_Drop") && !cn.contains("MagStyle_Pkm") && t.getCurrentTimeFraction() > 0.22f) {
                        double dropFade = GripIK.smooth((t.getCurrentTimeFraction() - 0.22) / 0.15);
                        return Math.max(0.0, 1.0 - dropFade * Math.min(1.0, bw));
                    }
                }
            }
        } catch (Throwable ignored) {
            return 1.0;
        }
        return 1.0;
    }

    /**
     * Mode 2 magazine and support-hand transfer with magwell-depth anchoring and drum/box clearance.
     * Preserves all existing Mode 2 contract indices (0..39) and optionally reads radial torso
     * clearance radius at mg[40] (model units) for wide drums and belt-fed ammunition boxes.
     */
    static double[] applyMagMode2(IsoGameCharacter c, double[] mg, double[] P0, double[] Pn,
                                  double[] C2, double[] HL, double[] goal) {
        LAST_WM.set(0.0);
        if (mg == null || mg[0] != 2 || mg.length < 31) return null;
        double[] own = GripIK.rows(mg, 1);
        double[] ref = GripIK.rows(mg, 13);
        double[] X2 = GripIK.mulNew(GripIK.inverse(P0), C2);
        boolean anchoredCheck = mg.length >= 39 && mg[38] > 0.5;
        double travel = GripIK.dist(GripIK.pos(X2), GripIK.pos(ref));
        double ww = anchoredCheck ? 1.0 : GripIK.smooth((MAG_CLEAR_FAR - travel) / (MAG_CLEAR_FAR - MAG_CLEAR_NEAR));
        double[] anchored = GripIK.mulNew(Pn, GripIK.mulNew(own, GripIK.mulNew(GripIK.inverse(ref), X2)));
        double[] magWorld = C2.clone();
        GripIK.setPos(magWorld, GripIK.lerp(GripIK.pos(C2), GripIK.pos(anchored), ww));
        double dropBias = mg.length >= 38 && mg[37] > 0 ? mg[37] : 0.0;
        if (dropBias > 0) {
            magWorld[11] -= dropBias * (1.0 - ww);
        }
        // Wide drum / belt-box clearance when travelling between the well and rig pouch:
        // shift gently forward (-Z in character model space) and outward (+X) proportional to (1 - ww).
        double wideClear = mg.length >= 41 && mg[40] > 0 ? mg[40] : 0.0;
        if (wideClear > 0 && ww < 0.999) {
            double k = Math.sin(Math.PI * Math.max(0.0, Math.min(1.0, 1.0 - ww)));
            double fwdPush = wideClear * (0.65 * (1.0 - ww) + 0.35 * k);
            double latPush = wideClear * 0.40 * k;
            magWorld[3] += latPush;
            magWorld[11] -= fwdPush;
        }
        GripIK.setRotation(magWorld, GripIK.slerp(GripIK.unitRotation(C2), GripIK.unitRotation(anchored), ww),
                GripIK.columnScales(C2));

        double dGrip = GripIK.dist(GripIK.pos(HL), GripIK.point(C2, mg[25], mg[26], mg[27]));
        double dSlap = GripIK.dist(GripIK.pos(HL), GripIK.point(C2, mg[28], mg[29], mg[30]));
        double wm = GripIK.smooth((MAG_HOLD_FAR - Math.min(dGrip, dSlap)) / (MAG_HOLD_FAR - MAG_HOLD_NEAR));
        LAST_WM.set(wm);
        if (wm > 0) {
            double[] onRef = GripIK.mulNew(GripIK.inverse(C2), HL);
            if (mg.length >= 37) {
                double t = dGrip + dSlap > 1e-9 ? dGrip / (dGrip + dSlap) : 0.0;
                onRef[3] += mg[31] + (mg[34] - mg[31]) * t;
                onRef[7] += mg[32] + (mg[35] - mg[32]) * t;
                onRef[11] += mg[33] + (mg[36] - mg[33]) * t;
            }
            double[] onMag = GripIK.mulNew(magWorld, onRef);
            GripIK.setPos(goal, GripIK.lerp(GripIK.pos(goal), GripIK.pos(onMag), wm));
            GripIK.setRotation(goal, GripIK.slerp(GripIK.unitRotation(goal), GripIK.unitRotation(onMag), wm),
                    GripIK.columnScales(HL));
        }
        return magWorld;
    }

    /**
     * Right-hand Mode 2 magazine and cover-manipulation transfer (e.g. PKM/PKP where the left hand
     * supports the handguard and the right hand lifts the feed-tray cover, swaps the belt box on the
     * right side, lays the belt, and closes the cover). Shifts right-hand goals into Pn space once
     * the hand leaves the pistol grip so cover contact stays aligned across variants.
     */
    static double[] applyMagMode2Right(IsoGameCharacter c, double[] mg, double[] P0, double[] Pn,
                                       double[] seat, double[] C2, double[] HR, double[] rGoal) {
        LAST_WM.set(0.0);
        if (mg == null || mg[0] != 2 || mg.length < 42 || mg[41] <= 0.5) return null;
        double[] own = GripIK.rows(mg, 1);
        double[] ref = GripIK.rows(mg, 13);
        double[] X2 = GripIK.mulNew(GripIK.inverse(P0), C2);
        boolean anchoredCheck = mg.length >= 39 && mg[38] > 0.5;
        double travel = GripIK.dist(GripIK.pos(X2), GripIK.pos(ref));
        double ww = anchoredCheck ? 1.0 : GripIK.smooth((MAG_CLEAR_FAR - travel) / (MAG_CLEAR_FAR - MAG_CLEAR_NEAR));
        double[] anchored = GripIK.mulNew(Pn, GripIK.mulNew(own, GripIK.mulNew(GripIK.inverse(ref), X2)));
        double[] magWorld = C2.clone();
        GripIK.setPos(magWorld, GripIK.lerp(GripIK.pos(C2), GripIK.pos(anchored), ww));
        double dropBias = mg.length >= 38 && mg[37] > 0 ? mg[37] : 0.0;
        if (dropBias > 0) {
            magWorld[11] -= dropBias * (1.0 - ww);
        }
        double wideClear = mg.length >= 41 && mg[40] > 0 ? mg[40] : 0.0;
        if (wideClear > 0 && ww < 0.999) {
            double k = Math.sin(Math.PI * Math.max(0.0, Math.min(1.0, 1.0 - ww)));
            double fwdPush = wideClear * (0.65 * (1.0 - ww) + 0.35 * k);
            double latPush = wideClear * 0.40 * k;
            magWorld[3] -= latPush;
            magWorld[11] -= fwdPush;
        }
        GripIK.setRotation(magWorld, GripIK.slerp(GripIK.unitRotation(C2), GripIK.unitRotation(anchored), ww),
                GripIK.columnScales(C2));

        // When the right hand leaves the pistol grip to manipulate the feed-tray cover or belt,
        // carry it by Pn's seat shift so hand-to-cover alignment matches this weapon's frame.
        if (mg.length >= 45 && seat != null) {
            double[] XR = GripIK.mulNew(GripIK.inverse(P0), HR);
            double dOff = GripIK.dist(GripIK.pos(XR), new double[] {mg[42], mg[43], mg[44]});
            double rLeave = GripIK.smooth((dOff - 2.0 * GripIK.CM) / (6.0 * GripIK.CM));
            if (rLeave > 0) {
                GripIK.setPos(rGoal, GripIK.add(GripIK.pos(rGoal), GripIK.scale(seat, rLeave)));
            }
        }

        double dGrip = GripIK.dist(GripIK.pos(HR), GripIK.point(C2, mg[25], mg[26], mg[27]));
        double dSlap = GripIK.dist(GripIK.pos(HR), GripIK.point(C2, mg[28], mg[29], mg[30]));
        double wm = GripIK.smooth((MAG_HOLD_FAR - Math.min(dGrip, dSlap)) / (MAG_HOLD_FAR - MAG_HOLD_NEAR));
        LAST_WM.set(wm);
        if (wm > 0) {
            double[] onRef = GripIK.mulNew(GripIK.inverse(C2), HR);
            if (mg.length >= 37) {
                double t = dGrip + dSlap > 1e-9 ? dGrip / (dGrip + dSlap) : 0.0;
                onRef[3] += mg[31] + (mg[34] - mg[31]) * t;
                onRef[7] += mg[32] + (mg[35] - mg[32]) * t;
                onRef[11] += mg[33] + (mg[36] - mg[33]) * t;
            }
            double[] onMag = GripIK.mulNew(magWorld, onRef);
            GripIK.setPos(rGoal, GripIK.lerp(GripIK.pos(rGoal), GripIK.pos(onMag), wm));
            GripIK.setRotation(rGoal, GripIK.slerp(GripIK.unitRotation(rGoal), GripIK.unitRotation(onMag), wm),
                    GripIK.columnScales(HR));
        }
        return magWorld;
    }

    /**
     * Left-hand charging-handle rack targeting: bounds the handle-offset shift and keeps wrist
     * orientation continuous (shortest-path slerp without 180-degree flips).
     */
    static double applyLeftRack(double[] mg, double[] X, double[] q, double[] Pn,
                                double[] PX, double[] HL, double[] goal) {
        if (mg == null || mg[0] != 3 || mg.length < 13) return 0.0;
        double d = GripIK.segmentDistance(GripIK.pos(X),
                new double[] {mg[7], mg[8], mg[9]}, new double[] {mg[10], mg[11], mg[12]});
        double dHold = GripIK.dist(GripIK.pos(X), new double[] {q[15], q[16], q[17]});
        double wr = GripIK.smooth(dHold / (dHold + d + 1e-9));
        if (wr <= 0) return 0.0;
        double dx = mg[1] - mg[4], dy = mg[2] - mg[5], dz = mg[3] - mg[6];
        double shiftLen = Math.sqrt(dx * dx + dy * dy + dz * dz);
        if (shiftLen > RACK_MAX_SHIFT && shiftLen > 1e-9) {
            double s = RACK_MAX_SHIFT / shiftLen;
            dx *= s; dy *= s; dz *= s;
        }
        double[] onOwn = GripIK.add(GripIK.pos(PX), GripIK.rot(Pn, new double[] {dx, dy, dz}));
        GripIK.setPos(goal, GripIK.lerp(GripIK.pos(goal), onOwn, wr));
        GripIK.setRotation(goal, GripIK.slerp(GripIK.unitRotation(goal), GripIK.unitRotation(PX), wr),
                GripIK.columnScales(HL));
        return wr;
    }

    /**
     * Enforces anatomical wrist-bend ceiling (<= 55 deg) on the racking hand only after arm IK solve
     * so extreme handle offsets never produce wrist folds or inversions, without disturbing the
     * stationary support hand during right-hand racks.
     */
    static void clampRackWrist(double[] mg, boolean rackRight, boolean isRightArm, double[] FA, double[] H) {
        if (mg == null || mg[0] != 3 || FA == null || H == null) return;
        if (rackRight != isRightArm) return;
        GripIK.limitWrist(FA, H, RACK_MAX_WRIST_BEND_RAD);
    }
}
