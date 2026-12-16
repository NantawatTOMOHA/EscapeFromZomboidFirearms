package pz.escapefromzomboidfirearms.zb;

import java.lang.ref.WeakReference;
import java.util.Map;
import java.util.WeakHashMap;

import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoPlayer;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.model.Model;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.SkinningData;

/**
 * Finite, explicitly armed QA observer at Mount's actual input boundary. No pose setter,
 * extra solve, spring reset or clock. A packet is a historical input, never a nominal,
 * settled, completed FP or final GPU pose. Disabled during ordinary play.
 */
public final class MountInputTrace {
    private static final Map<IsoGameCharacter, Session> sessions = new WeakHashMap<>();
    private static volatile boolean watching;
    private static long globalHookCallbacks;

    private static final class Session {
        final WeakReference<Object> item;
        final WeakReference<AnimationPlayer> animation;
        int remaining;
        long sequence;
        long producerFrame = -1;
        String packet;
        Binding binding;
        final int requested;
        final long armFrame, armHookCounter;
        long hooks, armedApHooks, attempts, captured, rejected;
        long reads, acceptedReads, ageRejectedReads, identityRejectedReads, bindingRejectedReads;
        long lastHookFrame = -1, lastAttemptFrame = -1, lastReadFrame = -1;
        String hookReason = "not_observed", producerReason = "not_attempted", readReason = "not_read";

        Session(Object item, AnimationPlayer animation, int samples) {
            this.item = new WeakReference<>(item);
            this.animation = new WeakReference<>(animation);
            remaining = samples;
            requested = samples;
            armFrame = FpRecoil.worldFrame();
            armHookCounter = globalHookCallbacks;
        }
    }

    private MountInputTrace() { }

    static boolean watching() { return watching; }

    /** Weak exact native identities; a collected non-null witness never becomes a matching null. */
    private static final class Binding {
        final WeakReference<?>[] objects;
        final boolean[] present;
        final int[] revisions;

        Binding(IsoGameCharacter c, AnimationPlayer ap) {
            Object[] values = objects(c, ap);
            objects = new WeakReference<?>[values.length];
            present = new boolean[values.length];
            for (int i = 0; i < values.length; i++) {
                objects[i] = new WeakReference<>(values[i]);
                present[i] = values[i] != null;
            }
            revisions = revisions(c, ap);
        }

        String mismatch(IsoGameCharacter c, AnimationPlayer ap) {
            Object[] values = objects(c, ap);
            String[] names = {"skinning", "primary_instance", "weapon_model", "animation_model",
                    "weapon_mesh", "animation_mesh", "secondary_item", "world_cell"};
            for (int i = 0; i < values.length; i++) {
                Object saved = objects[i].get();
                if ((present[i] && saved == null) || saved != values[i]) return names[i];
            }
            int[] now = revisions(c, ap);
            for (int i = 0; i < revisions.length; i++) if (revisions[i] != now[i])
                return i == 0 ? "parent_bone" : i == 1 ? "weapon_mesh_revision" : "animation_mesh_revision";
            return null;
        }

        boolean matches(IsoGameCharacter c, AnimationPlayer ap) {
            return mismatch(c, ap) == null;
        }

        private static Object[] objects(IsoGameCharacter c, AnimationPlayer ap) {
            ModelInstance primary = c.primaryHandModel;
            Model weapon = primary == null ? null : primary.model, animation = ap.getModel();
            return new Object[] {ap.getSkinningData(), primary, weapon, animation,
                    weapon == null ? null : weapon.mesh, animation == null ? null : animation.mesh,
                    c.getSecondaryHandItem(), zombie.iso.IsoWorld.instance == null ? null : zombie.iso.IsoWorld.instance.getCell()};
        }

        private static int[] revisions(IsoGameCharacter c, AnimationPlayer ap) {
            ModelInstance primary = c.primaryHandModel;
            Model weapon = primary == null ? null : primary.model, animation = ap.getModel();
            return new int[] {primary == null ? -1 : primary.parentBone,
                    weapon == null || weapon.mesh == null ? -1 : weapon.mesh.modificationCount,
                    animation == null || animation.mesh == null ? -1 : animation.mesh.modificationCount};
        }
    }

    /** An explicit re-arm starts a new finite observation. Zero withdraws and discards it. */
    public static synchronized boolean arm(IsoGameCharacter c, Object item, int samples) {
        if (c == null) return false;
        if (samples <= 0 || samples > 256 || item == null || c.getPrimaryHandItem() != item
                || !(c instanceof IsoPlayer player) || !player.isLocalPlayer()
                || c.getAnimationPlayer() == null) {
            sessions.remove(c);
            refresh();
            return false;
        }
        MountPose.registerHooks();
        sessions.put(c, new Session(item, c.getAnimationPlayer(), samples));
        watching = true;
        return true;
    }

    private static void refresh() {
        watching = sessions.values().stream().anyMatch(s -> s.remaining > 0);
    }

    private static Session bound(IsoGameCharacter c, AnimationPlayer ap) {
        Session s = sessions.get(c);
        if (s != null && (s.item.get() == null || s.animation.get() == null
                || s.item.get() != c.getPrimaryHandItem() || s.animation.get() != ap)) {
            s.packet = null;
            s.remaining = 0;
            s.rejected++;
            s.producerReason = s.item.get() != c.getPrimaryHandItem() ? "armed_item_changed" : "armed_animation_changed";
            refresh();
            return null;
        }
        return s;
    }

    /** Read the historical packet; only diagnostic read counters change, never producer age or input. */
    public static synchronized String read(IsoGameCharacter c) {
        if (c == null) return null;
        Session s = sessions.get(c);
        if (s == null) return null;
        long observed = FpRecoil.worldFrame();
        s.reads++;
        s.lastReadFrame = observed;
        try {
            if (s.item.get() == null || s.item.get() != c.getPrimaryHandItem()
                    || s.animation.get() == null || s.animation.get() != c.getAnimationPlayer()) {
                s.identityRejectedReads++;
                s.readReason = "armed_item_or_animation_changed";
                return null;
            }
            if (s.packet == null || s.producerFrame < 0 || s.binding == null) {
                s.readReason = "no_captured_packet";
                return null;
            }
            if (observed < s.producerFrame || observed - s.producerFrame > 1) {
                s.ageRejectedReads++;
                s.readReason = observed < s.producerFrame ? "world_before_producer" : "producer_age_above_one";
                return null;
            }
            String mismatch = s.binding.mismatch(c, c.getAnimationPlayer());
            if (mismatch != null) {
                s.bindingRejectedReads++;
                s.readReason = "binding_" + mismatch;
                return null;
            }
            s.acceptedReads++;
            s.readReason = "accepted_historical_input";
            return s.packet;
        } catch (RuntimeException | LinkageError unavailable) {
            s.bindingRejectedReads++;
            s.readReason = "binding_query_" + unavailable.getClass().getSimpleName();
            return null;
        }
    }

    /** Observer-only counters at the first existing Mount hook instruction. No bone read or solve. */
    static synchronized void hook(Object self) {
        if (!watching) return;
        globalHookCallbacks++;
        if (!(self instanceof AnimationPlayer ap)) return;
        IsoGameCharacter c = ap.getIsoGameCharacter();
        Session s = c == null ? null : sessions.get(c);
        if (s == null || s.remaining <= 0) return;
        s.hooks++;
        if (ap == s.animation.get()) s.armedApHooks++;
        s.lastHookFrame = FpRecoil.worldFrame();
        s.hookReason = ap.parentPlayer != null ? "foreign_parent_animation"
                : ap != s.animation.get() ? "foreign_armed_animation"
                : ap != c.getAnimationPlayer() ? "foreign_current_animation" : "entered_for_actor";
    }

    static synchronized void skipped(Object self, String reason) {
        if (!watching || !(self instanceof AnimationPlayer ap)) return;
        IsoGameCharacter c = ap.getIsoGameCharacter();
        Session s = c == null ? null : sessions.get(c);
        if (s != null && s.remaining > 0) s.hookReason = reason;
    }

    /** Pure status query. Counters observe this arm only; they are never producer/freshness tokens. */
    public static synchronized String status(IsoGameCharacter c) {
        Session s = c == null ? null : sessions.get(c);
        if (s == null) return null;
        StringBuilder out = new StringBuilder(800);
        out.append("{\"schema\":\"w15.pose.mount-input-status.v1\",\"armAccepted\":true")
                .append(",\"requested\":").append(s.requested).append(",\"remaining\":").append(s.remaining)
                .append(",\"armWorldFrame\":").append(stamp(s.armFrame))
                .append(",\"observedWorldFrame\":").append(stamp(FpRecoil.worldFrame()))
                .append(",\"globalHookCallbacksSinceArm\":").append(globalHookCallbacks - s.armHookCounter)
                .append(",\"actorHookCallbacks\":").append(s.hooks).append(",\"armedApHookCallbacks\":").append(s.armedApHooks)
                .append(",\"lastHookWorldFrame\":").append(stamp(s.lastHookFrame)).append(",\"hookReason\":"); string(out, s.hookReason);
        out.append(",\"producerAttempts\":").append(s.attempts).append(",\"captured\":").append(s.captured)
                .append(",\"producerRejected\":").append(s.rejected).append(",\"lastAttemptWorldFrame\":").append(stamp(s.lastAttemptFrame))
                .append(",\"capturedWorldFrame\":").append(stamp(s.producerFrame)).append(",\"producerReason\":"); string(out, s.producerReason);
        out.append(",\"readCalls\":").append(s.reads).append(",\"readAccepted\":").append(s.acceptedReads)
                .append(",\"readAgeRejected\":").append(s.ageRejectedReads).append(",\"readIdentityRejected\":").append(s.identityRejectedReads)
                .append(",\"readBindingRejected\":").append(s.bindingRejectedReads).append(",\"lastReadWorldFrame\":").append(stamp(s.lastReadFrame))
                .append(",\"readReason\":"); string(out, s.readReason);
        out.append(",\"packetPresent\":").append(s.packet != null).append(",\"nominalFrame\":null,\"allSpringsSettled\":null}");
        return out.toString();
    }

    /** Unmounted observations use the very same hook, after GripIK's upstream hand adjustments. */
    static void unmounted(IsoGameCharacter c, AnimationPlayer ap) {
        if (!watching || c == null || ap == null || ap != c.getAnimationPlayer() || ap.parentPlayer != null) return;
        try {
            synchronized (MountInputTrace.class) {
                Session session = bound(c, ap);
                if (session == null || session.remaining <= 0) return;
            }
            double[][][] holder = new double[1][][];
            FpPose.Skeleton skeleton = FpPose.readSkeletonAndModel(ap, holder);
            capture(c, ap, null, skeleton, holder[0], false);
        } catch (RuntimeException | LinkageError unavailable) {
            // Optional QA cannot interrupt the product's animation update.
            synchronized (MountInputTrace.class) {
                Session s = bound(c, ap);
                if (s != null && s.remaining > 0) {
                    s.remaining--; s.attempts++; s.rejected++;
                    s.lastAttemptFrame = FpRecoil.worldFrame();
                    s.producerReason = "skeleton_query_" + unavailable.getClass().getSimpleName();
                    s.packet = null;
                    refresh();
                }
            }
        }
    }

    /** The arrays here are exactly those passed to solveCore immediately after this call. */
    static synchronized void capture(IsoGameCharacter c, AnimationPlayer ap, MountPose.Request mount,
                                     FpPose.Skeleton skeleton, double[][] model, boolean solverInput) {
        capture(c, ap, mount, skeleton, model, solverInput, Double.NaN);
    }

    static synchronized void capture(IsoGameCharacter c, AnimationPlayer ap, MountPose.Request mount,
                                     FpPose.Skeleton skeleton, double[][] model, boolean solverInput, double runtimeStep) {
        if (!watching || c == null || ap == null || ap != c.getAnimationPlayer() || ap.parentPlayer != null) return;
        Session session = bound(c, ap);
        if (session == null || session.remaining <= 0) return;
        // An attempted new producer invalidates the last packet, including when native data is unavailable.
        session.packet = null;
        session.remaining--;
        session.attempts++;
        session.lastAttemptFrame = FpRecoil.worldFrame();
        session.producerReason = "attempt_started";
        refresh();
        if (skeleton == null || model == null || model.length != skeleton.n) { reject(session, "skeleton_or_model_unavailable"); return; }
        try {
            long frame = FpRecoil.worldFrame();
            if (frame < 0) { reject(session, "world_frame_unavailable"); return; }
            Binding binding = new Binding(c, ap);
            SkinningData skinning = ap.getSkinningData();
            if (skinning == null) { reject(session, "skinning_unavailable"); return; }
            ModelInstance primary = c.primaryHandModel;
            Model weapon = primary == null ? null : primary.model;
            Model animation = ap.getModel();
            GripIK.Request grip = GripIK.requests.get(c);
            GripIK.SurfaceGrip surface = GripIK.surfaceGrip(ap, c.getPrimaryHandItem());
            FpPose.PoseCompletion completion = FpPose.completionToken(c);
            int capturedView = ViewpointBridge.state();
            String[] names = new String[model.length];
            skinning.boneIndices.forEach((name, index) -> {
                if (index >= 0 && index < names.length) names[index] = name;
            });
            StringBuilder out = new StringBuilder(24000);
            out.append("{\"schema\":\"w15.pose.mount-input.v1\",\"historicalInput\":true,\"stage\":");
            string(out, solverInput ? "before-mount-solve" : "unmounted-at-mount-hook");
            out.append(",\"sequence\":").append(++session.sequence)
                    .append(",\"producerWorldFrame\":").append(frame < 0 ? "null" : Long.toString(frame))
                    .append(",\"maximumReadAgeWorldFrames\":1")
                    .append(",\"submittedToMountSolver\":").append(solverInput)
                    .append(",\"inputTransferred\":true,\"matrixConvention\":\"row-major,column-vector,translation-3-7-11\"")
                    .append(",\"space\":\"ANIMATION_MODEL\",\"modelUnitsPerMetre\":").append(GripIK.U)
                    .append(",\"actor\":");
            identity(out, c);
            out.append(",\"item\":"); identity(out, c.getPrimaryHandItem());
            out.append(",\"fullType\":"); string(out, c.getPrimaryHandItem().getFullType());
            out.append(",\"secondaryItem\":"); identity(out, c.getSecondaryHandItem());
            out.append(",\"secondaryFullType\":"); string(out, c.getSecondaryHandItem() == null ? null : c.getSecondaryHandItem().getFullType());
            out.append(",\"secondaryMask\":"); string(out, c.getVariableString("LeftHandMask"));
            out.append(",\"animationPlayer\":"); identity(out, ap);
            out.append(",\"parentPlayer\":"); identity(out, ap.parentPlayer);
            out.append(",\"skinning\":"); identity(out, skinning);
            out.append(",\"primaryModel\":"); identity(out, primary);
            out.append(",\"weaponModel\":"); identity(out, weapon);
            out.append(",\"animationModel\":"); identity(out, animation);
            out.append(",\"weaponMesh\":"); identity(out, weapon == null ? null : weapon.mesh);
            out.append(",\"animationMesh\":"); identity(out, animation == null ? null : animation.mesh);
            out.append(",\"weaponMeshRevision\":").append(weapon == null || weapon.mesh == null ? "null" : weapon.mesh.modificationCount)
                    .append(",\"animationMeshRevision\":").append(animation == null || animation.mesh == null ? "null" : animation.mesh.modificationCount)
                    .append(",\"primaryParentBone\":").append(primary == null ? "null" : primary.parentBone)
                    .append(",\"animationReady\":").append(ap.isReady())
                    .append(",\"primaryAnimation\":"); identity(out, primary == null ? null : primary.animPlayer);
            out.append(",\"weaponReady\":").append(weapon == null ? "null" : weapon.isReady())
                    .append(",\"animationModelReady\":").append(animation == null ? "null" : animation.isReady())
                    .append(",\"weaponMeshReady\":").append(weapon == null || weapon.mesh == null ? "null" : weapon.mesh.isReady())
                    .append(",\"animationMeshReady\":").append(animation == null || animation.mesh == null ? "null" : animation.mesh.isReady());
            out.append(",\"modelScript\":"); string(out, primary == null || primary.modelScript == null ? null : primary.modelScript.getScriptObjectFullType());
            out.append(",\"worldCell\":"); identity(out, zombie.iso.IsoWorld.instance == null ? null : zombie.iso.IsoWorld.instance.getCell());
            out.append(",\"female\":").append(c.isFemale()).append(",\"sneaking\":").append(c.isSneaking())
                    .append(",\"nearWallCrouching\":").append(c instanceof IsoPlayer player ? player.isNearWallCrouching() : "null")
                    .append(",\"localPlayer\":").append(c instanceof IsoPlayer player && player.isLocalPlayer())
                    .append(",\"view\":").append(capturedView).append(",\"actorXYZ\":");
            array(out, new double[] {c.getX(), c.getY(), c.getZ()});
            out.append(",\"renderedAngle\":"); number(out, ap.getRenderedAngle());
            out.append(",\"tracksRaw\":"); string(out, GripIK.tracks(c, 128));
            out.append(",\"gripRequest\":"); identity(out, grip);
            out.append(",\"gripRequestItem\":"); identity(out, grip == null ? null : grip.item);
            out.append(",\"gripActing\":").append(grip == null ? "null" : grip.acting)
                    .append(",\"gripActionWeight\":"); number(out, grip == null ? Double.NaN : grip.actW);
            out.append(",\"surfaceGrip\":");
            if (surface == null) out.append("null");
            else {
                out.append("{\"owner\":"); identity(out, surface.owner());
                out.append(",\"request\":"); identity(out, surface.request());
                out.append(",\"producerWorldFrame\":").append(surface.frame() < 0 ? "null" : Long.toString(surface.frame())).append(",\"handProp1\":");
                array(out, surface.hand()); out.append(",\"pole\":"); array(out, surface.pole()); out.append('}');
            }
            out.append(",\"mountRequest\":"); identity(out, mount);
            out.append(",\"requestSnapshot\":"); requestSnapshot(out, mount, runtimeStep, capturedView);
            out.append(",\"mountWeight\":"); number(out, mount == null ? Double.NaN : mount.weight);
            out.append(",\"mountPhase\":").append(mount == null ? "null" : mount.phase);
            out.append(",\"requestedLeftProp1\":"); array(out, mount == null ? null : mount.leftProp1);
            out.append(",\"completionProvenance\":");
            if (completion == null) out.append("null");
            else {
                out.append("{\"scope\":\"previously-published-provenance-only\",\"token\":"); identity(out, completion);
                out.append(",\"actor\":"); identity(out, completion.actor());
                out.append(",\"item\":"); identity(out, completion.item());
                out.append(",\"animationPlayer\":"); identity(out, completion.animation());
                out.append(",\"producerWorldFrame\":").append(completion.producerWorldFrame() < 0 ? "null" : Long.toString(completion.producerWorldFrame()))
                        .append(",\"view\":").append(completion.view())
                        .append(",\"mountIdleAtEntry\":").append(completion.mountIdleAtEntry()).append('}');
            }
            out.append(",\"assemblyAtProducer\":null,\"nativeSkinPalette\":null,\"nativeSkinBinding\":null")
                    .append(",\"nominalFrame\":null,\"allSpringsSettled\":null,\"finalGPUFrame\":null,\"finalHandContact\":null,\"bones\":[");
            for (int i = 0; i < model.length; i++) {
                if (model[i] == null || model[i].length != 16) { reject(session, "matrix_shape"); return; }
                for (double value : model[i]) if (!Double.isFinite(value)) { reject(session, "matrix_nonfinite"); return; }
                if (i > 0) out.append(',');
                out.append("{\"index\":").append(i).append(",\"name\":"); string(out, names[i]);
                out.append(",\"parent\":").append(skeleton.parent[i]).append(",\"matrix\":");
                array(out, model[i]);
                out.append(",\"matrixFloatBits\":[");
                for (int j = 0; j < 16; j++) {
                    if (j > 0) out.append(',');
                    out.append(Integer.toUnsignedString(Float.floatToRawIntBits((float)model[i][j])));
                }
                out.append("]}");
            }
            out.append("]}");
            // Serialize at the producer, so later native updates cannot alias the captured arrays.
            if (frame != FpRecoil.worldFrame()) { reject(session, "world_changed_during_capture"); return; }
            if (bound(c, ap) != session) return;
            String changedBinding = binding.mismatch(c, ap);
            if (changedBinding == null) {
                session.binding = binding;
                session.producerFrame = frame;
                session.packet = out.toString();
                session.captured++;
                session.producerReason = "captured_actual_input";
            } else {
                reject(session, "capture_binding_" + changedBinding);
            }
        } catch (RuntimeException | LinkageError unavailable) {
            // A failed observer stays nullable and must not affect the actual solve.
            reject(session, "producer_query_" + unavailable.getClass().getSimpleName());
        }
    }

    private static void reject(Session s, String reason) { s.rejected++; s.producerReason = reason; }
    private static String stamp(long frame) { return frame < 0 ? "null" : Long.toString(frame); }

    /** Copy only the request at the existing producer boundary; no target query or new pose. */
    private static void requestSnapshot(StringBuilder out, MountPose.Request request, double runtimeStep, int capturedView) {
        if (request == null) { out.append("null"); return; }
        double[] scalar = {request.px,request.py,request.pz,request.height,request.nx,request.ny,request.nz,
                request.yawDeg,request.yawMinDeg,request.yawMaxDeg,request.pitchMinDeg,request.pitchMaxDeg,
                request.lookYawRad,request.lookPitchRad,request.cameraSpeed,request.u,request.weight,
                request.smoothYawTurn,request.smoothPitchLean,request.smoothSideLean};
        double[][] vectors = {finiteCopy(request.contactProp1,3),finiteCopy(request.rightPosProp1,3),
                finiteCopy(request.leftProp1,16),finiteCopy(request.buttProp1,3),finiteCopy(request.pocketClav,3),
                finiteCopy(request.dR,3),finiteCopy(request.smoothSpineShift,3)};
        int kind=request.kind,phase=request.phase;
        long stamp=request.stampFrame,lastNs=request.lastNs;
        boolean deployed=request.deployBipod,prone=request.steadyProne;
        String weapon=request.weapon,bipod=request.bipodTpl;
        Object item=request.item;
        boolean finite=true;
        for(double value:scalar)finite &= Double.isFinite(value);
        for(int i:new int[]{0,1,2,4,5,6})finite &= vectors[i]!=null;
        finite &= request.buttProp1==null || vectors[3]!=null;
        out.append("{\"schema\":\"w15.pose.mount-request.v1\",\"stage\":\"copied-before-solve\",\"finite\":").append(finite)
                .append(",\"view\":").append(capturedView).append(",\"requestIdentity\":");identity(out,request);
        out.append(",\"item\":");identity(out,item);
        out.append(",\"weapon\":");string(out,weapon);
        out.append(",\"kind\":").append(kind).append(",\"phase\":").append(phase)
                .append(",\"stampWorldFrame\":").append(stamp(stamp)).append(",\"lastNativeNanoTime\":").append(lastNs)
                .append(",\"worldPointPZ\":");array(out,new double[]{scalar[0],scalar[1],scalar[2]});
        out.append(",\"heightMetres\":");number(out,scalar[3]);
        out.append(",\"normal\":");array(out,new double[]{scalar[4],scalar[5],scalar[6]});
        String[] names={"yawDegrees","yawMinDegrees","yawMaxDegrees","pitchMinDegrees","pitchMaxDegrees",
                "lookYawRadians","lookPitchRadians","cameraSpeed","u","weight","smoothYawTurn","smoothPitchLean","smoothSideLean"};
        for(int i=0;i<names.length;i++){out.append(',');string(out,names[i]);out.append(':');number(out,scalar[i+7]);}
        String[] vectorNames={"contactProp1","rightProp1","leftProp1","buttProp1","pocketClav","dR","smoothSpineShift"};
        for(int i=0;i<vectorNames.length;i++){out.append(',');string(out,vectorNames[i]);out.append(':');array(out,vectors[i]);}
        out.append(",\"bipodTpl\":");string(out,bipod);
        out.append(",\"deployBipod\":").append(deployed).append(",\"steadyProne\":").append(prone)
                .append(",\"runtimeStepSeconds\":");number(out,runtimeStep);
        out.append(",\"nominalFrame\":null,\"allSpringsSettled\":null}");
    }

    private static double[] finiteCopy(double[] values,int count) {
        if(values==null || values.length!=count)return null;
        double[] copy=values.clone();
        for(double value:copy)if(!Double.isFinite(value))return null;
        return copy;
    }

    private static void identity(StringBuilder out, Object value) {
        string(out, value == null ? null : value.getClass().getName() + '@' + Integer.toHexString(System.identityHashCode(value)));
    }

    private static void number(StringBuilder out, double value) {
        out.append(Double.isFinite(value) ? Double.toString(value) : "null");
    }

    private static void array(StringBuilder out, double[] values) {
        if (values == null) { out.append("null"); return; }
        out.append('[');
        for (int i = 0; i < values.length; i++) {
            if (i > 0) out.append(',');
            number(out, values[i]);
        }
        out.append(']');
    }

    private static void string(StringBuilder out, String value) {
        if (value == null) { out.append("null"); return; }
        out.append('"');
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            if (c == '"' || c == '\\') out.append('\\').append(c);
            else if (c < 32) out.append(String.format(java.util.Locale.ROOT, "\\u%04x", (int)c));
            else out.append(c);
        }
        out.append('"');
    }
}
