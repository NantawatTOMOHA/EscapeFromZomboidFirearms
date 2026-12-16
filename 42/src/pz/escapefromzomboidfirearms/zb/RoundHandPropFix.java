package pz.escapefromzomboidfirearms.zb;

import java.lang.ref.WeakReference;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.WeakHashMap;
import me.zed_0xff.zombie_buddy.Exposer;
import me.zed_0xff.zombie_buddy.Patch;
import org.lwjgl.util.vector.Matrix4f;
import se.krka.kahlua.vm.KahluaTable;
import zombie.characters.IsoGameCharacter;
import zombie.core.skinnedmodel.ModelManager;
import zombie.core.skinnedmodel.animation.AnimatorsBoneTransform;
import zombie.core.skinnedmodel.animation.AnimationMultiTrack;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.animation.AnimationTrack;
import zombie.core.skinnedmodel.model.Model;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.SkinningData;
import zombie.inventory.InventoryItem;
import zombie.inventory.types.HandWeapon;
import zombie.scripting.ScriptManager;
import zombie.scripting.objects.ModelScript;

/**
 * Helper for round-by-round reload prop tracking, loading-hand finger curl,
 * fire-mode selector thumb gesture, and third-person/underbarrel moving part transforms.
 */
@Exposer.LuaClass(name = "TWRoundHandPropFixNative")
public final class RoundHandPropFix implements WeaponPartTransforms.Source {
    private static final double M203_OPEN_LOAD_UNITS = 0.0894 * GripIK.U;
    private static final double M203_OPEN_UNLOAD_FIRST_UNITS = 0.0644 * GripIK.U;
    private static final double M203_OPEN_UNLOAD_FULL_UNITS = 0.0840 * GripIK.U;
    private static final String MOD_PREFIX = "EscapeFromZomboidFirearms.";
    private static final String M203_WHOLE_MODEL = MOD_PREFIX + "M_6357c98711fb55120211f7e1";
    private static final String M203_WHOLE_MESH = "TW/6357c98711fb55120211f7e1";
    private static final String M203_BODY_MODEL = MOD_PREFIX + "M_6357c98711fb55120211f7e1_body";
    private static final String M203_TUBE_MODEL = MOD_PREFIX + "M_6357c98711fb55120211f7e1_tube";
    private static final String M203_TUBE_MESH = "6357c98711fb55120211f7e1_tube";
    private static final String RSHG2_SPENT_ITEM = MOD_PREFIX + "RSHG2_SPENT";
    private static final String RSHG2_SPENT_HAND_MODEL = MOD_PREFIX + "M_676bf44c5539167c3603e869_P00";
    private static final String CHAMBER_PREFIX = "tw_chamber_";

    private static final Map<String, String> CHAMBER_PARENT_BONES = Map.of(
            "MP431C", "mod_barrel",
            "MP43SAWED", "mod_barrel",
            "MP18", "mod_barrel",
            "CR50DS", "mod_magazine",
            "CR200DS", "mod_magazine",
            "RSH12", "mod_magazine",
            "MTS255", "mod_magazine"
    );

    private static final Map<String, String> HANDLE_MODEL_BONES = Map.of(
            MOD_PREFIX + "MB_62811cd7308cb521f87a8f99_handle", "weapon_bolt_rotation 1",
            MOD_PREFIX + "MB_673cb4054ff4aa8f86076f4a_handle", "mod_charge_axis"
    );

    private record M203Split(IsoGameCharacter owner, ModelInstance root, Model original, Model replacement,
                             String anchor, WeakReference<ModelInstance> tubeChild) { }
    private record SlotBinding(String path, double[] placement) { }
    private record WeaponBindings(HandWeapon item, KahluaTable source, Map<String, SlotBinding> byAnchor) { }

    private static final Map<ModelInstance, M203Split> m203Splits = new WeakHashMap<>();
    private static final Map<IsoGameCharacter, WeaponBindings> weaponBindings = new WeakHashMap<>();
    private static final Map<IsoGameCharacter, WeakReference<ModelInstance>> spentTubeModels = new WeakHashMap<>();

    private static volatile long rightHandRoundProps;
    private static volatile long leftHandRoundProps;
    private static volatile long m203TubeMoves;
    private static volatile long manualPartMoves;
    private static volatile long spentTubeAttaches;

    static {
        WeaponPartTransforms.register("round hand and launcher parts", new RoundHandPropFix());
    }

    private RoundHandPropFix() { }

    public static long rightHandProps() { return rightHandRoundProps; }
    public static long leftHandProps() { return leftHandRoundProps; }
    public static long m203Moves() { return m203TubeMoves; }
    public static long manualMoves() { return manualPartMoves; }
    public static long spentTubeCount() { return spentTubeAttaches; }

    /** Heaviest playing TWRound_* clip name on this animation player, or null. */
    static String activeRoundClip(AnimationPlayer ap) {
        AnimationMultiTrack mt = ap == null ? null : ap.getMultiTrack();
        if (mt == null) return null;
        String best = null;
        float bestW = 0f;
        for (AnimationTrack t : mt.getTracks()) {
            if (t == null || t.getClip() == null || t.getClip().name == null) continue;
            String n = t.getClip().name;
            float w = t.getBlendWeight();
            if (n.startsWith("TWRound_") && w > bestW) {
                bestW = w;
                best = n;
            }
        }
        return best;
    }

    /** True when the active round-by-round reload loads cartridges with the right hand (Mosin, SKS, MXLR). */
    static boolean isRightHandRoundClip(AnimationPlayer ap, IsoGameCharacter c) {
        if (c != null && "R".equals(c.getVariableString("TWRoundLoadingHand"))) return true;
        String clip = activeRoundClip(ap);
        if (clip == null) return false;
        return clip.contains("_mosin_") || clip.contains("_mosin_inf_")
                || clip.contains("_sks_") || clip.contains("_marlin_") || clip.contains("_mxlr_");
    }

    /** Blend weight of any playing left-hand third-person manual clip (TWManual_L_*). */
    static double manualLeftWeight(AnimationPlayer ap) {
        AnimationMultiTrack mt = ap == null ? null : ap.getMultiTrack();
        if (mt == null) return 0.0;
        double sum = 0.0;
        for (AnimationTrack t : mt.getTracks()) {
            if (t == null || t.getClip() == null || t.getClip().name == null) continue;
            if (t.getClip().name.startsWith("TWManual_L_")) sum += t.getBlendWeight();
        }
        return Math.min(1.0, sum);
    }

    /** Blend weight of any playing transient launcher clip (TWL_RSHG_FireDiscard_* or TWL_Switch_*). */
    static double transientLauncherWeight(AnimationPlayer ap) {
        AnimationMultiTrack mt = ap == null ? null : ap.getMultiTrack();
        if (mt == null) return 0.0;
        double sum = 0.0;
        for (AnimationTrack t : mt.getTracks()) {
            if (t == null || t.getClip() == null || t.getClip().name == null) continue;
            String n = t.getClip().name;
            if (n.startsWith("TWL_RSHG_FireDiscard_") || n.startsWith("TWL_Switch_")) {
                sum += t.getBlendWeight();
            }
        }
        return Math.min(1.0, sum);
    }

    /**
     * Left-hand support release weight during round-by-round reloads, left-hand manual actions,
     * and transient launcher discard/switch clips. Right-hand loaders and right-hand bolt/lever
     * cycles keep the support hand firmly on the forend.
     */
    static double leftRoundRelease(boolean roundRelease, boolean acting, AnimationPlayer ap, IsoGameCharacter c,
                                   double away, double near, double far) {
        if (!roundRelease) return 0.0;
        double trW = transientLauncherWeight(ap);
        if (trW > 1e-4) return trW;
        if (!acting) return 0.0;
        double manualL = manualLeftWeight(ap);
        if (manualL > 1e-4) return manualL;
        if (isRightHandRoundClip(ap, c)) return 0.0;
        return GripIK.roundWeight(ap) * GripIK.smooth((away - near) / (far - near));
    }

    /**
     * Places Bip01_Prop2 on the actual loading hand (right hand for Mosin/SKS/MXLR, left hand
     * for shotguns, revolvers, and break-actions) and curls the loading hand's fingers to pinch
     * the loose round while the round prop is visible.
     */
    static boolean placeRoundProp(SkinningData sd, AnimatorsBoneTransform[] bt, double[][] model,
                                  AnimationPlayer ap, IsoGameCharacter c, boolean enabled,
                                  double leftRf, double[] magWorld,
                                  double[] HL, double[] Hn, double[] HR, double[] rH,
                                  Matrix4f tmp, double[] tmpL) {
        if (!enabled || magWorld != null || sd == null || bt == null) return false;
        int n = Math.min(sd.numBones(), bt.length);
        int r2 = GripIK.index(sd, "Bip01_Prop2");
        if (r2 < 0 || r2 >= n || GripIK.parent(sd, r2) < 0) return false;
        boolean right = isRightHandRoundClip(ap, c);
        double rf = right ? GripIK.roundWeight(ap) : leftRf;
        if (rf <= 1e-4) return false;

        double[] refHand = right ? HR : HL;
        double[] curHand = right ? rH : Hn;
        double[] onHand = GripIK.mulNew(curHand, GripIK.mulNew(GripIK.inverse(refHand), model[r2]));
        double[] round = model[r2].clone();
        GripIK.setPos(round, GripIK.lerp(GripIK.pos(model[r2]), GripIK.pos(onHand), rf));
        GripIK.setRotation(round, GripIK.slerp(GripIK.unitRotation(model[r2]), GripIK.unitRotation(onHand), rf),
                GripIK.columnScales(model[r2]));
        GripIK.mul(GripIK.inverse(model[GripIK.parent(sd, r2)]), round, tmpL);
        bt[r2].set(GripIK.write(tmpL, tmp));
        if (right) {
            rightHandRoundProps++;
        } else {
            leftHandRoundProps++;
        }

        if (RoundReloadProp.isActive(c) && rf > 0.25) {
            curlLoadingFingers(sd, bt, right ? "R" : "L", Math.min(1.0, rf), tmp);
        }
        return true;
    }

    /** Gently closes the loading hand's thumb and fingers into a +Z palm pinch around a carried cartridge. */
    private static void curlLoadingFingers(SkinningData sd, AnimatorsBoneTransform[] bt,
                                           String side, double weight, Matrix4f tmp) {
        int n = Math.min(sd.numBones(), bt.length);
        int f0 = GripIK.index(sd, "Bip01_" + side + "_Finger0");
        int f1 = GripIK.index(sd, "Bip01_" + side + "_Finger1");
        double thumbSign = "R".equals(side) ? -1.0 : 1.0;
        // On both L and R PZ hands, Finger1 +X curls into the +Z palm cup via positive rotation about [0, -1, 0].
        if (f1 >= 0 && f1 < n) {
            rotateLocalFinger(bt[f1], new double[] {0, -1, 0}, Math.toRadians(42.0 * weight), tmp);
        }
        if (f0 >= 0 && f0 < n) {
            rotateLocalFinger(bt[f0], new double[] {0, -1, 0}, Math.toRadians(22.0 * weight), tmp);
            rotateLocalFinger(bt[f0], new double[] {0, 0, 1}, Math.toRadians(18.0 * weight * thumbSign), tmp);
        }
    }

    /**
     * Damps excessive downward muzzle dip during third-person GP-25/GP-34 reloads so the
     * host AK buttstock does not flip vertically over the character's right shoulder.
     * Carries weapon, hands, and carried grenade rigidly together; never alters first person.
     */
    static void dampUbglButtstockFlip(SkinningData sd, AnimatorsBoneTransform[] bt, double[][] model,
                                      AnimationPlayer ap, IsoGameCharacter c, FpPose.Request fpr,
                                      boolean enabled, int prop, double[] LC, int ua, int fa, int lh,
                                      double[] UAnCur, double[] FAnCur, double[] rFA, int rh,
                                      double[] Pn, double[] rH, double[] Hn, double[] magWorld,
                                      Matrix4f tmp, double[] tmpL) {
        if (!enabled || sd == null || bt == null || ap == null || c == null || Pn == null || rH == null || Hn == null) return;
        if (AnimOptOut.blocks(c)) return;
        if (fpr != null && fpr.fpW > 0.05) return;
        AnimationMultiTrack mt = ap.getMultiTrack();
        if (mt == null) return;
        double ubglW = 0.0;
        for (AnimationTrack t : mt.getTracks()) {
            if (t == null || t.getClip() == null || t.getClip().name == null) continue;
            String n = t.getClip().name;
            if (n.startsWith("TWL_") && (n.contains("_gp25_") || n.contains("_gp34_"))) {
                ubglW += t.getBlendWeight();
            }
        }
        ubglW = Math.min(1.0, ubglW);
        if (ubglW <= 1e-3) return;

        // Prop1 column 1 is the barrel forward axis in PZ model space (+Y up).
        double[] bore = GripIK.normalize(new double[] {Pn[1], Pn[5], Pn[9]});
        double pitchDeg = Math.toDegrees(Math.asin(Math.max(-1.0, Math.min(1.0, bore[1]))));
        if (pitchDeg >= -14.0) return;

        // Rotate muzzle upward (+Y) around horizontal axis cross(bore, worldUp) pivoted at right wrist.
        double[] axis = GripIK.cross(bore, new double[] {0, 1, 0});
        if (GripIK.norm(axis) < 1e-6) return;
        axis = GripIK.normalize(axis);
        double deltaRad = Math.toRadians((-14.0 - pitchDeg) * 0.55) * GripIK.smooth(ubglW);
        double[] pivot = GripIK.pos(rH);
        double[] rot = GripIK.rigid(axis, deltaRad, new double[] {0, 0, 0});
        double[] toOrigin = new double[] {1, 0, 0, -pivot[0], 0, 1, 0, -pivot[1], 0, 0, 1, -pivot[2], 0, 0, 0, 1};
        double[] back = new double[] {1, 0, 0, pivot[0], 0, 1, 0, pivot[1], 0, 0, 1, pivot[2], 0, 0, 0, 1};
        double[] delta = GripIK.mulNew(back, GripIK.mulNew(rot, toOrigin));

        double[] PnNew = GripIK.mulNew(delta, Pn);
        double[] rHNew = GripIK.mulNew(delta, rH);
        double[] lGoal = GripIK.mulNew(delta, Hn);

        double[] UAn = new double[16], FAn = new double[16], HnNew = new double[16];
        GripIK.solveArm(UAnCur != null ? UAnCur : model[ua], FAnCur != null ? FAnCur : model[fa], Hn, lGoal, UAn, FAn, HnNew);

        int n = Math.min(sd.numBones(), bt.length);
        if (prop >= 0 && prop < n && GripIK.parent(sd, prop) >= 0) {
            GripIK.mul(GripIK.inverse(model[GripIK.parent(sd, prop)]), PnNew, tmpL);
            bt[prop].set(GripIK.write(tmpL, tmp));
            System.arraycopy(PnNew, 0, Pn, 0, 16);
        }
        if (rh >= 0 && rh < n && rFA != null) {
            GripIK.mul(GripIK.inverse(rFA), rHNew, tmpL);
            bt[rh].set(GripIK.write(tmpL, tmp));
            System.arraycopy(rHNew, 0, rH, 0, 16);
        }
        if (LC != null && ua >= 0 && fa >= 0 && lh >= 0 && lh < n) {
            GripIK.mul(GripIK.inverse(LC), UAn, tmpL);
            bt[ua].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(UAn), FAn, tmpL);
            bt[fa].set(GripIK.write(tmpL, tmp));
            GripIK.mul(GripIK.inverse(FAn), HnNew, tmpL);
            bt[lh].set(GripIK.write(tmpL, tmp));
            System.arraycopy(HnNew, 0, Hn, 0, 16);
        }
        int p2 = GripIK.index(sd, "Bip01_Prop2");
        if (p2 >= 0 && p2 < n && GripIK.parent(sd, p2) >= 0) {
            double[] p2Src = magWorld != null ? magWorld : model[p2];
            double[] p2New = GripIK.mulNew(delta, p2Src);
            GripIK.mul(GripIK.inverse(model[GripIK.parent(sd, p2)]), p2New, tmpL);
            bt[p2].set(GripIK.write(tmpL, tmp));
        }
    }

    /** Adds visible right-thumb and subtle wrist deflection toward the selector during fire-mode switch gestures. */
    static void applySelectorThumb(SkinningData sd, AnimatorsBoneTransform[] bt,
                                   double[] mgR, double rightActW, Matrix4f tmp) {
        if (sd == null || bt == null || mgR == null || mgR.length < 18 || rightActW <= 1e-3) return;
        int n = Math.min(sd.numBones(), bt.length);
        double w = GripIK.smooth(Math.max(0.0, Math.min(1.0, rightActW)));
        // mgR[1] is the target selector's lateral coordinate in weapon space (+X left thumb side, -X right side).
        double sideSign = (mgR[1] >= 0.0) ? 1.0 : -1.0;
        int rh = GripIK.index(sd, "Bip01_R_Hand");
        if (rh >= 0 && rh < n) {
            rotateLocalFinger(bt[rh], new double[] {1, 0, 0}, Math.toRadians(11.0 * w * sideSign), tmp);
            rotateLocalFinger(bt[rh], new double[] {0, 1, 0}, Math.toRadians(8.0 * w * sideSign), tmp);
        }
        int rf0 = GripIK.index(sd, "Bip01_R_Finger0");
        if (rf0 >= 0 && rf0 < n) {
            rotateLocalFinger(bt[rf0], new double[] {0, 1, 0}, Math.toRadians(38.0 * w * sideSign), tmp);
            rotateLocalFinger(bt[rf0], new double[] {0, 0, 1}, Math.toRadians(-22.0 * w), tmp);
        }
    }

    private static void rotateLocalFinger(AnimatorsBoneTransform t, double[] axis, double angle, Matrix4f tmp) {
        if (t == null || Math.abs(angle) < 1e-5) return;
        t.getMatrix(tmp);
        double[] local = GripIK.read(tmp, new double[16]);
        double[] rot = GripIK.rigid(axis, angle, new double[] {0, 0, 0});
        double[] next = GripIK.mulNew(local, rot);
        GripIK.setPos(next, GripIK.pos(local));
        t.set(GripIK.write(next, tmp));
    }

    // --- WeaponPartTransforms.Source: strictly read-only M203 sliding barrel & 3P manual-cycle moving parts ---

    @Override
    public double[] local(ModelInstance mi) {
        if (mi == null) return null;
        IsoGameCharacter owner = mi.character;
        if (owner == null) {
            ModelInstance p = mi.parent;
            for (int i = 0; p != null && i < 16; i++, p = p.parent) {
                if (p.character != null) { owner = p.character; break; }
            }
        }
        if (owner == null) return null;
        String meshName = ReloadVisualProbe.name(mi);
        if (meshName != null && meshName.contains(M203_TUBE_MESH)) {
            return m203TubeTransform(owner);
        }
        return manualPartTransform3p(owner, mi);
    }

    static boolean isM203WholeModel(String meshName, String fullType) {
        if (M203_BODY_MODEL.equals(fullType) || M203_TUBE_MODEL.equals(fullType)) return false;
        if (meshName != null && (meshName.endsWith("_body") || meshName.endsWith("_tube"))) return false;
        if (M203_WHOLE_MESH.equals(meshName)) return true;
        return fullType != null && (M203_WHOLE_MODEL.equals(fullType) || fullType.startsWith(M203_WHOLE_MODEL + "_"));
    }

    private static boolean isM203Whole(ModelScript ms) {
        return ms != null && isM203WholeModel(ms.getMeshName(), ms.getScriptObjectFullType());
    }

    private static String snowShader(ModelInstance root) {
        String shader = root == null || root.modelScript == null ? null : root.modelScript.getShaderName();
        return shader != null && (shader.startsWith("isnow_item_") || shader.startsWith("isnow_itemd_")) ? shader : null;
    }

    private static Model loadStaticModel(String fullType, String shaderOverride) {
        ModelScript script = ScriptManager.instance.getModelScript(fullType);
        ModelManager mm = ModelManager.instance;
        if (script == null || mm == null || script.getMeshName() == null) return null;
        String shader = shaderOverride == null ? script.getShaderName() : shaderOverride;
        Model model = mm.tryGetLoadedModel(script.getMeshName(), script.getTextureName(), true, shader, false);
        if (model == null) {
            mm.loadStaticModel(script.getMeshName(), script.getTextureName(), shader);
            model = mm.getLoadedModel(script.getMeshName(), script.getTextureName(), true, shader);
        }
        return model != null && model.isReady() && model.mesh != null && model.mesh.isReady() ? model : null;
    }

    private static void rollbackM203Split(ModelInstance sub, M203Split ps) {
        if (sub != null && ps.original != null && sub.model == ps.replacement) {
            sub.model = ps.original;
        }
        ModelInstance tc = ps.tubeChild == null ? null : ps.tubeChild.get();
        if (tc != null && ps.root != null && ps.root.sub != null) {
            ps.root.sub.remove(tc);
        }
    }

    /**
     * Main-thread installer and rollback for the M203 receiver-body + sliding-tube split.
     * Called from Lua on OnPlayerUpdate / observer ticks so render-prep stays strictly read-only.
     */
    public static synchronized void syncM203Split(IsoGameCharacter c) {
        if (c == null) return;
        syncSpentTube(c);
        ModelInstance root = c.primaryHandModel;
        for (var e : new ArrayList<>(m203Splits.entrySet())) {
            ModelInstance sub = e.getKey();
            M203Split ps = e.getValue();
            if (ps.owner != c && ps.root != root) continue;
            if (root == null || ps.root != root || root.sub == null
                    || !root.sub.contains(sub) || sub.model != ps.replacement) {
                m203Splits.remove(sub);
                rollbackM203Split(sub, ps);
            } else if (!java.util.Objects.equals(sub.attachmentNameParent, ps.anchor)) {
                ModelInstance tc = ps.tubeChild.get();
                if (tc != null && root.sub.contains(tc)) tc.attachmentNameParent = sub.attachmentNameParent;
                m203Splits.put(sub, new M203Split(c, root, ps.original, ps.replacement, sub.attachmentNameParent, ps.tubeChild));
            }
        }
        if (root == null || root.sub == null) return;
        String snow = snowShader(root);
        for (ModelInstance sub : root.sub.toArray(ModelInstance[]::new)) {
            if (sub == null || sub.model == null || !sub.model.isReady() || m203Splits.containsKey(sub)) continue;
            if (!isM203Whole(sub.modelScript)) continue;
            Model body = loadStaticModel(M203_BODY_MODEL, snow);
            Model tube = loadStaticModel(M203_TUBE_MODEL, snow);
            if (body == null || tube == null) continue;
            ModelInstance child = ModelManager.instance.addStatic(root, M203_TUBE_MODEL, sub.attachmentNameSelf, sub.attachmentNameParent);
            if (child == null) continue;
            if (snow != null) child.model = tube;
            Object rootOwner = root.getOwner();
            if (rootOwner != null) child.setOwner(rootOwner);
            m203Splits.put(sub, new M203Split(c, root, sub.model, body, sub.attachmentNameParent, new WeakReference<>(child)));
            sub.model = body;
        }
    }

    /**
     * Main-thread attachment and rollback of the spent RShG-2 tube mesh on Bip01_Prop1.
     * Engine addEquippedModelInstance omits static hand models for non-HandWeapon items
     * outside overrideHandModels timed actions; attaching the launcher hand model keeps
     * the spent tube visible throughout the fire-and-discard clip and while carried.
     */
    public static synchronized void syncSpentTube(IsoGameCharacter c) {
        if (c == null) return;
        ModelManager.ModelSlot slot = c.legsSprite == null ? null : c.legsSprite.modelSlot;
        InventoryItem primary = c.getPrimaryHandItem();
        boolean want = primary != null
                && RSHG2_SPENT_ITEM.equals(primary.getFullType())
                && !c.isHideWeaponModel()
                && !c.isHideEquippedHandR();
        WeakReference<ModelInstance> ref = spentTubeModels.get(c);
        ModelInstance prev = ref == null ? null : ref.get();
        if (!want) {
            if (prev != null) {
                if (slot != null) {
                    if (slot.sub != null) slot.sub.remove(prev);
                    if (slot.model != null && slot.model.sub != null) slot.model.sub.remove(prev);
                }
                if (c.primaryHandModel == prev) c.primaryHandModel = null;
            }
            spentTubeModels.remove(c);
            return;
        }
        if (c.primaryHandModel != null) {
            if (c.primaryHandModel == prev && slot != null && slot.sub != null && slot.sub.contains(prev)) return;
            if (prev != null && c.primaryHandModel != prev) spentTubeModels.remove(c);
            return;
        }
        if (slot == null || slot.model == null) return;
        ModelScript script = ScriptManager.instance.getModelScript(RSHG2_SPENT_HAND_MODEL);
        ModelManager mm = ModelManager.instance;
        if (script == null || mm == null || script.getMeshName() == null) return;
        ModelInstance mi = mm.addStatic(slot, script.getMeshName(), script.getTextureName(),
                "Bip01_Prop1", script.getShaderName());
        if (mi == null) return;
        mi.applyModelScriptScale(RSHG2_SPENT_HAND_MODEL);
        c.primaryHandModel = mi;
        spentTubeModels.put(c, new WeakReference<>(mi));
        spentTubeAttaches++;
    }

    /** Re-attaches the spent tube mesh right after engine hand-model rebuilds with no blank frame. */
    @Patch(className = "zombie.core.skinnedmodel.ModelManager", methodName = "ResetCharacterEquippedHands")
    public static class SpentTubeEquipped {
        @Patch.OnExit
        public static void exit(@Patch.Argument(0) Object c) {
            if (c instanceof IsoGameCharacter chr) RoundHandPropFix.syncSpentTube(chr);
        }
    }

    /**
     * Keeps finished non-looped sub-layer reload, launcher, and manual-action tracks alive in
     * LiveAnimationTrackEntries while their AnimLayer node cross-fades out, preventing the
     * root idle or low-ready layer from bleeding through between consecutive reload stages.
     */
    @Patch(className = "zombie.core.skinnedmodel.animation.AnimationTrack", methodName = "isFinished", strictMatch = true)
    public static class KeepFinishedReloadTrack {
        @Patch.OnExit
        public static void exit(@Patch.This Object self, @Patch.Return(readOnly = false) boolean finished) {
            if (finished && RoundHandPropFix.shouldKeepFinishedTrack(self)) {
                finished = false;
            }
        }
    }

    public static boolean shouldKeepFinishedTrack(Object self) {
        if (!ModLua.present() || !(self instanceof AnimationTrack track)) return false;
        int layer = track.getLayerIdx();
        if (layer <= 0 || track.isRagdoll()) return false;
        float w = track.getBlendWeight();
        if (w <= 0.01f) return false;
        String clipName = track.getClip() == null ? null : track.getClip().name;
        boolean activeReloadVar = false;
        if (clipName == null || !(clipName.startsWith("TWRound_") || clipName.startsWith("TWL_") || clipName.startsWith("TWManual_"))) {
            zombie.core.skinnedmodel.advancedanimation.AnimLayer al = track.animLayer;
            zombie.core.skinnedmodel.advancedanimation.IAnimationVariableSource vs = al == null ? null : al.getVariableSource();
            if (vs != null && (vs.getVariableBoolean("isLoading") || vs.getVariableBoolean("isRacking") || vs.getVariableBoolean("isUnloading"))) {
                String rk = vs.getVariableString("TWRoundKind");
                String lk = vs.getVariableString("TWLauncherKind");
                activeReloadVar = (rk != null && !rk.isEmpty()) || (lk != null && !lk.isEmpty());
            }
        }
        return shouldKeepFinishedClipName(clipName, layer, w, false, activeReloadVar);
    }

    public static boolean shouldKeepFinishedClipName(String clipName, int layerIdx, float blendWeight,
                                                     boolean ragdoll, boolean activeReloadVar) {
        if (layerIdx <= 0 || ragdoll || blendWeight <= 0.01f) return false;
        if (clipName != null && (clipName.startsWith("TWRound_") || clipName.startsWith("TWL_") || clipName.startsWith("TWManual_"))) {
            return true;
        }
        return activeReloadVar;
    }

    /**
     * Sub-layer AnimLayer.FindTransitioningLiveAnimNode collects outgoing nodes only when an
     * AnimState transition sets transitioningOut, ignoring intra-state variable switches such as
     * chained launcher and round-reload stages inside player/actions. Expose deactivated mod
     * action nodes with explicit m_Transitions to TransitionNodeProxy so authored stage crossfades
     * apply instead of falling back to the 0.30 s entry blend.
     */
    @Patch(className = "zombie.core.skinnedmodel.advancedanimation.AnimLayer", methodName = "FindTransitioningLiveAnimNode")
    public static class SubLayerActionTransitions {
        @Patch.OnExit
        public static void exit(@Patch.This Object self, @Patch.Argument(0) Object proxy, @Patch.Argument(1) boolean isRootLayer) {
            if (!isRootLayer) {
                RoundHandPropFix.collectSubLayerOutgoingTransitions(self, proxy);
            }
        }
    }

    public static boolean isChainedActionNodeName(String name) {
        return name != null && (name.contains("_TWL_") || name.contains("_TWRound_"));
    }

    public static void collectSubLayerOutgoingTransitions(Object layerObj, Object proxyObj) {
        if (!ModLua.present() || !(layerObj instanceof zombie.core.skinnedmodel.advancedanimation.AnimLayer layer)
                || !(proxyObj instanceof zombie.core.utils.TransitionNodeProxy proxy)) {
            return;
        }
        if (!"actions".equals(layer.getCurrentStateName())) {
            return;
        }
        java.util.List<zombie.core.skinnedmodel.advancedanimation.LiveAnimNode> liveNodes = layer.getLiveAnimNodes();
        if (liveNodes == null || liveNodes.isEmpty() || proxy.allOutgoingNodes == null) {
            return;
        }
        for (int i = 0; i < liveNodes.size(); i++) {
            zombie.core.skinnedmodel.advancedanimation.LiveAnimNode node = liveNodes.get(i);
            if (node == null || !node.wasDeactivated()) continue;
            if (!isChainedActionNodeName(node.getName())) continue;
            zombie.core.skinnedmodel.advancedanimation.AnimNode src = node.getSourceNode();
            if (src == null || src.transitions == null || src.transitions.isEmpty()) continue;
            boolean already = false;
            for (int j = 0; j < proxy.allOutgoingNodes.size(); j++) {
                zombie.core.utils.TransitionNodeProxy.NodeLayerPair pair = proxy.allOutgoingNodes.get(j);
                if (pair != null && pair.liveAnimNode != null && pair.liveAnimNode.getSourceNode() == src) {
                    already = true;
                    break;
                }
            }
            if (!already) {
                proxy.allOutgoingNodes.add(proxy.allocNodeLayerPair(node, layer));
            }
        }
    }

    /** Main-thread snapshot of held weapon attachment slot paths for 3P manual-action descendant lookup. */
    public static synchronized void syncManualBindings(IsoGameCharacter c, Object itemObj, KahluaTable table) {
        if (c == null) return;
        if (!(itemObj instanceof HandWeapon item) || table == null || c.getPrimaryHandItem() != item) {
            weaponBindings.remove(c);
            return;
        }
        WeaponBindings old = weaponBindings.get(c);
        if (old != null && old.item == item && old.source == table) return;
        Map<String, SlotBinding> map = new LinkedHashMap<>();
        for (int i = 1; table.rawget(i) instanceof KahluaTable row; i++) {
            Object a = row.rawget("anchor");
            Object p = row.rawget("path");
            Object m = row.rawget("matrix");
            if (!(a instanceof String anchor) || !(p instanceof String path) || !(m instanceof KahluaTable mt)) continue;
            double[] vals = new double[12];
            boolean ok = true;
            for (int k = 0; k < 12; k++) {
                if (!(mt.rawget(k + 1) instanceof Number n) || !Double.isFinite(n.doubleValue())) { ok = false; break; }
                vals[k] = n.doubleValue();
            }
            if (ok) map.put(anchor, new SlotBinding(path, GripIK.rows(vals, 0)));
        }
        weaponBindings.put(c, new WeaponBindings(item, table, Map.copyOf(map)));
    }

    static boolean shouldSkipManual3p(boolean breakopenReloadOpen, String trackName) {
        if (breakopenReloadOpen) return true;
        return trackName != null && trackName.endsWith(":Close");
    }

    static String matchSlotBone(String path, Map<String, String> slots) {
        if (path == null || slots == null) return null;
        for (var slot : slots.entrySet()) {
            String key = slot.getKey();
            if (path.equals(key) || path.startsWith(key + "/")) return slot.getValue();
        }
        return null;
    }

    static String chamberParentBone(String weaponKey) {
        return weaponKey == null ? null : CHAMBER_PARENT_BONES.get(weaponKey);
    }

    @Override
    public void failed(Throwable cause) {
        System.out.println("[TW] RoundHandPropFix transform error: " + cause);
    }

    @Override
    public boolean failed(ModelInstance instance, Throwable cause) {
        System.out.println("[TW] RoundHandPropFix instance transform error: " + cause);
        return false;
    }

    /**
     * Exact M203 sliding-barrel (weapon_tube) forward translation extracted from EFT
     * m203_ammo_in_wpn (8.94 cm travel) and m203_ammo_out_wpn (6.44 cm -> 8.40 cm travel).
     */
    private static double[] m203TubeTransform(IsoGameCharacter c) {
        AnimationPlayer ap = c.getAnimationPlayer();
        AnimationMultiTrack mt = ap == null ? null : ap.getMultiTrack();
        if (mt == null) return null;
        AnimationTrack best = null;
        String bestName = null;
        float bestW = 0f;
        for (AnimationTrack t : mt.getTracks()) {
            if (t == null || t.getClip() == null || t.getClip().name == null) continue;
            String n = t.getClip().name;
            float w = t.getBlendWeight();
            if (n.contains("_m203_") && (n.endsWith("_Load") || n.endsWith("_Unload") || n.endsWith("_Rack")) && w > bestW) {
                bestW = w;
                best = t;
                bestName = n;
            }
        }
        if (best == null || bestW <= 1e-4f) return null;
        double u = Math.max(0.0, Math.min(1.0, best.getCurrentTimeFraction()));
        double slide = m203SlideUnits(bestName, u) * Math.min(1.0, bestW);
        if (Math.abs(slide) < 1e-6) return null;
        m203TubeMoves++;
        return new double[] {
            1, 0, 0, 0,
            0, 1, 0, slide,
            0, 0, 1, 0,
            0, 0, 0, 1
        };
    }

    static double m203SlideUnits(String clipName, double u) {
        if (clipName == null) return 0.0;
        if (clipName.endsWith("_Unload")) {
            if (u <= 0.05 || u >= 0.95) return 0.0;
            if (u < 0.20) return M203_OPEN_UNLOAD_FIRST_UNITS * GripIK.smooth((u - 0.05) / 0.15);
            if (u < 0.35) return M203_OPEN_UNLOAD_FIRST_UNITS;
            if (u < 0.45) {
                return M203_OPEN_UNLOAD_FIRST_UNITS
                        + (M203_OPEN_UNLOAD_FULL_UNITS - M203_OPEN_UNLOAD_FIRST_UNITS) * GripIK.smooth((u - 0.35) / 0.10);
            }
            if (u <= 0.75) return M203_OPEN_UNLOAD_FULL_UNITS;
            return M203_OPEN_UNLOAD_FULL_UNITS * (1.0 - GripIK.smooth((u - 0.75) / 0.20));
        }
        if (u <= 0.05 || u >= 0.95) return 0.0;
        if (u < 0.20) return M203_OPEN_LOAD_UNITS * GripIK.smooth((u - 0.05) / 0.15);
        if (u <= 0.75) return M203_OPEN_LOAD_UNITS;
        return M203_OPEN_LOAD_UNITS * (1.0 - GripIK.smooth((u - 0.75) / 0.20));
    }

    /**
     * Drives moving weapon parts (MXLR lever, pump shotgun forend and child attachments,
     * bolt handles/bolts, and 3P breakopen unload barrels/cylinders with chamber rounds)
     * during third-person TWManual_* clips using MovingWeaponPartsData.
     * Yields to MovingWeaponParts in first person (fpW > 0.5) and whenever breakopen reload
     * state is already owned by MovingWeaponParts (preventing double transforms on Close).
     */
    private static double[] manualPartTransform3p(IsoGameCharacter c, ModelInstance mi) {
        ModelInstance root = c.primaryHandModel;
        if (root == null || mi == root) return null;
        ModelInstance parent = mi;
        for (int i = 0; parent != null && i < 16 && parent != root; i++) parent = parent.parent;
        if (parent != root) return null;
        FpPose.Request pose = FpPose.enabled ? FpPose.requests.get(c) : null;
        if (pose != null && pose.fpW > 0.5) return null;
        AnimationPlayer ap = c.getAnimationPlayer();
        AnimationMultiTrack mt = ap == null ? null : ap.getMultiTrack();
        if (mt == null) return null;
        AnimationTrack best = null;
        float bestW = 0f;
        for (AnimationTrack t : mt.getTracks()) {
            if (t == null || t.getClip() == null || t.getClip().name == null) continue;
            String n = t.getClip().name;
            float w = t.getBlendWeight();
            if (n.startsWith("TWManual_") && w > bestW) {
                bestW = w;
                best = t;
            }
        }
        if (best == null || bestW <= 1e-4f) return null;
        MovingWeaponPartsData data = MovingWeaponPartsData.get();
        if (data == null) return null;
        String manualId = c.getVariableString("TWManualAction");
        if (manualId == null || manualId.isEmpty()) return null;
        Object primary = c.getPrimaryHandItem();
        String trackName = manualId.startsWith("twmanual:") ? manualId.substring(9) : manualId;
        if (shouldSkipManual3p(MovingWeaponParts.isBreakopenReloadOpen(primary), trackName)) return null;
        String weaponKey = primary instanceof zombie.inventory.InventoryItem ii ? ii.getType() : null;
        MovingWeaponPartsData.Weapon weapon = weaponKey == null ? null : data.weapons.get(weaponKey);
        if (weapon == null || weapon.family() == null) return null;
        Map<String, MovingWeaponPartsData.Track> famTracks = data.families.get(weapon.family());
        MovingWeaponPartsData.Track track = famTracks == null ? null : famTracks.get(trackName);
        if (track == null) {
            for (Map<String, MovingWeaponPartsData.Track> other : data.families.values()) {
                track = other.get(trackName);
                if (track != null) break;
            }
        }
        if (track == null) return null;
        String bone = null;
        double[] placement = FpPose.identity();
        String fullModel = mi.modelScript == null ? null : mi.modelScript.getScriptObjectFullType();
        if (fullModel != null) {
            for (MovingWeaponPartsData.Node node : weapon.nodes().values()) {
                if (node.model() != null && !node.model().isEmpty()
                        && fullModel.length() == MOD_PREFIX.length() + node.model().length()
                        && fullModel.startsWith(MOD_PREFIX) && fullModel.endsWith(node.model())) {
                    bone = node.name();
                    break;
                }
            }
        }
        if (bone == null && mi.parent == root && mi.attachmentNameParent != null
                && mi.attachmentNameParent.startsWith(CHAMBER_PREFIX)) {
            String cp = chamberParentBone(weaponKey);
            double[] att = cp == null ? null : MovingWeaponParts.attached(mi);
            if (cp != null && att != null) {
                bone = cp;
                placement = att;
            }
        }
        WeaponBindings wb;
        synchronized (RoundHandPropFix.class) {
            wb = weaponBindings.get(c);
        }
        SlotBinding sb = (wb != null && wb.item == primary && mi.attachmentNameParent != null)
                ? wb.byAnchor.get(mi.attachmentNameParent) : null;
        if (bone == null && fullModel != null) {
            String handleBone = HANDLE_MODEL_BONES.get(fullModel);
            if (handleBone != null) {
                double[] att = sb != null ? sb.placement : MovingWeaponParts.attached(mi);
                if (att != null) {
                    bone = handleBone;
                    placement = att;
                }
            }
        }
        if (bone == null && sb != null) {
            String matched = matchSlotBone(sb.path, weapon.slots());
            if (matched != null) {
                bone = matched;
                placement = sb.placement;
            }
        }
        if (bone == null) {
            double[] att = MovingWeaponParts.attached(mi);
            if (att != null) {
                double bestDist = 0.004 * GripIK.U;
                for (String slotBone : weapon.slots().values()) {
                    MovingWeaponPartsData.Node node = weapon.nodes().get(slotBone);
                    if (node == null || node.bind() == null) continue;
                    double[] b = node.bind();
                    double dx = b[3] - att[3], dy = b[7] - att[7], dz = b[11] - att[11];
                    double d = Math.sqrt(dx * dx + dy * dy + dz * dz);
                    if (d < bestDist) {
                        bestDist = d;
                        bone = slotBone;
                        placement = att;
                    }
                }
            }
        }
        if (bone == null) return null;
        MovingWeaponPartsData.Node node = weapon.nodes().get(bone);
        if (node == null) return null;
        double u = Math.max(0.0, Math.min(1.0, best.getCurrentTimeFraction()));
        double[] delta = track.sample(bone, u);
        if (delta == null) return null;
        double w = Math.min(1.0, bestW);
        if (w < 0.999) delta = FpPose.interp(FpPose.identity(), delta, w);
        manualPartMoves++;
        double[] change = GripIK.mulNew(GripIK.mulNew(node.bind(), delta), GripIK.inverse(node.bind()));
        return GripIK.mulNew(GripIK.mulNew(GripIK.inverse(placement), change), placement);
    }
}
