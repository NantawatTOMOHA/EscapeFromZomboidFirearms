package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.lang.reflect.Member;
import java.lang.reflect.Method;
import java.util.Arrays;
import java.util.IdentityHashMap;
import java.util.Locale;
import java.util.Map;

import org.joml.Matrix4f;

import me.zed_0xff.zombie_buddy.Patch;
import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoPlayer;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.model.Model;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.ModelSlotRenderData;
import zombie.core.skinnedmodel.model.SkinningData;

/**
 * Item 1. Viewpoint captures the local player once per frame (ModelCapture.capture): the
 * skinned entries get a colour and a shadow palette built from the same skin transforms, the rigid weapon and its parts
 * one matrix for both passes. Our first-person pose layer (FpPose) holds the weapon at the eye with Tarkov's first-person
 * arms, made for the camera: cast on the ground, that pose showed a hand at the head and the muzzle down, or the arms
 * spread. The shadow now casts the third-person pose of the same update:
 *
 *   record   FpPose, local player in first person: the model transforms before the layer (GripIK and Viewpoint's arm
 *            pitch, what third person shows) and after it; D_i = M_tp_i * M_fp_i^-1 of every bone the layer moved
 *   skinned  each skinned entry of that capture (body, clothing, hair) with the SHADOW flag: a copy of its shadow palette
 *            with A * D_i * A^-1 laid over the moved bones (A: Viewpoint's carried body adjustment, LegReach.apply, read
 *            from the palette itself: palette(head) * skin(head)^-1); the copy is added with ModelDraws.palette and
 *            becomes the entry's shadow palette. The colour palette is not touched
 *   rigid    each rigid entry with SHADOW hanging from a moved bone (Prop1, Prop2, a hand): the entry keeps its colour,
 *            loses SHADOW, and a shadow-only copy is appended with place * A * D_bone * A^-1 * place^-1 * matrix
 *            (the same record otherwise: fade, sphere, palettes, SELF; previous -1, no motion key). The copy is written
 *            into Viewpoint's arrays the way ModelDraws.add writes a record, without calling add: our other advice on
 *            add (lens glass, iron sight probe, drawn frame) must not see a second weapon root
 *
 * Third person, isometric view and other characters are untouched (FpPose holds no first-person pose there). Viewpoint's
 * classes are not patched: one guarded advice on ModelCapture.capture (enter: the first record of the capture; exit: the
 * records it added) and the members of MEMBERS. A member of another type or a missing one turns this feature off with
 * one log line; the bridge and the rest of the mod stay on. Main thread only (FpPose's update and the capture).
 */
public final class ShadowPose {
    static final String[][] MEMBERS = {
        {"viewpoint.models.ModelCapture", "capture", "(Lviewpoint/core/Frame;Lzombie/core/skinnedmodel/model/ModelSlotRenderData;Lzombie/characters/IsoGameCharacter;ZZLviewpoint/models/ModelCapture$Pose;FFFF)Z", "static"},
        {"viewpoint.models.ModelCapture", "place", "Lorg/joml/Matrix4f;", "static"},
        {"viewpoint.render.SceneData", "models", "Lviewpoint/render/ModelDraws;", ""},
        {"viewpoint.render.ModelDraws", "meshes", "[Lzombie/core/skinnedmodel/model/ModelMesh;", ""},
        {"viewpoint.render.ModelDraws", "instances", "[Lzombie/core/skinnedmodel/model/ModelInstance;", ""},
        {"viewpoint.render.ModelDraws", "textures", "[Lzombie/core/textures/Texture;", ""},
        {"viewpoint.render.ModelDraws", "items", "[Lzombie/core/skinnedmodel/model/ItemModelRenderer;", ""},
        {"viewpoint.render.ModelDraws", "values", "[F", ""},
        {"viewpoint.render.ModelDraws", "palette", "[I", ""},
        {"viewpoint.render.ModelDraws", "shadowPalette", "[I", ""},
        {"viewpoint.render.ModelDraws", "cull", "[I", ""},
        {"viewpoint.render.ModelDraws", "flags", "[I", ""},
        {"viewpoint.render.ModelDraws", "material", "[I", ""},
        {"viewpoint.render.ModelDraws", "keys", "[Ljava/lang/Object;", ""},
        {"viewpoint.render.ModelDraws", "previous", "[I", ""},
        {"viewpoint.render.ModelDraws", "count", "I", ""},
        {"viewpoint.render.ModelDraws", "palettes", "[F", ""},
        {"viewpoint.render.ModelDraws", "bones", "I", ""},
        {"viewpoint.render.ModelDraws", "palette", "([FI)I", ""},
        {"viewpoint.render.ModelDraws", "VALUES", "I", "static"},
        {"viewpoint.render.ModelDraws", "INDICES", "I", "static"},
        {"viewpoint.render.ModelDraws", "BONE_FLOATS", "I", "static"},
        {"viewpoint.render.ModelDraws", "COLOUR", "I", "static"},
        {"viewpoint.render.ModelDraws", "SHADOW", "I", "static"},
        {"viewpoint.render.ModelDraws", "MOTION", "I", "static"},
        {"viewpoint.render.ModelDraws", "OUTLINE_BEHIND", "I", "static"},
        {"viewpoint.render.ModelDraws", "TARGET", "I", "static"},
    };
    /** QA A/B: false leaves the first-person pose in the shadow (the behaviour before this change). */
    public static volatile boolean enabled = true;
    /** QA A/B: true recesses upper-torso, clavicle and upper-arm bones in the FP colour palette so broad bodies never clip the eye. */
    public static volatile boolean fpTorsoClear = true;
    private static final String[] FP_CLEAR_BONES = {
        "Bip01_Neck", "Bip01_Spine1", "Bip01_L_Clavicle", "Bip01_R_Clavicle",
        "Bip01_L_UpperArm", "Bip01_R_UpperArm", "Bip01_Spine"
    };
    private static final double[] FP_CLEAR_BACK_CM = {14.0, 12.0, 12.0, 12.0, 8.0, 8.0, 6.0};
    private static final double[] FP_CLEAR_DOWN_CM = { 8.0,  6.0,  7.0,  7.0, 5.0, 5.0, 3.0};
    /** A bone counts as moved by the layer above this difference of its matrix entries. */
    static final double MOVED = 1e-6;
    /** Bones of the QA check: where the shadow places them against the third-person pose. */
    static final String[] CHECKED = {"Bip01_L_Hand", "Bip01_R_Hand", "Bip01_L_Forearm", "Bip01_R_Forearm", "Bip01_Prop1"};

    private static boolean checked;
    private static volatile boolean ready;
    private static Field place, models, meshes, instances, textures, items, values, palette, shadowPalette, cull, flags,
            material, keys, previous, count, palettes, bones;
    private static Field[] objFields, intFields;
    private static Method addPalette;
    private static int stride, indices, colour, shadow, motion, behind, target;
    private static volatile String status = "awaiting-first-person";

    // Main-thread scratch matrices to avoid per-frame double[16] churn during first-person shadow capture.
    private static final double[] REC_FP = new double[16], REC_FP_INV = new double[16];
    private static final double[] PROC_A = new double[16], PROC_A_INV = new double[16];
    private static final double[] PROC_P = new double[16], PROC_P_INV = new double[16];
    private static final double[] PROC_MAT = new double[16], PROC_MOVED = new double[16];
    private static final double[] PROC_TMP1 = new double[16], PROC_TMP2 = new double[16];
    private static final double[] PROC_PA = new double[16], PROC_PA_INV = new double[16];
    private static final double[] PROC_FP_BONE = new double[16], PROC_SKIN = new double[16];
    private static final double[] PROC_PAL = new double[16], PROC_BIND = new double[16], PROC_PLACED = new double[16];
    private static double[][] conjPool = new double[0][];

    /** The newest first-person update of the local player: per bone D or null (not moved), the third-person matrices. */
    static final class Deltas {
        final AnimationPlayer ap;
        final SkinningData sd;
        final long frame;
        final int n;
        final double[][] d, tp;
        Deltas(AnimationPlayer ap, SkinningData sd, long frame, int n, double[][] d, double[][] tp) {
            this.ap = ap; this.sd = sd; this.frame = frame; this.n = n; this.d = d; this.tp = tp;
        }
    }
    private static volatile Deltas latest;
    private static final Map<SkinningData, String[]> NAMES = new IdentityHashMap<>();
    private static final Map<SkinningData, Map<SkinningData, int[]>> MAPS = new IdentityHashMap<>();

    // the capture in progress (enter -> exit)
    private static Object openFrame;
    private static Object openDraws;
    private static int openStart = -1;
    private static IsoGameCharacter openCharacter;
    public static volatile boolean snowHookEnabled = true;
    private static boolean snowHookChecked;
    private static Method snowCaptureExit;
    private static volatile String snowHookStatus = "unchecked";
    private static volatile long snowHookCalls;

    // QA counters and the last capture's measurements; stale = staleNone + staleOld + stalePlayer
    public static volatile long captures, stale, staleNone, staleOld, stalePlayer, misses, errors;
    /** A String, or the last capture's measurements (Measured), turned into text only when QA reads info(). */
    private static volatile Object last = "none";

    /** The last capture's QA values; their String.format ran every first-person frame. */
    private record Measured(int skinned, int rigid, int copies, int moved, double handDev, double rootDev, double rootFp,
                            boolean colourKept) {
        @Override public String toString() {
            return String.format(Locale.ROOT, "skinned=%d rigid=%d copies=%d moved=%d handDevCm=%.4f rootDevCm=%.4f rootFpDevCm=%.4f colourKept=%b",
                    skinned, rigid, copies, moved, handDev, rootDev, rootFp, colourKept);
        }
    }

    private ShadowPose() { }

    private static synchronized boolean detect() {
        if (checked) return ready && ViewpointBridge.ready();
        checked = true;
        if (!ViewpointBridge.detect()) return false;
        try {
            Member[] found = new Member[MEMBERS.length];
            for (int i = 0; i < found.length; i++) {
                found[i] = ViewpointBridge.resolve(MEMBERS[i], ShadowPose.class.getClassLoader());
                if (found[i] == null) throw new NoSuchFieldException(MEMBERS[i][0] + "." + MEMBERS[i][1]);
            }
            place = (Field) found[1]; models = (Field) found[2]; meshes = (Field) found[3]; instances = (Field) found[4];
            textures = (Field) found[5]; items = (Field) found[6]; values = (Field) found[7]; palette = (Field) found[8];
            shadowPalette = (Field) found[9]; cull = (Field) found[10]; flags = (Field) found[11]; material = (Field) found[12];
            keys = (Field) found[13]; previous = (Field) found[14]; count = (Field) found[15]; palettes = (Field) found[16];
            bones = (Field) found[17]; addPalette = (Method) found[18];
            objFields = new Field[] {meshes, instances, textures, items, keys};
            intFields = new Field[] {palette, shadowPalette, cull, flags, material, previous};
            stride = ((Field) found[19]).getInt(null);
            indices = ((Field) found[20]).getInt(null);
            int boneFloats = ((Field) found[21]).getInt(null);
            colour = ((Field) found[22]).getInt(null);
            shadow = ((Field) found[23]).getInt(null);
            motion = ((Field) found[24]).getInt(null);
            behind = ((Field) found[25]).getInt(null);
            target = ((Field) found[26]).getInt(null);
            if (boneFloats != 12) throw new IllegalStateException("palette bones of " + boneFloats + " floats, 12 expected");
            if (stride < 16 || stride > 4096 || indices < 16 || indices + 4 > stride) throw new IllegalStateException("model record layout");
            if (shadow == 0 || (shadow & colour) != 0) throw new IllegalStateException("draw flags");
            ready = true;
            status = "on";
        } catch (Throwable error) {
            off("Viewpoint ABI: " + error);
        }
        return ready;
    }

    /** This feature off (the shadow as before), one log line; the Viewpoint bridge stays on. */
    private static void off(String reason) {
        ready = false;
        errors++;
        status = "off: " + reason;
        System.out.println("[TWZB] first-person shadow pose off: " + reason);
    }

    // ------------------------------------------------------------------ FpPose (main thread, animation update)

    /**
     * FpPose asks before its first-person pose: keep the third-person matrices of this update. Only the character's own
     * AnimationPlayer: a UI avatar (the character info window's 3D model) reports the same character from another one,
     * and its update came after the body's in some frames (QA fb7shadowlook: patrol and aim at 180 and 270 degrees);
     * FpPose skips such updates (FpPose.foreign), this guard stays for any other caller.
     */
    static boolean wanted(IsoGameCharacter c, AnimationPlayer ap) {
        return enabled && (!checked || ready) && c instanceof IsoPlayer p && p.isLocalPlayer() && p.getPlayerNum() == 0
                && ap == c.getAnimationPlayer();
    }

    static double[][] copy(double[][] model, int n) {
        double[][] out = new double[n][];
        for (int i = 0; i < n; i++) out[i] = model[i].clone();
        return out;
    }

    /** FpPose after its first-person pose: D of every bone it moved. */
    static void record(AnimationPlayer ap, SkinningData sd, int n, double[][] tp) {
        try {
            double[][] d = new double[n][];
            double[] fp = REC_FP, fpInv = REC_FP_INV;
            for (int i = 0; i < n; i++) {
                GripIK.read(ap.getModelTransformAt(i), fp);
                double moved = 0;
                for (int k = 0; k < 16; k++) moved = Math.max(moved, Math.abs(fp[k] - tp[i][k]));
                if (moved > MOVED) {
                    inverseInto(fp, fpInv);
                    double[] delta = new double[16];
                    mulInto(tp[i], fpInv, delta);
                    d[i] = delta;
                }
            }
            latest = new Deltas(ap, sd, FpRecoil.worldFrame(), n, d, tp);
        } catch (Throwable error) {
            errors++;
            latest = null;
        }
    }

    // ------------------------------------------------------------------ the capture (main thread)

    /** Advice target: the first record of this capture. */
    public static void enter(Object frame, IsoGameCharacter character) {
        openFrame = null;
        openDraws = null;
        openStart = -1;
        openCharacter = null;
        if (AnimOptOut.blocksLocalView()) return; // No first-person pose, so no shadow of it
        if (!enabled || !(character instanceof IsoPlayer p) || !p.isLocalPlayer() || p.getPlayerNum() != 0
                || ViewpointBridge.state() != 1 || !detect()) return;
        try {
            Object draws = models.get(ViewpointBridge.sceneOf(frame));
            if (draws == null) return;
            openStart = count.getInt(draws);
            openFrame = frame;
            openDraws = draws;
            openCharacter = character;
        } catch (Throwable error) {
            off("capture start: " + error);
        }
    }

    /** Advice target: the records this capture added. */
    public static void exit(ModelSlotRenderData slotData, IsoGameCharacter character, boolean completed) {
        Object frame = openFrame;
        Object draws = openDraws;
        int start = openStart;
        IsoGameCharacter who = openCharacter;
        openFrame = null;
        openDraws = null;
        openStart = -1;
        openCharacter = null;
        if (draws == null || who != character || !completed || !ready) return;
        Deltas d = latest;
        if (d == null || character.getAnimationPlayer() != d.ap || !FpPose.freshFrame(d.frame, FpRecoil.worldFrame())) {
            stale++;
            if (d == null) staleNone++;
            else if (character.getAnimationPlayer() != d.ap) stalePlayer++;
            else staleOld++;
            last = d == null ? "stale:none" : character.getAnimationPlayer() != d.ap ? "stale:player"
                    : "stale:old age=" + (FpRecoil.worldFrame() - d.frame);
            return;
        }
        runSnowCaptureExit(frame, slotData, character);
        try {
            process(draws, start, slotData, d);
            captures++;
        } catch (ViewpointBridge.DataMiss miss) {
            misses++;
            ViewpointBridge.miss("shadow pose", miss.getMessage());
        } catch (Throwable error) {
            off("capture: " + error);
        }
    }

    /**
     * When EscapeFromZomboidFirearms is listed before ImmersiveSnowViewpoint in
     * mods/default.txt, ShadowPose.Capture.exit runs before isnowvp.Patch_ModelCapture.exit. CharacterShells.exit checks
     * models.count() - start == slotData.modelData.size() and returns early if ShadowPose has already appended its
     * shadow-only copies. Invoking isnowvp.Hooks.captureExit here runs CharacterShells.exit while the record count
     * still matches slotData.modelData.size(); CharacterShells.exit resets its start to -1 on entry, so the subsequent
     * isnowvp.Patch_ModelCapture.exit (or this call when ImmersiveSnowViewpoint ran first) is a no-op.
     */
    private static void runSnowCaptureExit(Object frame, ModelSlotRenderData slotData, IsoGameCharacter character) {
        if (!snowHookEnabled || frame == null || slotData == null || character == null) return;
        Method hook = snowCaptureExit;
        if (!snowHookChecked) {
            snowHookChecked = true;
            ClassLoader[] loaders = {
                ShadowPose.class.getClassLoader(),
                Thread.currentThread().getContextClassLoader(),
                ClassLoader.getSystemClassLoader(),
                frame.getClass().getClassLoader(),
            };
            String[] names = {"mod", "context", "system", "frame"};
            Class<?> hooks = null;
            String loaderName = null;
            for (int i = 0; i < loaders.length; i++) {
                ClassLoader cl = loaders[i];
                if (cl == null) continue;
                try {
                    hooks = Class.forName("isnowvp.Hooks", false, cl);
                    loaderName = names[i] + "(" + cl.getClass().getName() + ")";
                    break;
                } catch (ClassNotFoundException ignored) {
                } catch (Throwable error) {
                    snowHookOff("lookup: " + error);
                    return;
                }
            }
            if (hooks == null) {
                snowHookStatus = "absent";
                return;
            }
            try {
                try {
                    hook = hooks.getMethod("captureExit", Object.class, Object.class, Object.class);
                } catch (NoSuchMethodException ignored) {
                    hook = hooks.getMethod("captureExit", Object.class, ModelSlotRenderData.class, IsoGameCharacter.class);
                }
                snowCaptureExit = hook;
                snowHookStatus = "on:" + loaderName;
                System.out.println("[TWZB] first-person shadow snow hook on: isnowvp.Hooks.captureExit via " + loaderName);
            } catch (Throwable error) {
                snowHookOff("signature: " + error);
                return;
            }
        }
        if (hook == null) return;
        try {
            hook.invoke(null, frame, slotData, character);
            snowHookCalls++;
        } catch (Throwable error) {
            snowHookOff("invoke: " + error);
        }
    }

    private static void snowHookOff(String reason) {
        snowCaptureExit = null;
        snowHookStatus = "off: " + reason;
        System.out.println("[TWZB] first-person shadow snow hook off: " + reason);
    }

    static String snowInfo() {
        return "status=" + snowHookStatus + " enabled=" + snowHookEnabled + " checked=" + snowHookChecked + " calls=" + snowHookCalls;
    }

    private static void process(Object draws, int start, ModelSlotRenderData slotData, Deltas d) throws ReflectiveOperationException {
        int end = count.getInt(draws);
        ModelInstance[] inst = (ModelInstance[]) instances.get(draws);
        int[] fl = (int[]) flags.get(draws);
        int[] sp = (int[]) shadowPalette.get(draws);
        int[] cp = (int[]) palette.get(draws);
        double[] a = null, aInv = null;
        // A * D_k * A^-1 depends on the bone only (A is the capture's one adjustment), so it
        // is made once per bone and shared by every skinned entry and the rigid copies - the same products as before.
        if (conjPool.length < d.n) {
            int oldLen = conjPool.length;
            conjPool = Arrays.copyOf(conjPool, d.n);
            for (int k = oldLen; k < d.n; k++) conjPool[k] = new double[16];
        }
        boolean[] conjReady = new boolean[d.n];
        int skinned = 0, rigid = 0, copies = 0;
        double handDev = -1;
        boolean colourKept = true;
        IsoPlayer fpPlayer = d.ap.getIsoGameCharacter() instanceof IsoPlayer p ? p : null;
        FpPose.Request fpReq = fpPlayer == null ? null : FpPose.requests.get(fpPlayer);
        double fpClearW = fpNearClearWeight(fpReq, fpPlayer);
        double[] fpEyeModel = fpReq != null && fpReq.eyeValid ? fpReq.eyeModel : null;
        // skinned entries: the shadow palette with the third-person bones
        for (int i = start; i < end; i++) {
            ModelInstance mi = inst[i];
            Model m = mi == null ? null : mi.model;
            if (m == null || m.isStatic || (fl[i] & shadow) == 0 || !(m.tag instanceof SkinningData sd)) continue;
            int n = sd.numBones(), s = sp[i];
            float[] pal = (float[]) palettes.get(draws);
            if (s < 0 || n <= 0 || (s + n) * 12 > pal.length || s + n > bones.getInt(draws)) throw new ViewpointBridge.DataMiss("shadow palette range");
            if (a == null) {
                a = adjustment(pal, s, sd, d.ap);
                aInv = inverseInto(a, PROC_A_INV);
            }
            int[] map = map(d.sd, sd);
            float[] copy = Arrays.copyOfRange(pal, s * 12, (s + n) * 12);
            int colourBefore = cp[i];
            for (int k = 0; k < d.n && k < map.length; k++) {
                int b = map[k];
                if (d.d[k] == null || b < 0 || b >= n) continue;
                if (!conjReady[k]) {
                    mulInto(a, d.d[k], PROC_TMP1);
                    mulInto(PROC_TMP1, aInv, conjPool[k]);
                    conjReady[k] = true;
                }
                over(copy, b * 12, conjPool[k]);
            }
            int index = (Integer) addPalette.invoke(draws, copy, n);
            sp[i] = index;
            float[] v = (float[]) values.get(draws);
            v[i * stride + indices + 1] = index;
            colourKept &= cp[i] == colourBefore && cp[i] != index;
            if (skinned == 0) handDev = handDeviation((float[]) palettes.get(draws), index, sd, d, aInv);
            skinned++;
        }
        if (a == null) throw new ViewpointBridge.DataMiss("no skinned shadow entry");
        // FP-only colour palette recession: run once per unique colour palette strictly after all shadow copies.
        if (fpClearW > 1e-4 && fpEyeModel != null) {
            float[] pal = (float[]) palettes.get(draws);
            int[] cleared = null;
            int clearedN = 0;
            for (int i = start; i < end; i++) {
                ModelInstance mi = inst[i];
                Model m = mi == null ? null : mi.model;
                if (m == null || m.isStatic || !(m.tag instanceof SkinningData sd)) continue;
                int c = cp[i];
                if (c < 0 || ((fl[i] & shadow) != 0 && c == sp[i])) continue;
                boolean seen = false;
                for (int j = 0; j < clearedN; j++) {
                    if (cleared[j] == c) {
                        seen = true;
                        break;
                    }
                }
                if (seen) continue;
                if (cleared == null) cleared = new int[8];
                else if (clearedN == cleared.length) cleared = Arrays.copyOf(cleared, clearedN * 2);
                cleared[clearedN++] = c;
                applyFpNearClear(pal, c, sd.numBones(), sd.boneIndices, a, fpEyeModel, fpClearW);
            }
        }
        // rigid entries hanging from a moved bone: colour stays, a shadow-only copy carries the third-person bone
        Matrix4f placed = (Matrix4f) place.get(null);
        double[] p = rowMajorInto(placed, PROC_P), pInv = inverseInto(p, PROC_P_INV);
        double rootDev = -1, rootFp = -1;
        IsoPlayer player = (IsoPlayer) d.ap.getIsoGameCharacter();
        int slotCount = slotData != null && slotData.modelData != null ? slotData.modelData.size() : 0;
        for (int i = start; i < end; i++) {
            ModelInstance mi = inst[i];
            if (mi == null && i - start < slotCount) {
                var sub = slotData.modelData.get(i - start);
                if (sub != null) mi = sub.modelInstance;
            }
            Model m = mi == null ? null : mi.model;
            if (m == null || !m.isStatic || (fl[i] & shadow) == 0) continue;
            int bone = attachBone(mi, d.ap, d.n);
            if (bone < 0 || d.d[bone] == null) continue;
            rigid++;
            float[] v = (float[]) values.get(draws);
            double[] matrix = PROC_MAT;
            for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++) matrix[r * 4 + c] = v[i * stride + c * 4 + r];
            if (!conjReady[bone]) {
                mulInto(a, d.d[bone], PROC_TMP1);
                mulInto(PROC_TMP1, aInv, conjPool[bone]);
                conjReady[bone] = true;
            }
            double[] conj = conjPool[bone];
            mulInto(p, conj, PROC_TMP1);
            mulInto(PROC_TMP1, pInv, PROC_TMP2);
            mulInto(PROC_TMP2, matrix, PROC_MOVED);
            append(draws, i, PROC_MOVED);
            copies++;
            fl = (int[]) flags.get(draws);
            v = (float[]) values.get(draws);
            fl[i] &= ~shadow;
            v[i * stride + indices + 3] = fl[i];
            if (player != null && mi == player.primaryHandModel && bone == d.sd.boneIndices.getOrDefault("Bip01_Prop1", -1)) {
                mulInto(p, a, PROC_PA);
                inverseInto(PROC_PA, PROC_PA_INV);
                mulInto(PROC_PA_INV, PROC_MOVED, PROC_TMP1);
                rootDev = distance(PROC_TMP1, d.tp[bone]);
                GripIK.read(d.ap.getModelTransformAt(bone), PROC_FP_BONE);
                mulInto(PROC_PA_INV, matrix, PROC_TMP1);
                rootFp = distance(PROC_TMP1, PROC_FP_BONE);
            }
        }
        last = new Measured(skinned, rigid, copies, moved(d), handDev, rootDev, rootFp, colourKept);
    }

    /** Computes the FP upper-body camera-clearance weight (0..1); fades when looking straight down outside ADS/Sprint. */
    static double fpNearClearWeight(FpPose.Request req, IsoPlayer player) {
        if (!fpTorsoClear || req == null || !req.eyeValid || req.eyeModel == null || req.eyeModel.length < 12) return 0.0;
        boolean priority = req.aiming || req.ads > 0.05 || req.patrolW > 0.25 || (player != null && player.isSprinting());
        if (priority) return 1.0;
        double fy = Math.max(-1.0, Math.min(1.0, -req.eyeModel[6]));
        double pitch = Math.asin(fy);
        double lo = Math.toRadians(-50.0), hi = Math.toRadians(-20.0);
        double u = Math.max(0.0, Math.min(1.0, (pitch - lo) / (hi - lo)));
        double w = 0.75 * u * u * (3.0 - 2.0 * u);
        return req.handgun ? w * 0.65 : w;
    }

    /**
     * Pure helper: recesses upper-torso, clavicle and upper-arm bones backward/downward in the FP-only colour palette
     * along the camera horizontal back and model-down directions (transformed by LegReach adjustment adj). Forearms,
     * hands, weapon attachments and shadowPalette remain untouched.
     */
    public static int applyFpNearClear(float[] pal, int startBone, int boneCount, Map<String, Integer> boneIndices,
                                       double[] adj, double[] eyeModel, double weight) {
        if (pal == null || boneIndices == null || adj == null || eyeModel == null || startBone < 0 || boneCount <= 0
                || weight <= 1e-6 || (startBone + boneCount) * 12 > pal.length || adj.length < 12 || eyeModel.length < 12) {
            return 0;
        }
        double fx = -eyeModel[2], fy = -eyeModel[6], fz = -eyeModel[10];
        double hLen = Math.hypot(fx, fz);
        double bxM, byM, bzM;
        if (hLen > 1e-4) {
            bxM = -fx / hLen;
            byM = 0.0;
            bzM = -fz / hLen;
        } else {
            double len = Math.sqrt(fx * fx + fy * fy + fz * fz);
            if (len < 1e-6) return 0;
            bxM = -fx / len;
            byM = -fy / len;
            bzM = -fz / len;
        }
        // Transform camera-back and model-down unit vectors by adj's upper 3x3 into palette space.
        double bx = adj[0] * bxM + adj[1] * byM + adj[2] * bzM;
        double by = adj[4] * bxM + adj[5] * byM + adj[6] * bzM;
        double bz = adj[8] * bxM + adj[9] * byM + adj[10] * bzM;
        double dx = -adj[1], dy = -adj[5], dz = -adj[9];
        int shifted = 0;
        for (int k = 0; k < FP_CLEAR_BONES.length; k++) {
            Integer b = boneIndices.get(FP_CLEAR_BONES[k]);
            if (b == null || b < 0 || b >= boneCount) continue;
            double back = FP_CLEAR_BACK_CM[k] * GripIK.CM * weight;
            double down = FP_CLEAR_DOWN_CM[k] * GripIK.CM * weight;
            int at = (startBone + b) * 12;
            pal[at + 3] += (float) (bx * back + dx * down);
            pal[at + 7] += (float) (by * back + dy * down);
            pal[at + 11] += (float) (bz * back + dz * down);
            shifted++;
        }
        return shifted;
    }

    /** A of LegReach.apply (shared by every bone outside the legs): palette(head) * skin(head)^-1, row-major 4x4. */
    private static double[] adjustment(float[] pal, int start, SkinningData sd, AnimationPlayer ap) {
        Integer head = sd.boneIndices == null ? null : sd.boneIndices.get("Bip01_Head");
        org.lwjgl.util.vector.Matrix4f[] skin = ap.getSkinTransforms(sd);
        if (head == null || skin == null || head < 0 || head >= skin.length || skin[head] == null) throw new ViewpointBridge.DataMiss("head bone");
        paletteInto(pal, (start + head) * 12, PROC_PAL);
        GripIK.read(skin[head], PROC_SKIN);
        inverseInto(PROC_SKIN, PROC_TMP1);
        mulInto(PROC_PAL, PROC_TMP1, PROC_A);
        for (double x : PROC_A) if (!Double.isFinite(x)) throw new ViewpointBridge.DataMiss("carried body adjustment");
        return PROC_A;
    }

    /** QA: the largest distance (cm) of a checked bone's origin under the new shadow palette from its third-person place. */
    private static double handDeviation(float[] pal, int start, SkinningData sd, Deltas d, double[] aInv) {
        org.lwjgl.util.vector.Matrix4f[] skin = d.ap.getSkinTransforms(sd);
        double worst = 0;
        for (String name : CHECKED) {
            Integer b = sd.boneIndices.get(name), k = d.sd.boneIndices.get(name);
            if (b == null || k == null || b >= skin.length || k >= d.n) continue;
            GripIK.read(d.ap.getModelTransformAt(k), PROC_FP_BONE);
            GripIK.read(skin[b], PROC_SKIN);
            inverseInto(PROC_SKIN, PROC_TMP1);
            mulInto(PROC_TMP1, PROC_FP_BONE, PROC_BIND);
            paletteInto(pal, (start + b) * 12, PROC_PAL);
            mulInto(aInv, PROC_PAL, PROC_TMP1);
            mulInto(PROC_TMP1, PROC_BIND, PROC_PLACED);
            worst = Math.max(worst, distance(PROC_PLACED, d.tp[k]));
        }
        return worst;
    }

    private static double distance(double[] m, double[] n) {
        return Math.sqrt(sq(m[3] - n[3]) + sq(m[7] - n[7]) + sq(m[11] - n[11])) / GripIK.CM;
    }

    private static double sq(double x) { return x * x; }

    private static int moved(Deltas d) {
        int n = 0;
        for (double[] x : d.d) if (x != null) n++;
        return n;
    }

    /**
     * The bone of the character a rigid entry hangs from: the parent bone of its top static instance (ModelManager
     * parents an attachment to the character's model, parts to the weapon), or -1.
     */
    private static int attachBone(ModelInstance mi, AnimationPlayer ap, int n) {
        ModelInstance x = mi;
        for (int depth = 0; depth < 64 && x.parent != null && x.parent.model != null && x.parent.model.isStatic; depth++) x = x.parent;
        boolean onBody = x.parent != null ? x.parent.animPlayer == ap : x.animPlayer == ap;
        return onBody && x.parentBone >= 0 && x.parentBone < n ? x.parentBone : -1;
    }

    /** Bone k of the posed skeleton as a bone of another skinning (clothing), -1 where it has none. */
    private static int[] map(SkinningData from, SkinningData to) {
        Map<SkinningData, int[]> row = MAPS.computeIfAbsent(from, k -> new IdentityHashMap<>());
        int[] map = row.get(to);
        if (map == null) {
            String[] names = NAMES.computeIfAbsent(from, ShadowPose::names);
            map = new int[names.length];
            for (int k = 0; k < names.length; k++) {
                Integer b = names[k] == null || to.boneIndices == null ? null : to.boneIndices.get(names[k]);
                map[k] = b == null ? -1 : b;
            }
            row.put(to, map);
        }
        return map;
    }

    private static String[] names(SkinningData sd) {
        String[] out = new String[sd.numBones()];
        if (sd.boneIndices != null) {
            for (Map.Entry<String, Integer> e : sd.boneIndices.entrySet()) {
                int i = e.getValue();
                if (i >= 0 && i < out.length) out[i] = e.getKey();
            }
        }
        return out;
    }

    /** A palette bone (rows 0-2 of the affine matrix, 12 floats) written into a row-major 4x4 scratch buffer. */
    private static void paletteInto(float[] pal, int at, double[] m) {
        for (int i = 0; i < 12; i++) m[i] = pal[at + i];
        m[12] = 0; m[13] = 0; m[14] = 0; m[15] = 1;
    }

    /** Allocation-free 4x4 row-major product (out must not alias a or b). */
    private static void mulInto(double[] a, double[] b, double[] out) {
        for (int i = 0; i < 4; i++) {
            int r = i * 4;
            double a0 = a[r], a1 = a[r + 1], a2 = a[r + 2], a3 = a[r + 3];
            out[r]     = a0 * b[0] + a1 * b[4] + a2 * b[8]  + a3 * b[12];
            out[r + 1] = a0 * b[1] + a1 * b[5] + a2 * b[9]  + a3 * b[13];
            out[r + 2] = a0 * b[2] + a1 * b[6] + a2 * b[10] + a3 * b[14];
            out[r + 3] = a0 * b[3] + a1 * b[7] + a2 * b[11] + a3 * b[15];
        }
    }

    /** Allocation-free affine 4x4 inverse (out must not alias m). */
    private static double[] inverseInto(double[] m, double[] r) {
        double a = m[0], b = m[1], c = m[2], d = m[4], e = m[5], f = m[6], g = m[8], h = m[9], k = m[10];
        double A = e * k - f * h, B = -(d * k - f * g), C = d * h - e * g;
        double det = a * A + b * B + c * C;
        r[0] = A / det; r[1] = -(b * k - c * h) / det; r[2] = (b * f - c * e) / det;
        r[4] = B / det; r[5] = (a * k - c * g) / det; r[6] = -(a * f - c * d) / det;
        r[8] = C / det; r[9] = -(a * h - b * g) / det; r[10] = (a * e - b * d) / det;
        double m3 = m[3], m7 = m[7], m11 = m[11];
        r[3]  = -(r[0] * m3 + r[1] * m7 + r[2]  * m11);
        r[7]  = -(r[4] * m3 + r[5] * m7 + r[6]  * m11);
        r[11] = -(r[8] * m3 + r[9] * m7 + r[10] * m11);
        r[12] = 0; r[13] = 0; r[14] = 0; r[15] = 1;
        return r;
    }

    /** palette bone := t * palette bone (as ModelDraws.move lays a matrix over a bone), allocation-free. */
    private static void over(float[] pal, int at, double[] t) {
        double b0 = pal[at], b1 = pal[at + 1], b2 = pal[at + 2], b3 = pal[at + 3];
        double b4 = pal[at + 4], b5 = pal[at + 5], b6 = pal[at + 6], b7 = pal[at + 7];
        double b8 = pal[at + 8], b9 = pal[at + 9], b10 = pal[at + 10], b11 = pal[at + 11];
        pal[at]      = (float) (t[0] * b0 + t[1] * b4 + t[2] * b8);
        pal[at + 1]  = (float) (t[0] * b1 + t[1] * b5 + t[2] * b9);
        pal[at + 2]  = (float) (t[0] * b2 + t[1] * b6 + t[2] * b10);
        pal[at + 3]  = (float) (t[0] * b3 + t[1] * b7 + t[2] * b11 + t[3]);
        pal[at + 4]  = (float) (t[4] * b0 + t[5] * b4 + t[6] * b8);
        pal[at + 5]  = (float) (t[4] * b1 + t[5] * b5 + t[6] * b9);
        pal[at + 6]  = (float) (t[4] * b2 + t[5] * b6 + t[6] * b10);
        pal[at + 7]  = (float) (t[4] * b3 + t[5] * b7 + t[6] * b11 + t[7]);
        pal[at + 8]  = (float) (t[8] * b0 + t[9] * b4 + t[10] * b8);
        pal[at + 9]  = (float) (t[8] * b1 + t[9] * b5 + t[10] * b9);
        pal[at + 10] = (float) (t[8] * b2 + t[9] * b6 + t[10] * b10);
        pal[at + 11] = (float) (t[8] * b3 + t[9] * b7 + t[10] * b11 + t[11]);
    }

    /** JOML (column vectors) as the row-major 4x4 of GripIK. */
    private static double[] rowMajorInto(Matrix4f m, double[] out) {
        for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++) out[r * 4 + c] = m.get(c, r);
        return out;
    }

    /**
     * A shadow-only copy of record src with another matrix, appended the way ModelDraws.add appends a record (its
     * arrays doubled when full); the copy keeps src's palettes, cull, material, fade, sphere and flags except colour,
     * motion, outline and target.
     */
    private static void append(Object draws, int src, double[] matrix) throws ReflectiveOperationException {
        int n = count.getInt(draws);
        if (n == ((Object[]) meshes.get(draws)).length) {
            int size = n * 2;
            for (Field f : objFields) {
                Object[] old = (Object[]) f.get(draws);
                f.set(draws, Arrays.copyOf(old, size));
            }
            values.set(draws, Arrays.copyOf((float[]) values.get(draws), size * stride));
            for (Field f : intFields) {
                f.set(draws, Arrays.copyOf((int[]) f.get(draws), size));
            }
        }
        Object[] me = (Object[]) meshes.get(draws), in = (Object[]) instances.get(draws), tx = (Object[]) textures.get(draws),
                it = (Object[]) items.get(draws), ky = (Object[]) keys.get(draws);
        float[] v = (float[]) values.get(draws);
        int[] pa = (int[]) palette.get(draws), sp = (int[]) shadowPalette.get(draws), cu = (int[]) cull.get(draws),
                fl = (int[]) flags.get(draws), ma = (int[]) material.get(draws), pr = (int[]) previous.get(draws);
        int i = n;
        me[i] = me[src];
        in[i] = in[src];
        tx[i] = tx[src];
        it[i] = it[src];
        ky[i] = null;
        System.arraycopy(v, src * stride, v, i * stride, stride);
        for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++) v[i * stride + c * 4 + r] = (float) matrix[r * 4 + c];
        pa[i] = pa[src];
        sp[i] = sp[src];
        cu[i] = cu[src];
        ma[i] = ma[src];
        pr[i] = -1;
        fl[i] = (fl[src] & ~(colour | motion | behind | target)) | shadow;
        v[i * stride + indices] = pa[i];
        v[i * stride + indices + 1] = sp[i];
        v[i * stride + indices + 2] = pr[i];
        v[i * stride + indices + 3] = fl[i];
        count.setInt(draws, n + 1);
    }

    /** QA: the state and the last first-person capture. */
    static String info() {
        Deltas d = latest;
        return "status=" + status + " enabled=" + enabled + " ready=" + ready + " captures=" + captures + " stale=" + stale
                + " staleNone=" + staleNone + " staleOld=" + staleOld + " stalePlayer=" + stalePlayer + " foreign=" + FpPose.foreign
                + " misses=" + misses + " errors=" + errors + " poseAge=" + (d == null ? "none" : String.valueOf(FpRecoil.worldFrame() - d.frame))
                + " last={" + last + "}";
    }

    @Patch(className = "viewpoint.models.ModelCapture", methodName = "capture", strictMatch = true)
    public static class Capture {
        @Patch.OnEnter
        public static void enter(@Patch.Argument(0) Object frame, @Patch.Argument(1) ModelSlotRenderData slotData,
                                 @Patch.Argument(2) IsoGameCharacter character) {
            VpSwapAtomicity.enter(slotData, character);
            ShadowPose.enter(frame, character);
        }

        @Patch.OnExit
        public static void exit(@Patch.Argument(1) ModelSlotRenderData slotData, @Patch.Argument(2) IsoGameCharacter character,
                                @Patch.Return boolean completed) {
            ShadowPose.exit(slotData, character, completed);
            VpSwapAtomicity.exit(slotData, character, completed);
        }
    }
}
