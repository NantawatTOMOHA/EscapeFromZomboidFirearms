package pz.escapefromzomboidfirearms.zb;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.WeakHashMap;

import me.zed_0xff.zombie_buddy.Patch;
import org.lwjgl.util.vector.Matrix4f;
import org.lwjgl.util.vector.Quaternion;
import org.lwjgl.util.vector.Vector3f;
import zombie.characters.IsoGameCharacter;
import zombie.core.skinnedmodel.animation.AnimationClip;
import zombie.core.skinnedmodel.animation.AnimationMultiTrack;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.animation.AnimationTrack;
import zombie.core.skinnedmodel.animation.AnimatorsBoneTransform;
import zombie.core.skinnedmodel.animation.BoneTransform;
import zombie.core.skinnedmodel.animation.Keyframe;
import zombie.core.skinnedmodel.model.SkinningData;

/**
 * Runtime alignment for squared upper-body action clips layered as substates over bladed aiming
 * stances (IdleAim* / WalkAim*).
 *
 * <p>Mod action clips (reload, rack, round-reload, launcher reload, weapon inspect) are authored on
 * a squared torso (|Head - Spine1| = 0 deg) with the rifle pitched/yawed to its squared Design hold,
 * whereas aiming clips blade Bip01/Pelvis/Spine by ~30-50 deg with Head counter-rotated back to LOS.
 * When PZ layers a squared substate over a bladed aim base, Spine1/Neck/Head drift ~49-69 deg off
 * LOS during the action and updateTwistBoneInternal slams Spine1/Head back by ~51-86 deg in a single
 * tick when allowsTwist flips back on at action end.
 *
 * <p>Stage 1 (before AnimationPlayer.updateTwistBone) aligns Spine1, Neck and Head toward Layer 0's
 * live bladed-aim transforms weighted by alpha = clamp(wAim * wSq), eliminating head drift and the
 * end-of-action twist snap while leaving legs/Bip01 100% on Layer 0 (WalkAim strafing stays intact).
 * Stage 2 (start of GripIK.apply, 3P/Iso only) re-bases Prop1 and nearby hands/Prop2 from the
 * squared Design hold onto Layer 0's live aimed LOS, tapering off by 35-55 cm so belt-pouch reaches
 * stay anchored at the hip.
 */
public final class AimActionAlign {
    /** Minimum |Head - Spine1| yaw (deg) classifying a Layer 0 clip as a bladed aim stance. */
    static final double AIM_BLADE_MIN_DEG = 25.0;
    /** Maximum |Head - Spine1| yaw (deg) classifying a Layer > 0 clip as a squared action clip. */
    static final double ACTION_SQUARED_MAX_DEG = 15.0;
    /** Rifle squared Design base pitch/yaw offsets relative to aimed LOS (reload_clips.Design). */
    static final double DESIGN_BASE_YAW_RAD = Math.toRadians(12.0);
    static final double DESIGN_BASE_PITCH_RAD = Math.toRadians(10.0);
    /** Reference butt offset in Prop1 space matching reload_clips.Design shoulder pocket pivot. */
    static final double[] DESIGN_BUTT = {0.0, -28.6 * GripIK.CM, -4.9 * GripIK.CM};
    /** Proximity taper from Prop1: full re-base <= 35 cm, smooth fade to 0 at >= 55 cm (belt pouch). */
    static final double PROX_FULL = 35.0 * GripIK.CM;
    static final double PROX_ZERO = 55.0 * GripIK.CM;

    public static volatile boolean enabled = true;
    public static volatile long stage1Applied, stage2Applied;

    private static final Map<AnimationClip, Float> HEAD_SPINE_YAW_CACHE =
            Collections.synchronizedMap(new WeakHashMap<>());
    private static final Map<AnimationPlayer, FrameState> PENDING =
            Collections.synchronizedMap(new WeakHashMap<>());

    static final class TrackEntry {
        final AnimationTrack track;
        final double weight;
        final String name;

        TrackEntry(AnimationTrack track, double weight, String name) {
            this.track = track;
            this.weight = weight;
            this.name = name;
        }
    }

    static final class FrameState {
        final double wAim;
        final double alpha;
        final List<TrackEntry> aimTracks;
        final List<TrackEntry> sqTracks;
        final String primarySqName;
        final long stamp;

        FrameState(double wAim, double alpha, List<TrackEntry> aimTracks, List<TrackEntry> sqTracks, String primarySqName, long stamp) {
            this.wAim = wAim;
            this.alpha = alpha;
            this.aimTracks = aimTracks;
            this.sqTracks = sqTracks;
            this.primarySqName = primarySqName;
            this.stamp = stamp;
        }
    }

    private AimActionAlign() {
    }

    @Patch(className = "zombie.core.skinnedmodel.animation.AnimationPlayer", methodName = "updateTwistBone")
    public static class BeforeTwist {
        @Patch.OnEnter
        public static void enter(@Patch.This Object self) {
            if (!ModLua.present()) return;
            AimActionAlign.alignBeforeTwist(self);
        }
    }

    /** Stage 1: align Spine1, Neck and Head toward Layer 0 bladed aim before updateTwistBoneInternal runs. */
    public static void alignBeforeTwist(Object self) {
        if (!enabled || AnimOptOut.blocks(self) || !(self instanceof AnimationPlayer ap) || ap.parentPlayer != null) {
            return;
        }
        try {
            IsoGameCharacter c = ap.getIsoGameCharacter();
            if (c == null || isProneOrSupine(c)) {
                PENDING.remove(ap);
                return;
            }
            SkinningData sd = ap.getSkinningData();
            AnimatorsBoneTransform[] bt = ap.boneTransforms;
            if (sd == null || bt == null) {
                PENDING.remove(ap);
                return;
            }
            FrameState fs = detect(ap, sd);
            if (fs == null || fs.alpha <= 1e-4) {
                PENDING.remove(ap);
                return;
            }
            int spine1 = GripIK.index(sd, "Bip01_Spine1");
            int neck = GripIK.index(sd, "Bip01_Neck");
            int head = GripIK.index(sd, "Bip01_Head");
            if (spine1 < 0 || neck < 0 || head < 0 || spine1 >= bt.length || neck >= bt.length || head >= bt.length) {
                PENDING.remove(ap);
                return;
            }
            Vector3f curP = new Vector3f(), curS = new Vector3f();
            Quaternion curQ = new Quaternion();
            Vector3f aimP = new Vector3f(), aimS = new Vector3f();
            Quaternion aimQ = new Quaternion();
            Vector3f outP = new Vector3f(), outS = new Vector3f();
            Quaternion outQ = new Quaternion();
            // PZ's multi-track already blended cur = slerp(aim, sq, wSq); slerping cur -> aim by wAim gives
            // 0.0 deg residual across all wSq in [0, 1] while still fading smoothly on mid-action RMB release.
            float a = (float) fs.wAim;
            for (int b : new int[] {spine1, neck, head}) {
                if (!blendTrackPRS(fs.aimTracks, b, sd, aimP, aimQ, aimS)) {
                    continue;
                }
                bt[b].getPRS(curP, curQ, curS);
                lerpVec(curP, aimP, a, outP);
                slerpQuat(curQ, aimQ, a, outQ);
                lerpVec(curS, aimS, a, outS);
                bt[b].set(outP, outQ, outS);
            }
            PENDING.put(ap, fs);
            stage1Applied++;
        } catch (Throwable ignored) {
            PENDING.remove(ap);
        }
    }

    /** True when Stage 1 recorded an active alignment for this player (fast O(1) guard for r == null). */
    static boolean hasPending(AnimationPlayer ap) {
        return enabled && ap != null && !PENDING.isEmpty() && PENDING.containsKey(ap);
    }

    /** Standalone Stage 2 entry when GripIK has no Request (e.g. single-shot launcher or vanilla gun). */
    static void applyStage2Standalone(AnimationPlayer ap, IsoGameCharacter c) {
        if (!enabled || ap == null || c == null || AnimOptOut.blocks(ap) || isProneOrSupine(c)) {
            PENDING.remove(ap);
            return;
        }
        SkinningData sd = ap.getSkinningData();
        AnimatorsBoneTransform[] bt = ap.boneTransforms;
        if (sd == null || bt == null) {
            PENDING.remove(ap);
            return;
        }
        int n = Math.min(sd.numBones(), bt.length);
        if (n <= 0 || n > 96) {
            PENDING.remove(ap);
            return;
        }
        double[][] model = new double[n][16];
        Matrix4f tmp = new Matrix4f();
        for (int i = 0; i < n; i++) {
            bt[i].getMatrix(tmp);
            double[] local = GripIK.read(tmp, new double[16]);
            int p = GripIK.parent(sd, i);
            if (p < 0) {
                System.arraycopy(local, 0, model[i], 0, 16);
            } else {
                GripIK.mul(model[p], local, model[i]);
            }
        }
        applyStage2(ap, c, null, sd, bt, model, n);
    }

    /**
     * Stage 2: re-base Prop1, nearby R_Hand/L_Hand (re-solving arm IK) and nearby Prop2 onto Layer 0's
     * live aimed weapon pose weighted by alpha. Returns true if boneTransforms were modified.
     */
    static boolean applyStage2(AnimationPlayer ap, IsoGameCharacter c, GripIK.Request r, SkinningData sd,
            AnimatorsBoneTransform[] bt, double[][] model, int n) {
        if (!enabled || ap == null || c == null || sd == null || bt == null || AnimOptOut.blocks(ap) || isProneOrSupine(c)) {
            PENDING.remove(ap);
            return false;
        }
        FrameState fs = PENDING.remove(ap);
        if (fs == null || System.nanoTime() - fs.stamp > 100_000_000L) {
            fs = detect(ap, sd);
        }
        if (fs == null || fs.alpha <= 1e-4) {
            return false;
        }
        int bip01 = GripIK.index(sd, "Bip01");
        int pelvis = GripIK.index(sd, "Bip01_Pelvis");
        int spine = GripIK.index(sd, "Bip01_Spine");
        int spine1 = GripIK.index(sd, "Bip01_Spine1");
        int lc = GripIK.index(sd, "Bip01_L_Clavicle"), ua = GripIK.index(sd, "Bip01_L_UpperArm"),
                fa = GripIK.index(sd, "Bip01_L_Forearm"), lh = GripIK.index(sd, "Bip01_L_Hand");
        int rc = GripIK.index(sd, "Bip01_R_Clavicle"), rua = GripIK.index(sd, "Bip01_R_UpperArm"),
                rfa = GripIK.index(sd, "Bip01_R_Forearm"), rh = GripIK.index(sd, "Bip01_R_Hand");
        int prop = GripIK.index(sd, "Bip01_Prop1"), prop2 = GripIK.index(sd, "Bip01_Prop2");
        if (bip01 < 0 || pelvis < 0 || spine < 0 || spine1 < 0
                || lc < 0 || ua < 0 || fa < 0 || lh < 0
                || rc < 0 || rua < 0 || rfa < 0 || rh < 0 || prop < 0
                || prop >= n || rh >= n || lh >= n) {
            return false;
        }
        int propParent = GripIK.parent(sd, prop);
        if (propParent < 0 || propParent >= n) {
            return false;
        }

        // Evaluate clip-space hierarchies from skeleton root (including Dummy01) for Layer 0 (aim) and Layer > 0 (action).
        double[] locAimProp = blendTrackLocal(fs.aimTracks, prop, sd);
        double[] locSqProp = blendTrackLocal(fs.sqTracks, prop, sd);
        if (locAimProp == null || locSqProp == null) {
            return false;
        }
        double[] aimBip = blendTrackWorld(fs.aimTracks, propParent, sd);
        double[] aimRc = blendTrackWorld(fs.aimTracks, rc, sd);
        double[] aimRua = blendTrackWorld(fs.aimTracks, rua, sd);
        double[] aimLua = blendTrackWorld(fs.aimTracks, ua, sd);
        double[] paClip = GripIK.mulNew(aimBip, locAimProp);

        double[] sqBip = blendTrackWorld(fs.sqTracks, propParent, sd);
        double[] sqRc = blendTrackWorld(fs.sqTracks, rc, sd);
        double[] sqRua = blendTrackWorld(fs.sqTracks, rua, sd);
        double[] sqLua = blendTrackWorld(fs.sqTracks, ua, sd);
        double[] pcClip = GripIK.mulNew(sqBip, locSqProp);

        boolean pistol = isPistolContext(r, fs.primarySqName);
        boolean modRifle = !pistol && isModSquaredClip(fs.primarySqName);
        double[] rAim = GripIK.unitRotation(paClip);
        double[] rLow;
        double[] pLowPos;
        if (!modRifle) {
            rLow = rAim;
            double[] midA = GripIK.scale(GripIK.add(GripIK.pos(aimLua), GripIK.pos(aimRua)), 0.5);
            double[] midC = GripIK.scale(GripIK.add(GripIK.pos(sqLua), GripIK.pos(sqRua)), 0.5);
            pLowPos = GripIK.add(GripIK.pos(paClip), GripIK.sub(midC, midA));
        } else {
            double[] xAim = GripIK.normalize(new double[] {paClip[0], paClip[4], paClip[8]});
            double[] rPitch = GripIK.unitRotation(GripIK.rigid(xAim, -DESIGN_BASE_PITCH_RAD, new double[3]));
            double[] rYaw = GripIK.unitRotation(GripIK.rigid(new double[] {0, 1, 0}, -DESIGN_BASE_YAW_RAD, new double[3]));
            rLow = GripIK.mul3(rYaw, GripIK.mul3(rPitch, rAim));
            double[] pockA = GripIK.add(GripIK.pos(paClip), GripIK.rot(paClip, DESIGN_BUTT));
            double[] clavMap = GripIK.mulNew(sqRc, GripIK.inverse(aimRc));
            double[] pockC = GripIK.point(clavMap, pockA[0], pockA[1], pockA[2]);
            double[] rLowButt = {
                    rLow[0] * DESIGN_BUTT[0] + rLow[1] * DESIGN_BUTT[1] + rLow[2] * DESIGN_BUTT[2],
                    rLow[3] * DESIGN_BUTT[0] + rLow[4] * DESIGN_BUTT[1] + rLow[5] * DESIGN_BUTT[2],
                    rLow[6] * DESIGN_BUTT[0] + rLow[7] * DESIGN_BUTT[1] + rLow[8] * DESIGN_BUTT[2]
            };
            pLowPos = GripIK.sub(pockC, rLowButt);
        }
        double[] pLow = {
                rLow[0], rLow[1], rLow[2], pLowPos[0],
                rLow[3], rLow[4], rLow[5], pLowPos[1],
                rLow[6], rLow[7], rLow[8], pLowPos[2],
                0, 0, 0, 1
        };

        // Pure relative action motion placed onto live Layer 0 aimed LOS (invariant to live Bip01 yaw/strafing).
        double[] pAimLive = GripIK.mulNew(model[propParent], locAimProp);
        double[] relAction = GripIK.mulNew(GripIK.inverse(pLow), pcClip);
        double[] pAligned = GripIK.mulNew(pAimLive, relAction);
        double[] pCur = model[prop];
        double[] pNew = interpRigid(pCur, pAligned, fs.alpha);
        double[] dAlign = GripIK.mulNew(pNew, GripIK.inverse(pCur));

        Matrix4f tmp = new Matrix4f();
        double[] tmpL = new double[16];
        GripIK.mul(GripIK.inverse(model[propParent]), pNew, tmpL);
        bt[prop].set(GripIK.write(tmpL, tmp));

        // Re-base right hand and re-solve right arm (with bounded clavicle assist) so trigger wrist stays on grip.
        double wR = proxWeight(GripIK.dist(GripIK.pos(model[rh]), GripIK.pos(pCur)));
        if (wR > 1e-4) {
            double[] hrAligned = GripIK.mulNew(dAlign, model[rh]);
            double[] hrGoal = interpRigid(model[rh], hrAligned, wR);
            double[] rLC = model[rc], rUA = model[rua], rFA = model[rfa], rH = model[rh];
            double rClav = GripIK.clavicleAngle(rLC, rUA, rFA, rH, GripIK.pos(hrGoal), GripIK.CLAVICLE_MAX_AIM, 0);
            if (rClav > 1e-4) {
                double[] rAx = GripIK.cross(GripIK.sub(GripIK.pos(rUA), GripIK.pos(rLC)),
                        GripIK.sub(GripIK.pos(hrGoal), GripIK.pos(rLC)));
                if (GripIK.norm(rAx) > 1e-9) {
                    double[] rTurn = GripIK.rigid(GripIK.normalize(rAx), rClav, GripIK.pos(rLC));
                    rLC = GripIK.mulNew(rTurn, rLC);
                    rUA = GripIK.mulNew(rTurn, rUA);
                    rFA = GripIK.mulNew(rTurn, rFA);
                    rH = GripIK.mulNew(rTurn, rH);
                    int rcPar = GripIK.parent(sd, rc);
                    if (rcPar >= 0 && rcPar < n) {
                        GripIK.mul(GripIK.inverse(model[rcPar]), rLC, tmpL);
                        bt[rc].set(GripIK.write(tmpL, tmp));
                    }
                }
            }
            double[] rUAn = new double[16], rFAn = new double[16], rHn = new double[16];
            double[] rCarried = GripIK.carriedSwivel(GripIK.pos(rUA), GripIK.pos(rFA),
                    GripIK.pos(rH), GripIK.pos(hrGoal));
            GripIK.solveArm(rUA, rFA, rH, hrGoal, rUAn, rFAn, rHn, rCarried, rCarried == null ? 0 : 1);
            GripIK.limitWrist(rFAn, rHn);
            ArmNatural.solved(c, 1, GripIK.armPole(rUA, rFA, hrGoal, rCarried, rCarried == null ? 0 : 1));
            GripIK.mul(GripIK.inverse(rLC), rUAn, tmpL);
            bt[rua].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(rUAn), rFAn, tmpL);
            bt[rfa].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(rFAn), rHn, tmpL);
            bt[rh].set(GripIK.write(tmpL, tmp));
        }

        // Re-base left hand tapered by proximity to Prop1 so belt-pouch reaches stay at the hip.
        double wL = proxWeight(GripIK.dist(GripIK.pos(model[lh]), GripIK.pos(pCur)));
        if (wL > 1e-4) {
            double[] hlAligned = GripIK.mulNew(dAlign, model[lh]);
            double[] hlGoal = interpRigid(model[lh], hlAligned, wL);
            double[] lLC = model[lc], lUA = model[ua], lFA = model[fa], lH = model[lh];
            double lClav = GripIK.clavicleAngle(lLC, lUA, lFA, lH, GripIK.pos(hlGoal), GripIK.CLAVICLE_MAX_AIM, 0);
            if (lClav > 1e-4) {
                double[] lAx = GripIK.cross(GripIK.sub(GripIK.pos(lUA), GripIK.pos(lLC)),
                        GripIK.sub(GripIK.pos(hlGoal), GripIK.pos(lLC)));
                if (GripIK.norm(lAx) > 1e-9) {
                    double[] lTurn = GripIK.rigid(GripIK.normalize(lAx), lClav, GripIK.pos(lLC));
                    lLC = GripIK.mulNew(lTurn, lLC);
                    lUA = GripIK.mulNew(lTurn, lUA);
                    lFA = GripIK.mulNew(lTurn, lFA);
                    lH = GripIK.mulNew(lTurn, lH);
                    int lcPar = GripIK.parent(sd, lc);
                    if (lcPar >= 0 && lcPar < n) {
                        GripIK.mul(GripIK.inverse(model[lcPar]), lLC, tmpL);
                        bt[lc].set(GripIK.write(tmpL, tmp));
                    }
                }
            }
            double[] lUAn = new double[16], lFAn = new double[16], lHn = new double[16];
            double[] lCarried = GripIK.carriedSwivel(GripIK.pos(lUA), GripIK.pos(lFA),
                    GripIK.pos(lH), GripIK.pos(hlGoal));
            GripIK.solveArm(lUA, lFA, lH, hlGoal, lUAn, lFAn, lHn, lCarried, lCarried == null ? 0 : 1);
            GripIK.limitWrist(lFAn, lHn);
            ArmNatural.solved(c, 0, GripIK.armPole(lUA, lFA, hlGoal, lCarried, lCarried == null ? 0 : 1));
            GripIK.mul(GripIK.inverse(lLC), lUAn, tmpL);
            bt[ua].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(lUAn), lFAn, tmpL);
            bt[fa].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(lFAn), lHn, tmpL);
            bt[lh].set(GripIK.write(tmpL, tmp));
        }

        // Re-base Bip01_Prop2 when near the weapon (magazine/round at well); leave pouch props at the hip.
        if (prop2 >= 0 && prop2 < n) {
            int p2Parent = GripIK.parent(sd, prop2);
            if (p2Parent >= 0 && p2Parent < n && p2Parent != lh && p2Parent != rh) {
                double wP2 = proxWeight(GripIK.dist(GripIK.pos(model[prop2]), GripIK.pos(pCur)));
                if (wP2 > 1e-4) {
                    double[] p2New = interpRigid(model[prop2], GripIK.mulNew(dAlign, model[prop2]), wP2);
                    GripIK.mul(GripIK.inverse(model[p2Parent]), p2New, tmpL);
                    bt[prop2].set(GripIK.write(tmpL, tmp));
                }
            }
        }

        stage2Applied++;
        return true;
    }

    /** Detect bladed Layer 0 aim + squared Layer > 0 action tracks on ap. */
    static FrameState detect(AnimationPlayer ap, SkinningData sd) {
        AnimationMultiTrack mt = ap.getMultiTrack();
        if (mt == null) {
            return null;
        }
        List<AnimationTrack> tracks = mt.getTracks();
        if (tracks == null || tracks.isEmpty()) {
            return null;
        }
        int headIdx = GripIK.index(sd, "Bip01_Head");
        int propIdx = GripIK.index(sd, "Bip01_Prop1");
        if (headIdx < 0 || propIdx < 0) {
            return null;
        }
        double wAim = 0, wSq = 0;
        double bestSqW = -1;
        String bestSqName = "";
        List<TrackEntry> aimTracks = null;
        List<TrackEntry> sqTracks = null;
        for (int i = 0; i < tracks.size(); i++) {
            AnimationTrack tr = tracks.get(i);
            if (tr == null || !tr.isPlaying) {
                continue;
            }
            float bw = tr.getBlendWeight();
            if (!(bw > 1e-4f)) {
                continue;
            }
            AnimationClip clip = tr.getClip();
            if (clip == null) {
                continue;
            }
            String name = tr.getName() != null ? tr.getName() : clip.name;
            if (isProneClipName(name)) {
                continue;
            }
            float hs = headSpineYawDeg(clip, sd);
            if (hs < 0f) {
                continue;
            }
            int layer = tr.getLayerIdx();
            if (layer == 0) {
                if (hs > AIM_BLADE_MIN_DEG) {
                    wAim += bw;
                    if (aimTracks == null) {
                        aimTracks = new ArrayList<>(2);
                    }
                    aimTracks.add(new TrackEntry(tr, bw, name == null ? "" : name));
                }
            } else {
                if (hs < ACTION_SQUARED_MAX_DEG) {
                    if (tr.hasBoneMask() && (tr.getBoneWeight(headIdx) <= 0.25f || tr.getBoneWeight(propIdx) <= 0.25f)) {
                        continue;
                    }
                    wSq += bw;
                    if (sqTracks == null) {
                        sqTracks = new ArrayList<>(2);
                    }
                    String nSafe = name == null ? "" : name;
                    sqTracks.add(new TrackEntry(tr, bw, nSafe));
                    if (bw > bestSqW) {
                        bestSqW = bw;
                        bestSqName = nSafe;
                    }
                }
            }
        }
        if (aimTracks == null || sqTracks == null) {
            return null;
        }
        double wAimClamped = Math.max(0.0, Math.min(1.0, wAim));
        double alpha = Math.max(0.0, Math.min(1.0, wAimClamped * Math.min(1.0, wSq)));
        if (alpha <= 1e-4) {
            return null;
        }
        return new FrameState(wAimClamped, alpha, aimTracks, sqTracks, bestSqName, System.nanoTime());
    }

    /**
     * Pitch-invariant horizontal |Head - Spine1| yaw difference (degrees) at t = 0 of clip, cached per clip.
     * Uses each bone's horizontal left/ear axis (+Y column of world matrix). Returns -1 if bones are missing.
     */
    static float headSpineYawDeg(AnimationClip clip, SkinningData sd) {
        Float cached = HEAD_SPINE_YAW_CACHE.get(clip);
        if (cached != null) {
            return cached;
        }
        int spine1 = GripIK.index(sd, "Bip01_Spine1");
        int neck = GripIK.index(sd, "Bip01_Neck");
        int head = GripIK.index(sd, "Bip01_Head");
        if (spine1 < 0 || neck < 0 || head < 0) {
            return -1f;
        }
        double[] wSp1 = clipWorldAt(clip, spine1, 0f, sd);
        double[] wNeck = GripIK.mulNew(wSp1, clipLocalAt(clip, neck, 0f, sd));
        double[] wHead = GripIK.mulNew(wNeck, clipLocalAt(clip, head, 0f, sd));
        double ySp1 = Math.atan2(wSp1[1], wSp1[9]);
        double yHead = Math.atan2(wHead[1], wHead[9]);
        double diff = yHead - ySp1;
        while (diff > Math.PI) diff -= 2 * Math.PI;
        while (diff < -Math.PI) diff += 2 * Math.PI;
        float deg = (float) Math.abs(Math.toDegrees(diff));
        HEAD_SPINE_YAW_CACHE.put(clip, deg);
        return deg;
    }

    /** World transform of boneIdx at time in clip, multiplying from skeleton root (including Dummy01). */
    static double[] clipWorldAt(AnimationClip clip, int boneIdx, float time, SkinningData sd) {
        int[] chain = new int[32];
        int len = 0;
        for (int b = boneIdx; b >= 0 && len < chain.length; b = GripIK.parent(sd, b)) {
            chain[len++] = b;
        }
        double[] w = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
        for (int i = len - 1; i >= 0; i--) {
            w = GripIK.mulNew(w, clipLocalAt(clip, chain[i], time, sd));
        }
        return w;
    }

    /** World transform of boneIdx across weighted tracks, multiplying from skeleton root (including Dummy01). */
    static double[] blendTrackWorld(List<TrackEntry> list, int boneIdx, SkinningData sd) {
        int[] chain = new int[32];
        int len = 0;
        for (int b = boneIdx; b >= 0 && len < chain.length; b = GripIK.parent(sd, b)) {
            chain[len++] = b;
        }
        double[] w = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
        for (int i = len - 1; i >= 0; i--) {
            w = GripIK.mulNew(w, blendTrackLocalOrIdentity(list, chain[i], sd));
        }
        return w;
    }

    static double proxWeight(double dist) {
        if (dist <= PROX_FULL) {
            return 1.0;
        }
        if (dist >= PROX_ZERO) {
            return 0.0;
        }
        return 1.0 - GripIK.smooth((dist - PROX_FULL) / (PROX_ZERO - PROX_FULL));
    }

    static boolean isProneOrSupine(IsoGameCharacter c) {
        if (c == null) {
            return false;
        }
        try {
            if (c.isProne()) {
                return true;
            }
        } catch (Throwable ignored) {
        }
        try {
            if (c.getVariableBoolean("VPAM_Prone") && !c.getVariableBoolean("VPAM_ProneRise")) {
                return true;
            }
        } catch (Throwable ignored) {
        }
        try {
            String hi = c.getVariableString("HIPose");
            return hi != null && ("prone".equalsIgnoreCase(hi) || "back".equalsIgnoreCase(hi));
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean isProneClipName(String name) {
        if (name == null || name.isEmpty()) {
            return false;
        }
        return name.contains("Prone") || name.contains("Supine") || name.contains("Crawl")
                || name.contains("HI_Prone") || name.contains("HI_Supine");
    }

    static boolean isPistolContext(GripIK.Request r, String clipName) {
        if (r != null && r.hg != null) {
            return true;
        }
        if (clipName != null) {
            return clipName.contains("G006") || clipName.contains("Handgun") || clipName.contains("Pistol");
        }
        return false;
    }

    static boolean isModSquaredClip(String clipName) {
        if (clipName == null) {
            return false;
        }
        return clipName.startsWith("TW_Contact_") || clipName.startsWith("TWRound_")
                || clipName.startsWith("TWL_") || clipName.startsWith("TWInspect_");
    }

    static boolean sampleTrackPRS(AnimationTrack tr, int boneIdx, SkinningData sd,
            Vector3f pos, Quaternion rot, Vector3f scl) {
        try {
            tr.get(boneIdx, pos, rot, scl);
            if (Float.isFinite(pos.x) && Float.isFinite(rot.w) && (rot.x != 0 || rot.y != 0 || rot.z != 0 || rot.w != 0)) {
                return true;
            }
        } catch (Throwable ignored) {
            // Synthetic tracks without UpdateKeyframes fall back to clip keyframe interpolation.
        }
        AnimationClip clip = tr.getClip();
        return clip != null && sampleClipPRS(clip, boneIdx, tr.getCurrentTimeValue(), sd, pos, rot, scl);
    }

    static boolean sampleClipPRS(AnimationClip clip, int boneIdx, float time, SkinningData sd,
            Vector3f pos, Quaternion rot, Vector3f scl) {
        Keyframe[] kfs = boneIdx >= 0 && boneIdx < 60 ? clip.getBoneFramesAt(boneIdx) : null;
        if (kfs == null || kfs.length == 0) {
            return bindLocalPRS(sd, boneIdx, pos, rot, scl);
        }
        Keyframe a = kfs[0], b = kfs[kfs.length - 1];
        if (time <= a.time || kfs.length == 1) {
            copyKeyframe(a, pos, rot, scl);
            return true;
        }
        if (time >= b.time) {
            copyKeyframe(b, pos, rot, scl);
            return true;
        }
        int lo = 0, hi = kfs.length - 1;
        while (hi - lo > 1) {
            int mid = (lo + hi) >>> 1;
            if (kfs[mid].time <= time) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        Keyframe k0 = kfs[lo], k1 = kfs[hi];
        float span = k1.time - k0.time;
        float u = span > 1e-6f ? Math.max(0f, Math.min(1f, (time - k0.time) / span)) : 0f;
        Vector3f p0 = new Vector3f(), p1 = new Vector3f(), s0 = new Vector3f(1, 1, 1), s1 = new Vector3f(1, 1, 1);
        Quaternion q0 = new Quaternion(), q1 = new Quaternion();
        copyKeyframe(k0, p0, q0, s0);
        copyKeyframe(k1, p1, q1, s1);
        lerpVec(p0, p1, u, pos);
        slerpQuat(q0, q1, u, rot);
        lerpVec(s0, s1, u, scl);
        return true;
    }

    static void copyKeyframe(Keyframe kf, Vector3f pos, Quaternion rot, Vector3f scl) {
        if (kf.position != null) {
            pos.set(kf.position);
        } else {
            pos.set(0f, 0f, 0f);
        }
        if (kf.rotation != null) {
            rot.set(kf.rotation);
            normalizeQuat(rot);
        } else {
            rot.setIdentity();
        }
        if (kf.scale != null) {
            scl.set(kf.scale);
        } else {
            scl.set(1f, 1f, 1f);
        }
    }

    static boolean bindLocalPRS(SkinningData sd, int boneIdx, Vector3f pos, Quaternion rot, Vector3f scl) {
        if (sd == null || boneIdx < 0 || boneIdx >= sd.numBones() || sd.bindPose == null || boneIdx >= sd.bindPose.size()) {
            pos.set(0f, 0f, 0f);
            rot.setIdentity();
            scl.set(1f, 1f, 1f);
            return false;
        }
        double[] bind = GripIK.read(sd.bindPose.get(boneIdx), new double[16]);
        int p = GripIK.parent(sd, boneIdx);
        double[] local = p >= 0 && p < sd.bindPose.size()
                ? GripIK.mulNew(GripIK.inverse(GripIK.read(sd.bindPose.get(p), new double[16])), bind)
                : bind;
        BoneTransform bt = new AnimatorsBoneTransform();
        bt.set(GripIK.write(local, new Matrix4f()));
        bt.getPRS(pos, rot, scl);
        normalizeQuat(rot);
        return true;
    }

    static double[] clipLocalAt(AnimationClip clip, int boneIdx, float time, SkinningData sd) {
        Vector3f pos = new Vector3f(), scl = new Vector3f(1f, 1f, 1f);
        Quaternion rot = new Quaternion();
        sampleClipPRS(clip, boneIdx, time, sd, pos, rot, scl);
        return prsToMatrix(pos, rot, scl);
    }

    static boolean blendTrackPRS(List<TrackEntry> list, int boneIdx, SkinningData sd,
            Vector3f outP, Quaternion outQ, Vector3f outS) {
        if (list == null || list.isEmpty()) {
            return false;
        }
        Vector3f p = new Vector3f(), s = new Vector3f(1f, 1f, 1f);
        Quaternion q = new Quaternion();
        double wSum = 0;
        boolean any = false;
        for (int i = 0; i < list.size(); i++) {
            TrackEntry e = list.get(i);
            if (!sampleTrackPRS(e.track, boneIdx, sd, p, q, s)) {
                continue;
            }
            if (!any) {
                outP.set(p);
                outQ.set(q);
                outS.set(s);
                wSum = e.weight;
                any = true;
            } else {
                wSum += e.weight;
                float t = (float) (e.weight / wSum);
                lerpVec(outP, p, t, outP);
                slerpQuat(outQ, q, t, outQ);
                lerpVec(outS, s, t, outS);
            }
        }
        return any;
    }

    static double[] blendTrackLocal(List<TrackEntry> list, int boneIdx, SkinningData sd) {
        Vector3f p = new Vector3f(), s = new Vector3f(1f, 1f, 1f);
        Quaternion q = new Quaternion();
        if (!blendTrackPRS(list, boneIdx, sd, p, q, s)) {
            return null;
        }
        return prsToMatrix(p, q, s);
    }

    static double[] blendTrackLocalOrIdentity(List<TrackEntry> list, int boneIdx, SkinningData sd) {
        double[] m = blendTrackLocal(list, boneIdx, sd);
        return m != null ? m : new double[] {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    }

    static double[] prsToMatrix(Vector3f pos, Quaternion rot, Vector3f scl) {
        BoneTransform bt = new AnimatorsBoneTransform();
        bt.set(pos, rot, scl);
        Matrix4f m4 = new Matrix4f();
        bt.getMatrix(m4);
        return GripIK.read(m4, new double[16]);
    }

    static double[] interpRigid(double[] a, double[] b, double t) {
        if (t <= 0) {
            return a.clone();
        }
        if (t >= 1) {
            double[] out = b.clone();
            GripIK.setRotation(out, GripIK.unitRotation(b), GripIK.columnScales(a));
            return out;
        }
        double[] out = a.clone();
        double[] r = GripIK.slerp(GripIK.unitRotation(a), GripIK.unitRotation(b), t);
        GripIK.setRotation(out, r, GripIK.columnScales(a));
        GripIK.setPos(out, GripIK.lerp(GripIK.pos(a), GripIK.pos(b), t));
        return out;
    }

    static void lerpVec(Vector3f a, Vector3f b, float t, Vector3f out) {
        out.set(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t);
    }

    static void normalizeQuat(Quaternion q) {
        float n = (float) Math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
        if (n > 1e-7f) {
            q.x /= n;
            q.y /= n;
            q.z /= n;
            q.w /= n;
        } else {
            q.setIdentity();
        }
    }

    static void slerpQuat(Quaternion a, Quaternion b, float t, Quaternion out) {
        float bx = b.x, by = b.y, bz = b.z, bw = b.w;
        float dot = a.x * bx + a.y * by + a.z * bz + a.w * bw;
        if (dot < 0f) {
            dot = -dot;
            bx = -bx;
            by = -by;
            bz = -bz;
            bw = -bw;
        }
        if (dot > 0.9995f) {
            out.set(a.x + (bx - a.x) * t, a.y + (by - a.y) * t, a.z + (bz - a.z) * t, a.w + (bw - a.w) * t);
            normalizeQuat(out);
            return;
        }
        double theta = Math.acos(Math.max(-1.0, Math.min(1.0, dot)));
        double s = Math.sin(theta);
        float w0 = (float) (Math.sin((1.0 - t) * theta) / s);
        float w1 = (float) (Math.sin(t * theta) / s);
        out.set(a.x * w0 + bx * w1, a.y * w0 + by * w1, a.z * w0 + bz * w1, a.w * w0 + bw * w1);
        normalizeQuat(out);
    }
}
