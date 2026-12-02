package pz.escapefromzomboidfirearms.zb;

import java.lang.ref.WeakReference;
import java.util.Map;
import java.util.WeakHashMap;

import org.lwjgl.util.vector.Matrix4f;
import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoPlayer;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.iso.IsoWorld;

/**
 * Sole SDK adapter for completed, unmounted physical weapon frames. Lua explicitly arms its
 * current assembly; the existing post-layer boundary publishes once, and reads remain nullable.
 * This is the main-pose WORLD_PZ frame, never a carried/latched or GPU-submission oracle.
 */
public final class MountNaturalPose {
    /** Existing TW_MountPose/WeaponObstacle conversion: isotropic tiles per level / model units per metre. */
    public static final double METRES_PER_LEVEL = 2.44949 / (1.5 * GripIK.U);
    private static final MountNaturalFrame frames = new MountNaturalFrame();
    private static final Map<IsoGameCharacter, Armed> armed = new WeakHashMap<>();

    private record Armed(WeakReference<Object> item, WeakReference<Object> world,
                         String tree, String stance, String modelScript) { }

    private MountNaturalPose() { }

    private static Object world() { return IsoWorld.instance == null ? null : IsoWorld.instance.getCell(); }

    private static boolean active(IsoGameCharacter c) {
        return ModLua.present() && MountPose.enabled && FpPose.enabled
                && c instanceof IsoPlayer player && player.isLocalPlayer() && !c.isDead() && c.getVehicle() == null;
    }

    private static String stance(IsoGameCharacter c) {
        if (c.getVariableBoolean("VPAM_ProneRise") || c.getVariableBoolean("VPAM_RollToBack")
                || c.getVariableBoolean("VPAM_RollToFront") || c.getVariableBoolean("VPAM_SideRollLeft")
                || c.getVariableBoolean("VPAM_SideRollRight")) return null;
        return c.getVariableBoolean("VPAM_Prone") ? "prone" : c.isSneaking() ? "crouch" : "stand";
    }

    private static MountNaturalFrame.Binding binding(IsoGameCharacter c, Armed arm) {
        if (!active(c) || arm == null || !MountPose.restIdle(c) || c.getPrimaryHandItem() != arm.item().get()
                || world() == null || world() != arm.world().get() || !arm.stance().equals(stance(c))) return null;
        AnimationPlayer ap = c.getAnimationPlayer();
        ModelInstance mi = c.primaryHandModel;
        if (ap == null || !ap.isReady() || ap.parentPlayer != null || mi == null || mi.animPlayer != ap
                || mi.model == null || !mi.model.isReady() || mi.model.mesh == null || !mi.model.mesh.isReady()
                || mi.modelScript == null || !arm.modelScript().equals(mi.modelScript.getScriptObjectFullType())
                || mi.parentBone < 0 || mi.parentBone >= ap.getModelTransformsCount()
                || ap.getModel() == null || !ap.getModel().isReady() || ap.getModel().mesh == null
                || !ap.getModel().mesh.isReady() || ap.getSkinningData() == null) return null;
        String modelToken = arm.modelScript() + ':' + mi.model.mesh.modificationCount + ':'
                + ap.getModel().mesh.modificationCount;
        return new MountNaturalFrame.Binding(c, world(), c.getPrimaryHandItem(), ap, mi, mi.model,
                ap.getSkinningData(), mi.parentBone, ViewpointBridge.state(), arm.stance(), arm.tree(), modelToken);
    }

    /** Explicit lifecycle operation. An identical arm never refreshes producer age. */
    public static synchronized void arm(IsoGameCharacter c, Object item, String tree, String stance, String modelScript) {
        if (c == null) return;
        if (item == null || tree == null || tree.isEmpty() || stance == null || modelScript == null || modelScript.isEmpty()) {
            disarm(c); return;
        }
        Armed next = new Armed(new WeakReference<>(item), new WeakReference<>(world()), tree, stance, modelScript);
        MountNaturalFrame.Binding b;
        try { b = binding(c, next); }
        catch (RuntimeException | LinkageError unavailable) { disarm(c); return; }
        if (b == null) { disarm(c); return; }
        armed.put(c, next);
        frames.arm(b);
    }

    public static synchronized void disarm(IsoGameCharacter c) {
        if (c == null) return;
        armed.remove(c); frames.disarm(c);
    }

    private static FpPose.PoseCompletion completed(IsoGameCharacter c, MountNaturalFrame.Binding b) {
        FpPose.PoseCompletion token = FpPose.completionToken(c);
        AnimationPlayer ap = c.getAnimationPlayer();
        ModelInstance mi = c.primaryHandModel;
        if (token == null || token.actor() != c || token.item() != b.item() || token.animation() != b.animation()
                || token.primaryModel() != b.primary() || token.weaponModel() != b.model()
                || token.animationModel() != ap.getModel() || token.skinning() != b.skinning()
                || token.parentBone() != b.parentBone() || token.view() != b.view()
                || !token.mountIdleAtEntry() || token.worldCell() != b.world()
                || token.weaponMesh() != mi.model.mesh || token.animationMesh() != ap.getModel().mesh
                || token.weaponMeshRevision() != mi.model.mesh.modificationCount
                || token.animationMeshRevision() != ap.getModel().mesh.modificationCount
                || token.x() != c.getX() || token.y() != c.getY() || token.z() != c.getZ()
                || Float.floatToIntBits(token.renderedAngle()) != Float.floatToIntBits(ap.getRenderedAngle())
                || mi.animPlayer != ap) return null;
        return token;
    }

    private static MountNaturalFrame.Pose pose(IsoGameCharacter c, AnimationPlayer ap, int parentBone) {
        Matrix4f m = new Matrix4f();
        ap.getBoneModelTransform(parentBone, m);
        float[] values = {m.m00,m.m01,m.m02,m.m03,m.m10,m.m11,m.m12,m.m13,
                          m.m20,m.m21,m.m22,m.m23,m.m30,m.m31,m.m32,m.m33};
        StringBuilder bits = new StringBuilder();
        for (float value : values) {
            if (!Float.isFinite(value)) return null;
            bits.append(Integer.toHexString(Float.floatToIntBits(value))).append(':');
        }
        return new MountNaturalFrame.Pose(bits.toString(),c.getX(),c.getY(),c.getZ(),ap.getRenderedAngle());
    }

    /** Called only at the existing completed all-layers boundary, before mounted-only guards. */
    static synchronized void afterAllLayers(IsoGameCharacter c, AnimationPlayer ap) {
        if (c == null || ap == null || ap != c.getAnimationPlayer() || ap.parentPlayer != null) return;
        Armed arm = armed.get(c);
        if (arm == null) return;
        frames.invalidate(c);
        try {
            MountNaturalFrame.Binding b = binding(c, arm);
            if (b == null || b.animation() != ap) return;
            FpPose.PoseCompletion token = completed(c, b);
            if (token == null || token.producerWorldFrame() != FpRecoil.worldFrame()) return;
            MountNaturalFrame.Pose pose = pose(c, ap, b.parentBone());
            if (pose == null || !WeaponFrame.world(c, null)) return;
            double[] captured = WeaponFrame.F.clone();
            if (completed(c, b) != token || !pose.equals(pose(c, ap, b.parentBone()))) return;
            frames.publish(new MountNaturalFrame.Completion(b, token, pose, token.producerWorldFrame(),
                    FpRecoil.worldFrame(), true, !MountPose.restIdle(c), captured));
        } catch (RuntimeException | LinkageError unavailable) {
            // A new failed producer leaves the explicit arm, never a previous frame or a fallback.
        }
    }

    /** Pure nullable query. It validates current witnesses but never captures/rebases/restamps the returned world frame. */
    public static synchronized MountNaturalFrame.Snapshot read(IsoGameCharacter c, Object item,
                                                               String tree, String stance, String modelScript) {
        try {
            Armed arm = c == null ? null : armed.get(c);
            if (arm == null || arm.item().get() != item || !arm.tree().equals(tree)
                    || !arm.stance().equals(stance) || !arm.modelScript().equals(modelScript)) return null;
            MountNaturalFrame.Binding b = binding(c, arm);
            if (b == null) return null;
            FpPose.PoseCompletion token = completed(c, b);
            if (token == null) return null;
            return frames.read(b, token, pose(c, c.getAnimationPlayer(), b.parentBone()),
                    FpRecoil.worldFrame(), !MountPose.restIdle(c));
        } catch (RuntimeException | LinkageError unavailable) { return null; }
    }
}
