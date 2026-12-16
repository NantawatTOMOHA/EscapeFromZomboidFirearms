package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.lang.reflect.Member;

import me.zed_0xff.zombie_buddy.Patch;
import org.joml.Matrix4f;
import org.joml.Vector3f;
import zombie.characters.IsoPlayer;
import zombie.core.SpriteRenderer;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.inventory.InventoryItem;
import zombie.inventory.types.HandWeapon;
import zombie.inventory.types.WeaponPart;

/**
 * Viewpoint's own flashlight along the bore of our weapon (in
 * Viewpoint the flashlight follows the weapon itself, not the view). Viewpoint lights its scene with the
 * held torch from FlashShadow.aim (render thread; the light's uniforms, its shadow map and its bounce
 * then read the same lens and direction): from the hand - VpLights.flashLens moves that origin to the
 * lens of our weapon light - toward a point Tuning.flashAim ahead of the camera, so a lowered weapon lit
 * where the camera looked. TW/LightRender hands over the bore of the animated weapon in the frame (the
 * first-person pose, recoil and actions included) with the lens; at the exit of aim the direction of that
 * frame is replaced by it. Only a frame whose flashlight is ours at the lens (VpLights.move) carries a
 * direction: a vanilla flashlight, another light in the hands and the isometric view keep Viewpoint's own.
 * While an action hides that weapon (a magazine top-off) the frame's flashlight is off.
 * Its own member table: a changed Viewpoint turns only this redirect off (one log line).
 */
public final class VpFlashAim {
    static final String[][] MEMBERS = {
        {"viewpoint.render.FlashShadow", "aim", "(Lviewpoint/render/FrameContext;)Z", ""},
        {"viewpoint.render.FlashShadow", "map", "Lviewpoint/render/SpotShadows$MapView;", ""},
        {"viewpoint.render.SpotShadows$MapView", "dir", "[F", ""},
    };
    /** Optional final-draw lighting ABI. Older Viewpoint keeps the world-input path above. */
    static final String[][] LOCAL_MEMBERS = {
        {"viewpoint.render.CarriedLights", "carry", "(Lviewpoint/render/SceneData;Lviewpoint/render/ModelPass;)V", ""},
        {"viewpoint.render.CarriedLights", "flashItem", "[F", ""},
        {"viewpoint.render.ModelPass", "draws", "Lviewpoint/render/ModelDraws;", ""},
        {"viewpoint.render.ModelPass", "own", "Lviewpoint/render/ModelDraws;", ""},
        {"viewpoint.render.SceneData", "models", "Lviewpoint/render/ModelDraws;", ""},
        {"viewpoint.render.ModelDraws", "values", "[F", ""},
        {"viewpoint.render.ModelDraws", "instances", "[Lzombie/core/skinnedmodel/model/ModelInstance;", ""},
        {"viewpoint.render.ModelDraws", "flags", "[I", ""},
        {"viewpoint.render.ModelDraws", "count", "I", ""},
        {"viewpoint.render.ModelDraws", "VALUES", "I", "static"},
        {"viewpoint.render.ModelDraws", "SELF", "I", "static"},
        {"viewpoint.render.SpotShadows$MapView", "lens", "[F", ""},
        {"viewpoint.render.FrameContext", "scene", "Lviewpoint/render/SceneData;", ""},
        {"viewpoint.render.FrameContext", "lights", "Lviewpoint/render/CarriedLights;", ""},
    };
    /** Frames kept with their direction: the main thread runs ahead of the render thread. */
    static final int KEPT = 8;

    private static boolean checked;
    private static volatile boolean ready;
    private static Field map, dir;
    private static final ViewpointPass.Batch[] batches = new ViewpointPass.Batch[KEPT];
    private static final float[] dirs = new float[KEPT * 3];
    private static final float[] lenses = new float[KEPT * 3];
    private static final Local[] locals = new Local[KEPT];
    private static final Object[] carried = new Object[KEPT];
    private static final Object[] mainContexts = new Object[KEPT];
    private static final Applied[] applied = new Applied[KEPT];
    private static final boolean[] rejected = new boolean[KEPT];
    private static final boolean[] scopeRejected = new boolean[KEPT];
    private static boolean localChecked;
    private static volatile boolean localReady;
    private static Field flashItem, passDraws, passOwn, sceneModels, values, instances, flags, count, lens, contextScene, contextLights;
    private static int stride, self;
    private record Local(Object frame, Object scene, long number, InventoryItem item, String type,
                         ModelInstance model, String mesh, Object raw, int draw, float[] emitter,
                         IsoPlayer actor, WeaponPart lamp, VpLocalCone.FrameMeta cone, VpLocalCone.Selection nativeSelection,
                         double authoredFullDegrees) { }
    private record Applied(Local request, Object context, Object lights, Object shadow, Object map,
                           float[] lens, float[] dir, float[] carriedLens, float x, float y, float z, float dx, float dy, float dz) { }
    private static int next;
    public static volatile long set, aimed, kept, hidden, errors;
    public static volatile String status = "unchecked", last = "";
    public static volatile long localSet, localDrawn, localKept;
    public static volatile String localStatus = "unchecked", localLast = "";

    private VpFlashAim() { }

    static synchronized boolean detect() {
        if (checked) {
            return ready && ViewpointBridge.ready();
        }
        if (!ViewpointBridge.ready() && !ViewpointBridge.detect()) {
            return false;
        }
        checked = true;
        try {
            ClassLoader cl = VpFlashAim.class.getClassLoader();
            Member[] found = new Member[MEMBERS.length];
            for (int i = 0; i < MEMBERS.length; i++) {
                found[i] = ViewpointBridge.resolve(MEMBERS[i], cl);
                if (found[i] == null) {
                    status = "member " + MEMBERS[i][0] + "." + MEMBERS[i][1] + " " + MEMBERS[i][2] + " missing or changed";
                    System.out.println("[TWZB] Viewpoint flashlight aim: " + status + ", the light follows the view (bridge stays on)");
                    return false;
                }
            }
            map = (Field) found[1];
            dir = (Field) found[2];
            ready = true;
            status = "on";
        } catch (Throwable t) {
            status = "lookup failed: " + t;
            System.out.println("[TWZB] Viewpoint flashlight aim: " + status + ", the light follows the view (bridge stays on)");
        }
        return ready;
    }

    /** Feature detection only; a missing lighting member never disables the bridge or the older path. */
    public static synchronized boolean localAvailable() {
        if (localChecked) return localReady && ViewpointBridge.ready();
        if (!ready && !detect()) return false;
        localChecked = true;
        try {
            Member[] found = new Member[LOCAL_MEMBERS.length];
            for (int i = 0; i < found.length; i++) {
                found[i] = ViewpointBridge.resolve(LOCAL_MEMBERS[i], VpFlashAim.class.getClassLoader());
                if (found[i] == null) {
                    localStatus = "missing:" + LOCAL_MEMBERS[i][0] + "." + LOCAL_MEMBERS[i][1];
                    return false;
                }
            }
            flashItem=(Field)found[1]; passDraws=(Field)found[2]; passOwn=(Field)found[3]; sceneModels=(Field)found[4];
            values=(Field)found[5]; instances=(Field)found[6]; flags=(Field)found[7]; count=(Field)found[8];
            stride=((Field)found[9]).getInt(null); self=((Field)found[10]).getInt(null);
            lens=(Field)found[11]; contextScene=(Field)found[12]; contextLights=(Field)found[13];
            if (stride < 16 || stride > 4096 || self == 0) throw new IllegalStateException("unbounded model record");
            localReady = true;
            localStatus = "on";
        } catch (Throwable error) {
            localStatus = "lookup:" + error;
        }
        return localReady;
    }

    /** Main thread: the emitter stays model-local, paired to this capture's item and proven root matrix. */
    static boolean remember(ViewpointPass.Batch b, IsoPlayer p, double x, double y, double z, double dx, double dy, double dz)
            throws IllegalAccessException {
        return rememberLocal(b,p,null,x,y,z,dx,dy,dz) != null;
    }

    /** Candidate identity only. A non-null ticket is not a native-light application witness. */
    static Object rememberRequest(ViewpointPass.Batch b, IsoPlayer p, HandWeapon weapon, WeaponPart lamp,
                                  double x, double y, double z, double dx, double dy, double dz) throws IllegalAccessException {
        return rememberRequest(b,p,weapon,lamp,x,y,z,dx,dy,dz,Double.NaN);
    }

    static Object rememberRequest(ViewpointPass.Batch b, IsoPlayer p, HandWeapon weapon, WeaponPart lamp,
                                  double x, double y, double z, double dx, double dy, double dz,double authoredFullDegrees) throws IllegalAccessException {
        if (p == null || weapon == null || lamp == null || p.getPrimaryHandItem() != weapon || weapon.getActiveLight() != lamp) return null;
        return rememberLocal(b,p,lamp,x,y,z,dx,dy,dz,authoredFullDegrees);
    }

    private static Local rememberLocal(ViewpointPass.Batch b, IsoPlayer p, WeaponPart lamp,
                                       double x, double y, double z, double dx, double dy, double dz) throws IllegalAccessException {
        return rememberLocal(b,p,lamp,x,y,z,dx,dy,dz,Double.NaN);
    }

    private static Local rememberLocal(ViewpointPass.Batch b, IsoPlayer p, WeaponPart lamp,
                                       double x, double y, double z, double dx, double dy, double dz,double authoredFullDegrees) throws IllegalAccessException {
        if (!localAvailable() || b == null || p == null) return null;
        long number = ViewpointBridge.frameNumber(b.frame);
        SightDrawFrame.Pair pair = SightDrawFrame.frame(SpriteRenderer.instance.getMainStateIndex(), b.scene, number);
        InventoryItem item = p.getPrimaryHandItem();
        ModelInstance model = p.primaryHandModel;
        if (pair == null || pair.player != p || pair.weapon != item || pair.instance != model
                || model == null || model.modelScript == null || ViewpointBridge.sceneOf(b.frame) != b.scene) { reject("capture-identity"); return null; }
        Object raw = sceneModels.get(b.scene);
        int n = raw == null ? 0 : count.getInt(raw), at = -1;
        ModelInstance[] models = raw == null ? null : (ModelInstance[])instances.get(raw);
        int[] bits = raw == null ? null : (int[])flags.get(raw);
        float[] data = raw == null ? null : (float[])values.get(raw);
        if (n < 0 || models == null || bits == null || data == null || n > models.length || n > bits.length || (long)n*stride > data.length)
            { reject("capture-bounds"); return null; }
        for (int i = 0; i < n; i++) if (models[i] == model && (bits[i] & self) != 0) { at = i; break; }
        // SightDrawFrame proves the matrix block from ModelDraws.add. Do not guess a changed record layout.
        if (at < 0 || !new Matrix4f().set(data, at*stride).equals(pair.root, 1e-5f)) { reject("capture-root"); return null; }
        float[] emitter = {(float)x,(float)y,(float)z,(float)dx,(float)dy,(float)dz};
        if (!project(data, stride, at, emitter, new float[6])) { reject("capture-emitter"); return null; }
        VpLocalCone.FrameMeta cone = pair.cone;
        if (cone == null || cone.frame != b.frame || cone.scene != b.scene || cone.number != number
                || cone.pair != pair || cone.actor != p || cone.item != item || cone.model != model) cone = null;
        VpLocalCone.Selection nativeSelection = VpLocalCone.selected(cone);
        // Metadata absence never rejects the existing geometry request or changes legacy behavior.
        Local request = new Local(b.frame,b.scene,number,item,item.getFullType(),model,model.modelScript.getMeshName(),raw,at,emitter,p,lamp,cone,nativeSelection,authoredFullDegrees);
        synchronized (batches) {
            int i = slotFor(b);
            TWLampGeometryQA.clear(b.lampGeometry,"cleared-remember-local-prev-batch");
            b.lampGeometry=cone;
            TWLampGeometryQA.clear(cone,"cleared-remember-local");
            locals[i] = request;
            carried[i] = null;
            mainContexts[i] = null;
            applied[i] = null;
            rejected[i] = false;
            scopeRejected[i] = false;
        }
        localSet++;
        return request;
    }

    private static boolean reject(String why) { localKept++; localLast=why; return false; }

    private static boolean same(ViewpointPass.Batch b, Local r) throws IllegalAccessException {
        return b != null && r != null && b.frame == r.frame && b.scene == r.scene
                && ViewpointBridge.frameNumber(b.frame) == r.number && ViewpointBridge.sceneOf(b.frame) == r.scene
                && r.item != null && r.type.equals(r.item.getFullType()) && r.model.modelScript != null
                && java.util.Objects.equals(r.mesh,r.model.modelScript.getMeshName());
    }

    /** One transform from local emitter to the actual drawn matrix; position uses w=1, bore uses w=0. */
    static boolean project(float[] data, int step, int index, float[] emitter, float[] out) {
        if (data == null || step < 16 || index < 0 || (long)index*step+16 > data.length
                || emitter == null || emitter.length != 6 || out == null || out.length < 6) return false;
        for (float v : emitter) if (!Float.isFinite(v)) return false;
        Matrix4f m = new Matrix4f().set(data,index*step);
        if (!m.isFinite() || Math.abs(m.determinant()) < 1e-12f || Math.abs(m.m03()) > 1e-6f
                || Math.abs(m.m13()) > 1e-6f || Math.abs(m.m23()) > 1e-6f || Math.abs(m.m33()-1) > 1e-6f) return false;
        Vector3f point = m.transformPosition(new Vector3f(emitter[0],emitter[1],emitter[2]));
        Vector3f direction = m.transformDirection(new Vector3f(emitter[3],emitter[4],emitter[5]));
        if (!point.isFinite() || !direction.isFinite() || direction.lengthSquared() < 1e-12f) return false;
        direction.normalize();
        if (!direction.isFinite()) return false;
        out[0]=point.x; out[1]=point.y; out[2]=point.z;
        out[3]=direction.x; out[4]=direction.y; out[5]=direction.z;
        return true;
    }

    /** Render thread: after native carry, read final ModelPass.draws (including latch and scope narrowing). */
    public static void drawn(Object lights, Object scene, Object pass) {
        if (!localReady) return;
        synchronized (batches) {
            int ownedSlot=-1;
            Local owner=null;
            try {
                ViewpointPass.Batch b = ViewpointPass.batchOf(scene);
                int i = b == null ? -1 : slot(b);
                if (i < 0 || locals[i] == null) return;
                Local r = locals[i];
                Object main = ViewpointBridge.frameContext();
                // An auxiliary pass is not this frame's main light producer. Reject it before
                // touching a valid binding; PiP copies the main carried arrays without re-carrying.
                if (main == null || contextLights.get(main) != lights || passOwn.get(pass) != r.raw) {
                    reject("draw-foreign-pass"); return;
                }
                ownedSlot=i;
                owner=r;
                carried[i] = null;
                mainContexts[i] = null;
                applied[i] = null;
                rejected[i] = true;
                TWLampGeometryQA.clear(r.cone,"cleared-vp-drawn-entry");
                Object spots = ViewpointBridge.spots(scene);
                if (!same(b,r) || contextScene.get(main) != scene || sceneModels.get(scene) != r.raw
                        || spots == null || !ViewpointBridge.flashOn(spots) || !ViewpointBridge.flashAtItem(spots)) {
                    TWLampGeometryQA.recordStage(r.cone,"cleared-vp-drawn-identity-or-hidden");
                    reject("draw-identity-or-hidden"); return;
                }
                Object draws = passDraws.get(pass);
                int n = draws == null ? 0 : count.getInt(draws);
                ModelInstance[] models = draws == null ? null : (ModelInstance[])instances.get(draws);
                int[] bits = draws == null ? null : (int[])flags.get(draws);
                if (r.draw >= n || models == null || bits == null || r.draw >= models.length || r.draw >= bits.length
                        || models[r.draw] != r.model || (bits[r.draw] & self) == 0) {
                    TWLampGeometryQA.recordStage(r.cone,"cleared-vp-drawn-model");
                    reject("draw-model"); return;
                }
                float[] projected = new float[6];
                float[] finalValues=(float[])values.get(draws);
                if (!project(finalValues,stride,r.draw,r.emitter,projected)) {
                    TWLampGeometryQA.recordStage(r.cone,"cleared-vp-drawn-matrix");
                    reject("draw-matrix"); return;
                }
                float[] itemLens = (float[])flashItem.get(lights);
                if (itemLens == null || itemLens.length < 3) {
                    TWLampGeometryQA.recordStage(r.cone,"cleared-vp-drawn-lens");
                    reject("draw-lens"); return;
                }
                System.arraycopy(projected,0,itemLens,0,3);
                System.arraycopy(projected,0,lenses,i*3,3);
                System.arraycopy(projected,3,dirs,i*3,3);
                carried[i] = lights;
                mainContexts[i] = main;
                rejected[i] = false;
                try { TWLampGeometryQA.drawn(r.cone,r,r.lamp,main,lights,finalValues,r.draw*stride,r.emitter); }
                catch (Throwable unavailable) { rejectGeometry(i,r,false,"cleared-qa-drawn-throw"); }
                if (r.cone != null) {
                    Object spotsForCone=ViewpointBridge.spots(scene);
                    VpLocalCone.Api api=VpLocalCone.fromNativeSpots(spotsForCone);
                    VpLocalCone.Slot beamSlot=api.slot(spotsForCone);
                    VpLocalCone.bind(r.cone,r.nativeSelection,coneLive(b,r,spotsForCone),r,main,lights,
                            r.item!=null && "EscapeFromZomboidFirearms".equals(r.item.getModule()),
                            r.lamp!=null && Double.isFinite(r.authoredFullDegrees),r.authoredFullDegrees,api,beamSlot);
                }
                localDrawn++;
            } catch (Throwable error) {
                rejectGeometry(ownedSlot,owner,false,"cleared-vp-drawn-throw");
                errors++; localLast="draw:"+error;
            }
        }
    }

    /**
     * Main thread (VpLights.move): frame b's flashlight is ours at the lens, the weapon's bore is (dx, dy
     * tiles, dz levels). Scene space as ViewpointPass.Batch.scene: (-x, z x LEVEL, -y); a direction takes
     * no relief lift.
     */
    static void set(ViewpointPass.Batch b, double dx, double dy, double dz) {
        double sx = -dx, sy = dz * ViewpointBridge.LEVEL, sz = -dy, n = Math.sqrt(sx * sx + sy * sy + sz * sz);
        if (b == null || !(n > 1e-6) || !ready && !detect()) {
            return;
        }
        synchronized (batches) {
            int i = slotFor(b);
            TWLampGeometryQA.clear(b.lampGeometry,"cleared-legacy-set");
            b.lampGeometry=null;
            locals[i] = null;
            carried[i] = null;
            mainContexts[i] = null;
            applied[i] = null;
            rejected[i] = false;
            scopeRejected[i] = false;
            dirs[i * 3] = (float) (sx / n);
            dirs[i * 3 + 1] = (float) (sy / n);
            dirs[i * 3 + 2] = (float) (sz / n);
        }
        set++;
    }

    /**
     * Main thread (VpLights.hide): Viewpoint's flashlight of this frame off (SpotDraws.flashOn, written by its
     * snapshot and read only by FlashShadow.aim): the weapon whose light it is is hidden by an action.
     */
    static void off(Object spots) throws IllegalAccessException {
        ViewpointBridge.field("viewpoint.render.SpotDraws.flashOn").setBoolean(spots, false);
        synchronized (batches) {
            for (int i=0;i<KEPT;i++) {
                try { if (batches[i] != null && ViewpointBridge.spots(batches[i].scene) == spots) {
                    applied[i]=null; rejected[i]=true; TWLampGeometryQA.clear(batches[i].lampGeometry,"cleared-flash-off");
                } }
                catch (ReflectiveOperationException | RuntimeException unavailable) { applied[i]=null; }
            }
        }
        hidden++;
    }

    /** Caller holds batches; only the already identified Local generation may lose its evidence. */
    private static void rejectGeometry(int i, Local owner, boolean scope) {
        rejectGeometry(i,owner,scope,scope ? "cleared-scope-rejected" : "cleared-slot-rejected");
    }

    private static void rejectGeometry(int i, Local owner, boolean scope, String stageReason) {
        if (i<0 || owner==null || locals[i]!=owner) return;
        if (scope) {
            scopeRejected[i]=true;
            TWLampGeometryQA.scopeRejected(owner.cone,owner,stageReason);
        } else {
            rejected[i]=true;
            TWLampGeometryQA.clear(owner.cone,stageReason);
        }
    }

    private static int slot(ViewpointPass.Batch b) {
        for (int i = 0; i < KEPT; i++) {
            if (batches[i] == b) {
                return i;
            }
        }
        return -1;
    }

    private static int slotFor(ViewpointPass.Batch b) {
        int i = slot(b);
        if (i < 0) { i=next; next=(next+1)%KEPT; batches[i]=b; applied[i]=null; mainContexts[i]=null; rejected[i]=false; scopeRejected[i]=false; }
        return i;
    }

    /** The actual context argument also distinguishes auxiliary/PiP map passes from the main scene. */
    public static void aim(Object shadow, boolean on, Object context) {
        // Only an owned main outcome may invalidate its witness. Auxiliary/PiP
        // callbacks must not erase a successful main -> foreign -> main sequence.
        synchronized (batches) {
            int ownedSlot=-1;
            Local owner=null;
            try {
                Object targetScene=localReady && context!=null ? contextScene.get(context) : null;
                ViewpointPass.Batch target=localReady ? ViewpointPass.batchOf(targetScene) : null;
                for (int i=0;i<KEPT;i++) if (context!=null && mainContexts[i]==context
                        && (!localReady || target!=null && batches[i]==target && target.scene==targetScene)) {
                    applied[i]=null;
                    if (locals[i]!=null) {
                        ownedSlot=i;
                        owner=locals[i];
                        if (!on || !ready) rejectGeometry(i,owner,false,!on ? "cleared-aim-flash-off" : "cleared-aim-not-ready");
                        else TWLampGeometryQA.aimStarting(owner.cone,owner);
                    }
                }
                if (!on || !ready) return;
                if (!localReady) { aim(shadow,on); return; }
                if (!apply(target,shadow,context,true)) rejectGeometry(ownedSlot,owner,false,"cleared-aim-apply-rejected");
            } catch (Throwable error) {
                rejectGeometry(ownedSlot,owner,false,"cleared-aim-throw");
                errors++; localLast="aim:"+error;
            } finally { coneAimOutcome(shadow,on,context); }
        }
    }

    private static VpLocalCone.Live coneLive(ViewpointPass.Batch b,Local r,Object spots) throws IllegalAccessException {
        InventoryItem held=r.actor==null ? null : r.actor.getPrimaryHandItem();
        Object active=held instanceof HandWeapon weapon ? weapon.getActiveLight() : null;
        return new VpLocalCone.Live(r.cone==null ? null : r.cone.pair,b.frame,b.scene,ViewpointBridge.frameNumber(b.frame),
                r.actor,held,r.actor==null ? null : r.actor.primaryHandModel,active,spots);
    }

    /** Public advice facade. The actual native context and renderer determine this call's bounded lease. */
    public static Object coneEnter(Object renderer,Object context) {
        if (!ready || !localReady || context==null || !VpLights.enabled) return null;
        try {
            Object scene=contextScene.get(context);
            ViewpointPass.Batch b=ViewpointPass.batchOf(scene);
            synchronized (batches) {
                int i=b==null ? -1 : slot(b);
                Local r=i<0 ? null : locals[i];
                if (r==null || r.cone==null) return null;
                Object spots=ViewpointBridge.spots(scene);
                VpLocalCone.Api api=VpLocalCone.fromNativeSpots(spots);
                VpLocalCone.Slot beamSlot=api.slot(spots);
                Object shadow=api.shadow(renderer);
                boolean candidate=same(b,r) && mainContexts[i]==context && carried[i]!=null
                        && contextLights.get(context)==carried[i] && shadow!=null && api.aimValues(shadow)!=null
                        && spots!=null && ViewpointBridge.flashOn(spots) && ViewpointBridge.flashAtItem(spots);
                VpLocalCone.Lease lease=VpLocalCone.enter(r.cone,VpLocalCone.bound(r.cone),coneLive(b,r,spots),
                        context,contextLights.get(context),beamSlot,candidate);
                if (lease!=null && lease.main) lease.nativeProducer=shadow;
                return lease;
            }
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return null; }
    }

    /** Public advice facade; explicit throwable outcome is preserved, never suppressed or replaced. */
    public static void coneExit(Object token,Throwable thrown) {
        if (token instanceof VpLocalCone.Lease lease) VpLocalCone.exit(lease,thrown);
    }

    private static void coneAimOutcome(Object shadow,boolean on,Object context) {
        if (context==null || !localReady) return;
        try {
            ViewpointPass.Batch b=ViewpointPass.batchOf(contextScene.get(context));
            synchronized (batches) {
                int i=b==null ? -1 : slot(b);
                Local r=i<0 ? null : locals[i];
                VpLocalCone.Lease lease=r==null ? null : VpLocalCone.current(r.cone);
                if (lease==null || !lease.main || lease.binding.ticket!=r || lease.binding.context!=context || lease.nativeProducer!=shadow) return;
                float[] state=lease.binding.api.aimValues(shadow);
                VpLocalCone.aimed(lease,on,state==null ? Float.NaN : state[0],state==null ? Float.NaN : state[1],geometryApplied(b,r));
            }
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { }
    }

    /** Snapshot at write ENTRY, before native code reads its selected immutable record. */
    public static Object coneWriteBeam(Object scene) {
        try {
            Object spots=ViewpointBridge.spots(scene);
            VpLocalCone.Slot field=VpLocalCone.fromNativeSpots(spots).slot(spots);
            return field==null ? null : field.get();
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return null; }
    }

    /** Actual native writer buffer/entry Beam only; never a getter after the enclosing lease restored the field. */
    public static void coneWritten(Object shadow,Object scene,Object entryBeam,java.nio.FloatBuffer output,int start,Throwable thrown) {
        try {
            ViewpointPass.Batch b=ViewpointPass.batchOf(scene);
            synchronized (batches) {
                int i=b==null ? -1 : slot(b);
                Local r=i<0 ? null : locals[i];
                VpLocalCone.Lease lease=r==null ? null : VpLocalCone.current(r.cone);
                if (lease==null || !lease.main || lease.binding.ticket!=r || lease.nativeProducer!=shadow) return;
                VpLocalCone.written(lease,entryBeam,output,start,geometryApplied(b,r),thrown);
            }
        } catch (RuntimeException | LinkageError unavailable) { }
    }

    /** Render thread, exit of FlashShadow.aim: the light is on and its frame's direction is ours - replace it. */
    public static void aim(Object shadow, boolean on) {
        if (!on || !ready) {
            return;
        }
        try {
            apply(ViewpointPass.batchOf(ViewpointBridge.currentScene()), shadow);
        } catch (Throwable t) {
            errors++;
            String message = "aim: " + t;
            if (!message.equals(last)) {
                last = message;
                System.out.println("[TWZB] Viewpoint flashlight aim " + message + ", the light follows the view this frame");
            }
        }
    }

    /** Frame b's direction, when it carries ours, into the flashlight's map view (shadow: FlashShadow); true when replaced. */
    static boolean apply(ViewpointPass.Batch b, Object shadow) throws IllegalAccessException {
        return apply(b,shadow,null);
    }

    static boolean apply(ViewpointPass.Batch b, Object shadow, Object context) throws IllegalAccessException {
        return apply(b,shadow,context,false);
    }

    private static boolean apply(ViewpointPass.Batch b, Object shadow, Object context, boolean publish) throws IllegalAccessException {
        float x, y, z;
        Local completed = null;
        int completedSlot = -1;
        synchronized (batches) {
            int i = b == null ? -1 : slot(b);
            if (i < 0) {
                kept++;
                return false;
            }
            Local request = locals[i];
            if (request != null) {
                if (context == null || !same(b,request) || carried[i] == null || contextLights.get(context) != carried[i]
                        || contextScene.get(context) != request.scene) return reject("aim-identity");
                float[] point = (float[])lens.get(map.get(shadow));
                if (point == null || point.length < 3) return reject("aim-lens");
                System.arraycopy(lenses,i*3,point,0,3);
                completed=request; completedSlot=i;
            }
            x = dirs[i * 3];
            y = dirs[i * 3 + 1];
            z = dirs[i * 3 + 2];
        }
        float[] d = (float[]) dir.get(map.get(shadow));
        d[0] = x;
        d[1] = y;
        d[2] = z;
        if (publish && completed != null && completed.lamp != null) {
            synchronized (batches) {
                int i=completedSlot;
                try {
                    if (locals[i] == completed && mainContexts[i] == context && carried[i] != null) {
                        Object binding=map.get(shadow);
                        float[] point=(float[])lens.get(binding);
                        float[] copied=(float[])flashItem.get(carried[i]);
                        if (point != null && point.length >= 3 && d.length >= 3 && copied != null && copied.length >= 3
                                && copied[0] == point[0] && copied[1] == point[1] && copied[2] == point[2]) {
                            applied[i]=new Applied(completed,context,carried[i],shadow,binding,point,d,copied,point[0],point[1],point[2],x,y,z);
                            try { TWLampGeometryQA.aimed(completed.cone,completed,context,carried[i],shadow,binding,copied,point,d); }
                            catch (Throwable unavailable) { rejectGeometry(i,completed,false,"cleared-qa-aimed-throw"); }
                        }
                    }
                } catch (ReflectiveOperationException | RuntimeException unavailable) {
                    applied[i]=null;
                    if (mainContexts[i]==context) rejectGeometry(i,completed,false,"cleared-aim-publish-throw");
                }
            }
        }
        aimed++;
        return true;
    }

    /** The existing scope decision, also recorded in its optional debug carrier without another query. */
    public static boolean nativeApplied(ViewpointPass.Batch b, Object ticket) {
        boolean result=geometryApplied(b,ticket);
        synchronized (batches) {
            int i=b==null ? -1 : slot(b);
            Local owner=i<0 || locals[i]!=ticket ? null : locals[i];
            if (owner==null) return result;
            try {
                VpLocalCone.FrameMeta f=b.lampGeometry==owner.cone ? owner.cone : null;
                TWLampGeometryQA.Pending p=f==null ? null : f.geometry;
                boolean copy=p!=null && p.copied && p.scopeContext!=null && contextScene.get(p.scopeContext)==f.scene && contextLights.get(p.scopeContext)==p.scopeLights
                        && flashItem.get(p.scopeLights)==p.scopeArray;
                boolean ok=result && (p==null || copy);
                boolean certified=TWLampGeometryQA.consumed(f,ticket,ok);
                if (certified && TWLampGeometryQA.currentSample(f,ticket,mainContexts[i],owner.lamp)) scopeRejected[i]=false;
                else rejectGeometry(i,owner,true);
            } catch (Throwable unavailable) { rejectGeometry(i,owner,true); }
        }
        return result;
    }

    /** Same established validation, used internally by aim/write without generating a consumer sample. */
    private static boolean geometryApplied(ViewpointPass.Batch b, Object ticket) {
        if (!ready || !localReady || !VpLights.enabled || !(ticket instanceof Local request) || request.lamp == null) return false;
        try {
            synchronized (batches) {
                int i=b == null ? -1 : slot(b);
                Applied witness=i < 0 ? null : applied[i];
                if (witness == null || witness.request != request || locals[i] != request || !same(b,request)
                        || mainContexts[i] != witness.context || carried[i] != witness.lights
                        || contextScene.get(witness.context) != request.scene || contextLights.get(witness.context) != witness.lights
                        || request.actor == null || request.actor.getPrimaryHandItem() != request.item
                        || request.actor.primaryHandModel != request.model || !(request.item instanceof HandWeapon weapon)
                        || weapon.getActiveLight() != request.lamp) return false;
                Object spots=ViewpointBridge.spots(request.scene);
                if (spots == null || !ViewpointBridge.flashOn(spots) || !ViewpointBridge.flashAtItem(spots)
                        || map.get(witness.shadow) != witness.map || lens.get(witness.map) != witness.lens || dir.get(witness.map) != witness.dir
                        || flashItem.get(witness.lights) != witness.carriedLens) return false;
                return witness.lens.length >= 3 && witness.dir.length >= 3 && witness.carriedLens.length >= 3
                        && witness.carriedLens[0] == witness.x && witness.carriedLens[1] == witness.y && witness.carriedLens[2] == witness.z
                        && witness.lens[0] == witness.x && witness.lens[1] == witness.y && witness.lens[2] == witness.z
                        && witness.dir[0] == witness.dx && witness.dir[1] == witness.dy && witness.dir[2] == witness.dz;
            }
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return false; }
    }

    /** An original copyLights failure may reject only its proven current Local; caller keeps the throwable. */
    public static void geometryCopyFailed(Object main,Object scope,Object from,Object to) {
        synchronized (batches) {
            for (int i=0;i<KEPT;i++) {
                Local r=locals[i]; ViewpointPass.Batch b=batches[i];
                try {
                    if (r==null || b==null || r.cone==null || b.lampGeometry!=r.cone || mainContexts[i]!=main
                            || main==null || scope==null || main==scope || b.scene!=r.scene || b.frame!=r.frame
                            || ViewpointPass.batchOf(r.scene)!=b || contextScene.get(main)!=r.scene || contextScene.get(scope)!=r.scene) continue;
                    if (from!=carried[i] || from==null || to==null || from==to
                            || contextLights.get(main)!=from || contextLights.get(scope)!=to) continue;
                    rejectGeometry(i,r,true,"cleared-copy-lights-failed");
                } catch (Throwable unavailable) { }
            }
        }
    }

    /** Original copyLights normal exit only. Failure affects this debug certificate, never the original copy. */
    public static void geometryCopied(Object main,Object scope) {
        synchronized (batches) {
            for (int i=0;i<KEPT;i++) {
                Local r=locals[i]; ViewpointPass.Batch b=batches[i];
                boolean owned=false;
                try {
                    if (r==null || b==null || r.cone==null || b.lampGeometry!=r.cone || mainContexts[i]!=main
                            || main==null || scope==null || main==scope || contextScene.get(main)!=b.scene || contextScene.get(scope)!=b.scene) continue;
                    Object from=contextLights.get(main),to=contextLights.get(scope);
                    if (from!=carried[i] || from==null || to==null || from==to) continue;
                    owned=true;
                    if (!same(b,r)) { rejectGeometry(i,r,true,"cleared-copy-lights-batch-mismatch"); continue; }
                    TWLampGeometryQA.Pending p=r.cone.geometry;
                    if (p!=null && p.ticket==r) p.copied=false;
                    TWLampGeometryQA.copied(r.cone,r,main,scope,from,to,(float[])flashItem.get(from),(float[])flashItem.get(to));
                    if (p==null || p!=r.cone.geometry || p.ticket!=r || !p.copied || p.scopeContext!=scope || p.scopeLights!=to) {
                        rejectGeometry(i,r,true,"cleared-copy-lights-verify");
                    }
                } catch (Throwable unavailable) { if (owned) rejectGeometry(i,r,true,"cleared-copy-lights-throw"); }
            }
        }
    }

    /** Read only the already completed sample. No clock, pose producer or nativeApplied call. */
    static se.krka.kahlua.vm.KahluaTable geometrySnapshot(IsoPlayer actor,HandWeapon item,WeaponPart lamp) throws IllegalAccessException {
        return evaluateGeometrySnapshot(actor,item,lamp,false);
    }

    /** Single-evaluation detached observation over the same batches lock and sample winner. */
    static se.krka.kahlua.vm.KahluaTable geometrySnapshotDiagnostic(IsoPlayer actor,HandWeapon item,WeaponPart lamp) throws IllegalAccessException {
        return evaluateGeometrySnapshot(actor,item,lamp,true);
    }

    private static boolean preferDiagnosticCandidate(int tier,long frame,int stage,int bestTier,long bestFrame,int bestStage) {
        if (tier!=bestTier) return tier>bestTier;
        if (frame!=bestFrame) return frame>bestFrame;
        return stage>bestStage;
    }

    private static String sameMismatchDetail(ViewpointPass.Batch b,Local r) throws IllegalAccessException {
        if (b==null || r==null) return "null-batch-or-local";
        if (b.frame!=r.frame) return "batch-frame-mismatch";
        if (b.scene!=r.scene) return "batch-scene-mismatch";
        if (ViewpointBridge.frameNumber(b.frame)!=r.number) return "recycled-native-frame-number";
        if (ViewpointBridge.sceneOf(b.frame)!=r.scene) return "recycled-native-frame-scene";
        if (r.item==null || !r.type.equals(r.item.getFullType())) return "item-type-mismatch";
        if (r.model.modelScript==null || !java.util.Objects.equals(r.mesh,r.model.modelScript.getMeshName())) return "model-mesh-mismatch";
        return "batch-identity-mismatch";
    }

    private static se.krka.kahlua.vm.KahluaTable evaluateGeometrySnapshot(IsoPlayer actor,HandWeapon item,WeaponPart lamp,boolean diagnostic) throws IllegalAccessException {
        if (!ready) return diagnostic ? TWLampGeometryQA.diagnosticTable(null,"unsupported-guard","flash-aim-not-ready",0,Long.MIN_VALUE,Long.MIN_VALUE,null) : null;
        if (!localReady) return diagnostic ? TWLampGeometryQA.diagnosticTable(null,"unsupported-guard","local-cone-not-ready",0,Long.MIN_VALUE,Long.MIN_VALUE,null) : null;
        if (!VpLights.enabled) return diagnostic ? TWLampGeometryQA.diagnosticTable(null,"unsupported-guard","vp-lights-disabled",0,Long.MIN_VALUE,Long.MIN_VALUE,null) : null;
        if (actor.getPrimaryHandItem()!=item) return diagnostic ? TWLampGeometryQA.diagnosticTable(null,"unsupported-guard","primary-hand-item-mismatch",0,Long.MIN_VALUE,Long.MIN_VALUE,null) : null;
        if (item.getActiveLight()!=lamp) return diagnostic ? TWLampGeometryQA.diagnosticTable(null,"unsupported-guard","active-light-mismatch",0,Long.MIN_VALUE,Long.MIN_VALUE,null) : null;
        synchronized (batches) {
            TWLampGeometryQA.Sample found=null;
            Object current=ViewpointBridge.frameContext();
            if (current==null) {
                return diagnostic ? TWLampGeometryQA.diagnosticTable(null,"current-owner-or-context-mismatch","null-current-frame-context",0,Long.MIN_VALUE,Long.MIN_VALUE,null) : null;
            }
            long maxRejected=Long.MIN_VALUE;
            for (int i=0;i<KEPT;i++) {
                Local r=locals[i]; ViewpointPass.Batch b=batches[i];
                // A failed predicate cannot erase its own rejection. byScene bounds it to postRender.
                if (r!=null && b!=null && r.cone!=null && (rejected[i] || scopeRejected[i])
                        && ViewpointPass.batchOf(r.scene)==b && r.actor==actor && r.item==item && r.lamp==lamp
                        && r.cone.number>maxRejected) maxRejected=r.cone.number;
            }
            int matchingSlots=0, nonNullSlots=0, bestTier=-1, bestStage=-1;
            long bestFrame=Long.MIN_VALUE;
            String bestCategory=null, bestDetail=null, bestPending=null;
            VpLocalCone.FrameMeta bestMeta=null;
            for (int i=0;i<KEPT;i++) {
                Local r=locals[i]; ViewpointPass.Batch b=batches[i];
                if (r!=null || b!=null) nonNullSlots++;
                if (r==null || b==null || r.cone==null) {
                    if (diagnostic && r!=null && r.actor==actor && r.item==item && r.lamp==lamp
                            && preferDiagnosticCandidate(0,r.number,0,bestTier,bestFrame,bestStage)) {
                        bestTier=0; bestFrame=r.number; bestStage=0;
                        bestCategory="no-matching-slot";
                        bestDetail=b==null ? "slot-missing-batch" : "slot-missing-cone";
                        bestPending=null;
                        bestMeta=null;
                    }
                    continue;
                }
                boolean ownSlot = r.actor==actor && r.item==item && r.lamp==lamp;
                if (ownSlot) matchingSlots++;
                if (rejected[i] || scopeRejected[i]) {
                    if (diagnostic && ownSlot) {
                        int tier = mainContexts[i]==current ? 4 : (ViewpointPass.batchOf(r.scene)==b ? 3 : 1);
                        if (preferDiagnosticCandidate(tier,r.cone.number,1,bestTier,bestFrame,bestStage)) {
                            bestTier=tier; bestFrame=r.cone.number; bestStage=1;
                            bestCategory="rejection-barrier";
                            bestDetail=rejected[i] && scopeRejected[i] ? "slot-rejected-and-scope-rejected"
                                    : (rejected[i] ? "slot-rejected" : "slot-scope-rejected");
                            bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                            bestMeta=r.cone;
                        }
                    }
                    continue;
                }
                if (r.cone.number<=maxRejected) {
                    if (diagnostic && ownSlot) {
                        int tier = mainContexts[i]==current ? 4 : (ViewpointPass.batchOf(r.scene)==b ? 3 : 1);
                        if (preferDiagnosticCandidate(tier,r.cone.number,2,bestTier,bestFrame,bestStage)) {
                            bestTier=tier; bestFrame=r.cone.number; bestStage=2;
                            bestCategory="rejection-barrier";
                            bestDetail="older-or-equal-to-rejected-barrier";
                            bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                            bestMeta=r.cone;
                        }
                    }
                    continue;
                }
                if (b.lampGeometry!=r.cone) {
                    if (diagnostic && ownSlot) {
                        int tier = mainContexts[i]==current ? 4 : 1;
                        if (preferDiagnosticCandidate(tier,r.cone.number,3,bestTier,bestFrame,bestStage)) {
                            bestTier=tier; bestFrame=r.cone.number; bestStage=3;
                            bestCategory="current-owner-or-context-mismatch";
                            bestDetail=b.lampGeometry==null ? "batch-lamp-geometry-cleared" : "batch-lamp-geometry-owner-mismatch";
                            bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                            bestMeta=r.cone;
                        }
                    }
                    continue;
                }
                if (!same(b,r)) {
                    if (diagnostic && ownSlot) {
                        int tier = mainContexts[i]==current ? 4 : (ViewpointPass.batchOf(r.scene)==b ? 2 : 1);
                        if (preferDiagnosticCandidate(tier,r.cone.number,4,bestTier,bestFrame,bestStage)) {
                            bestTier=tier; bestFrame=r.cone.number; bestStage=4;
                            bestCategory="current-owner-or-context-mismatch";
                            bestDetail=sameMismatchDetail(b,r);
                            bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                            bestMeta=r.cone;
                        }
                    }
                    continue;
                }
                if (ViewpointPass.batchOf(r.scene)!=b) {
                    if (diagnostic && ownSlot) {
                        int tier = mainContexts[i]==current ? 4 : 1;
                        if (preferDiagnosticCandidate(tier,r.cone.number,5,bestTier,bestFrame,bestStage)) {
                            bestTier=tier; bestFrame=r.cone.number; bestStage=5;
                            bestCategory="current-owner-or-context-mismatch";
                            bestDetail="scene-batch-binding-mismatch";
                            bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                            bestMeta=r.cone;
                        }
                    }
                    continue;
                }
                if (!ownSlot) continue;
                if (r.model!=actor.primaryHandModel) {
                    if (diagnostic) {
                        int tier = mainContexts[i]==current ? 4 : 2;
                        if (preferDiagnosticCandidate(tier,r.cone.number,6,bestTier,bestFrame,bestStage)) {
                            bestTier=tier; bestFrame=r.cone.number; bestStage=6;
                            bestCategory="current-owner-or-context-mismatch";
                            bestDetail="actor-primary-model-mismatch";
                            bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                            bestMeta=r.cone;
                        }
                    }
                    continue;
                }
                TWLampGeometryQA.Sample s=r.cone.geometrySample;
                if (s==null) {
                    if (diagnostic) {
                        String pObs=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                        int tier; int stage; String cat; String det;
                        if (mainContexts[i]!=null && mainContexts[i]!=current) {
                            tier=2; stage=7; cat="current-owner-or-context-mismatch"; det="slot-main-context-mismatch";
                        } else if (mainContexts[i]==null) {
                            tier=2; stage=7; cat="missing-pending-or-sample"; det="missing-pending-and-sample-unrecorded-main-context";
                        } else {
                            tier=4; stage=8;
                            if ("foreign-owner-or-context".equals(pObs)) {
                                cat="current-owner-or-context-mismatch"; det="pending-owner-or-context-mismatch";
                            } else if ("absent".equals(pObs)) {
                                cat="missing-pending-or-sample"; det="missing-pending-and-sample";
                            } else {
                                cat="missing-pending-or-sample"; det="missing-sample-pending-"+pObs;
                            }
                        }
                        if (preferDiagnosticCandidate(tier,r.cone.number,stage,bestTier,bestFrame,bestStage)) {
                            bestTier=tier; bestFrame=r.cone.number; bestStage=stage;
                            bestCategory=cat; bestDetail=det; bestPending=pObs;
                            bestMeta=r.cone;
                        }
                    }
                    continue;
                }
                if (s.owner!=r.cone || s.ticket!=r || s.mainContext!=current || mainContexts[i]!=current) {
                    if (diagnostic) {
                        int tier = (mainContexts[i]==current || s.mainContext==current) ? 4 : 2;
                        if (preferDiagnosticCandidate(tier,r.cone.number,9,bestTier,bestFrame,bestStage)) {
                            bestTier=tier; bestFrame=r.cone.number; bestStage=9;
                            bestCategory="current-owner-or-context-mismatch";
                            bestDetail=s.owner!=r.cone ? "sample-owner-mismatch"
                                    : (s.ticket!=r ? "sample-ticket-mismatch"
                                    : (s.mainContext!=current ? "sample-main-context-mismatch" : "slot-main-context-mismatch"));
                            bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                            bestMeta=null;
                        }
                    }
                    continue;
                }
                FpPose.Request liveRequest=FpPose.requests.get(actor);
                if (liveRequest!=s.request) {
                    if (diagnostic && preferDiagnosticCandidate(4,r.cone.number,10,bestTier,bestFrame,bestStage)) {
                        bestTier=4; bestFrame=r.cone.number; bestStage=10;
                        bestCategory="current-owner-or-context-mismatch";
                        bestDetail=liveRequest==null ? "missing-live-pose-request" : "replaced-live-pose-request";
                        bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                        bestMeta=null;
                    }
                    continue;
                }
                if (s.request.item!=item || s.request.source!=s.requestSource || !(r.cone.pair instanceof SightDrawFrame.Pair pair)) {
                    if (diagnostic && preferDiagnosticCandidate(4,r.cone.number,10,bestTier,bestFrame,bestStage)) {
                        bestTier=4; bestFrame=r.cone.number; bestStage=10;
                        bestCategory="current-owner-or-context-mismatch";
                        bestDetail=s.request.item!=item ? "request-item-mismatch"
                                : (s.request.source!=s.requestSource ? "request-source-mismatch" : "missing-canonical-pair");
                        bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                        bestMeta=null;
                    }
                    continue;
                }
                boolean pairFresh=FpPose.freshFrame(s.requestFrame,pair.worldFrame);
                boolean stampFresh=pairFresh && FpPose.freshFrame(s.requestFrame,s.request.stampFrame);
                if (!stampFresh) {
                    if (diagnostic && preferDiagnosticCandidate(4,r.cone.number,11,bestTier,bestFrame,bestStage)) {
                        bestTier=4; bestFrame=r.cone.number; bestStage=11;
                        bestCategory="stale-request-freshness";
                        bestDetail=!pairFresh ? "request-vs-pair-world-frame-unfresh" : "request-vs-stamp-frame-unfresh";
                        bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                        bestMeta=null;
                    }
                    continue;
                }
                Object spots=ViewpointBridge.spots(r.scene);
                boolean flashOn=spots!=null && ViewpointBridge.flashOn(spots);
                boolean flashAtItem=flashOn && ViewpointBridge.flashAtItem(spots);
                if (!flashAtItem) {
                    if (diagnostic && preferDiagnosticCandidate(4,r.cone.number,12,bestTier,bestFrame,bestStage)) {
                        bestTier=4; bestFrame=r.cone.number; bestStage=12;
                        bestCategory="unsupported-lights";
                        bestDetail=spots==null ? "null-scene-spots" : (!flashOn ? "spots-flash-off" : "spots-flash-not-at-item");
                        bestPending=TWLampGeometryQA.pendingObservation(r.cone.geometry,r.cone,r,current);
                        bestMeta=null;
                    }
                    continue;
                }
                if (found==null || s.owner.number>found.owner.number) found=s;
            }
            se.krka.kahlua.vm.KahluaTable out=TWLampGeometryQA.table(found);
            if (!diagnostic) return out;
            if (out!=null) {
                return TWLampGeometryQA.diagnosticTable(out,"accepted","complete-sample",matchingSlots,found.owner.number,maxRejected,null);
            }
            if (found!=null) {
                String postCategory="stale-request-freshness", postDetail="table-postcheck-concurrent-change";
                if (!(found.owner.pair instanceof SightDrawFrame.Pair pair) || !(found.owner.actor instanceof IsoPlayer sampleActor)) {
                    postCategory="current-owner-or-context-mismatch"; postDetail="table-postcheck-owner-or-pair-mismatch";
                } else if (found.request==null || FpPose.requests.get(sampleActor)!=found.request
                        || found.request.item!=found.owner.item || found.request.source!=found.requestSource) {
                    postCategory="current-owner-or-context-mismatch"; postDetail="table-postcheck-owner-or-request-mismatch";
                } else if (found.requestSource==null) {
                    postCategory="current-owner-or-context-mismatch"; postDetail="table-null-request-source";
                } else if (!Double.isFinite(found.ads)) {
                    postCategory="unsupported-guard"; postDetail="table-nonfinite-sample-ads";
                } else if (!FpPose.freshFrame(found.requestFrame,pair.worldFrame)
                        || !FpPose.freshFrame(found.requestFrame,found.request.stampFrame)) {
                    postCategory="stale-request-freshness"; postDetail="table-postcheck-request-unfresh";
                }
                return TWLampGeometryQA.diagnosticTable(null,postCategory,postDetail,matchingSlots,found.owner.number,maxRejected,"absent");
            }
            if (bestCategory!=null) {
                return TWLampGeometryQA.diagnosticTable(null,bestCategory,bestDetail,matchingSlots,bestFrame,maxRejected,bestPending,bestMeta);
            }
            String emptyDetail=nonNullSlots==0 ? "empty-batches-ring" : "no-slot-for-actor-item-lamp";
            return TWLampGeometryQA.diagnosticTable(null,"no-matching-slot",emptyDetail,0,Long.MIN_VALUE,maxRejected,null);
        }
    }

    /** Same accepted-draw carrier, read without requiring a scope. Missing live Request stays unknown. */
    static se.krka.kahlua.vm.KahluaTable geometryPhaseSnapshot(IsoPlayer actor,HandWeapon item,WeaponPart lamp) throws IllegalAccessException {
        if (!ready || !localReady || !VpLights.enabled || actor.getPrimaryHandItem()!=item || item.getActiveLight()!=lamp) return null;
        synchronized (batches) {
            Object current=ViewpointBridge.frameContext();
            if (current==null) return null;
            long maxRejected=Long.MIN_VALUE;
            for (int i=0;i<KEPT;i++) {
                Local r=locals[i]; ViewpointPass.Batch b=batches[i];
                if (r!=null && b!=null && r.cone!=null && rejected[i]
                        && ViewpointPass.batchOf(r.scene)==b && r.actor==actor && r.item==item && r.lamp==lamp
                        && r.cone.number>maxRejected) maxRejected=r.cone.number;
            }
            VpLocalCone.FrameMeta bestCone=null;
            Local bestLocal=null;
            for (int i=0;i<KEPT;i++) {
                Local r=locals[i]; ViewpointPass.Batch b=batches[i];
                if (r==null || b==null || r.cone==null || rejected[i] || r.cone.number<=maxRejected
                        || b.lampGeometry!=r.cone || !same(b,r)
                        || ViewpointPass.batchOf(r.scene)!=b || r.actor!=actor || r.item!=item || r.lamp!=lamp || r.model!=actor.primaryHandModel
                        || mainContexts[i]!=current) continue;
                Object spots=ViewpointBridge.spots(r.scene);
                if (spots==null || !ViewpointBridge.flashOn(spots) || !ViewpointBridge.flashAtItem(spots)) continue;
                if (bestCone==null || r.cone.number>bestCone.number) { bestCone=r.cone; bestLocal=r; }
            }
            return bestCone==null ? null : TWLampGeometryQA.phaseTable(bestCone,bestLocal,current);
        }
    }

    /** QA: "status= set= aimed= kept= hidden= errors=". */
    public static String info() {
        return "status=" + status + " set=" + set + " aimed=" + aimed + " kept=" + kept + " hidden=" + hidden + " errors=" + errors
                + " localStatus=" + localStatus + " localSet=" + localSet + " localDrawn=" + localDrawn + " localKept=" + localKept + " localLast=" + localLast;
    }

    @Patch(className = "viewpoint.render.CarriedLights", methodName = "carry", strictMatch = true)
    public static class Carried {
        @Patch.OnExit
        public static void exit(@Patch.This Object lights, @Patch.Argument(0) Object scene, @Patch.Argument(1) Object pass) {
            VpFlashAim.drawn(lights, scene, pass);
        }
    }
}
