package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Exposer;
import se.krka.kahlua.vm.KahluaTable;
import zombie.Lua.LuaManager;
import zombie.characters.IsoPlayer;
import zombie.core.Core;
import zombie.inventory.types.HandWeapon;
import zombie.inventory.types.WeaponPart;

/** Debug reads of the existing lamp carrier. No producer, frame store, clock or geometry is added. */
@Exposer.LuaClass
public final class TWLampGeometryQA {
    private TWLampGeometryQA() { }

    /** Mutable only between the four existing checkpoints; never exposed to Lua. */
    static final class Pending {
        final VpLocalCone.FrameMeta owner;
        final Object ticket, lamp, mainContext, mainLights;
        final FpPose.Request request;
        final KahluaTable requestSource;
        final long requestStamp, requestFrame;
        final double ads;
        // finalDraw16, emitter6, mainCarrier3, mapLens3, mapDir3, scopeCopied3.
        final float[] values = new float[34];
        Object shadow, map, scopeContext, scopeLights;
        float[] carriedArray, lensArray, dirArray, scopeArray;
        boolean aimed, copied;
        Pending(VpLocalCone.FrameMeta owner, Object ticket, Object lamp, Object mainContext, Object mainLights, FpPose.Request request) {
            this.owner=owner; this.ticket=ticket; this.lamp=lamp; this.mainContext=mainContext; this.mainLights=mainLights;
            this.request=request; requestSource=request.source; requestStamp=request.stamp; requestFrame=request.stampFrame; ads=request.ads;
        }
    }

    /** Owns the one 34-float array after completion. No method mutates it or exposes it. */
    static final class Sample {
        final VpLocalCone.FrameMeta owner;
        final Object ticket, lamp, mainContext, scopeContext;
        final FpPose.Request request;
        final KahluaTable requestSource;
        final long requestStamp, requestFrame;
        final double ads;
        private final float[] values;
        Sample(Pending p) {
            owner=p.owner; ticket=p.ticket; lamp=p.lamp; mainContext=p.mainContext; scopeContext=p.scopeContext;
            request=p.request; requestSource=p.requestSource; requestStamp=p.requestStamp; requestFrame=p.requestFrame; ads=p.ads; values=p.values;
        }
    }

    private static void clearStage(VpLocalCone.FrameMeta f) {
        if (f != null) {
            f.geometryStage=null;
            f.geometryRequestFrame=Long.MIN_VALUE;
            f.geometryPairWorldFrame=Long.MIN_VALUE;
        }
    }

    private static void stage(VpLocalCone.FrameMeta f, String reason, long reqFrame, long pairWorldFrame) {
        if (f == null) return;
        if (!Core.debug) { clearStage(f); return; }
        f.geometryStage=reason;
        f.geometryRequestFrame=reqFrame;
        f.geometryPairWorldFrame=pairWorldFrame;
    }

    static void recordStage(VpLocalCone.FrameMeta f, String stageReason) {
        if (f == null) return;
        if (!Core.debug) { clearStage(f); return; }
        stage(f,stageReason,liveRequestFrameOf(f),pairWorldOf(f));
    }

    private static long pairWorldOf(VpLocalCone.FrameMeta f) {
        return f!=null && f.pair instanceof SightDrawFrame.Pair pair ? pair.worldFrame : Long.MIN_VALUE;
    }

    private static long liveRequestFrameOf(VpLocalCone.FrameMeta f) {
        if (f==null || !(f.actor instanceof IsoPlayer actor)) return Long.MIN_VALUE;
        FpPose.Request req=FpPose.requests.get(actor);
        return req==null ? Long.MIN_VALUE : req.stampFrame;
    }

    static void clear(VpLocalCone.FrameMeta f) {
        clear(f,"cleared-direct");
    }

    static void clear(VpLocalCone.FrameMeta f, String stageReason) {
        if (f == null) return;
        f.geometry=null;
        f.geometrySample=null;
        if (!Core.debug) { clearStage(f); return; }
        stage(f,stageReason,liveRequestFrameOf(f),pairWorldOf(f));
    }

    static void scopeRejected(VpLocalCone.FrameMeta f, Object ticket, String stageReason) {
        if (f==null) return;
        Sample prevSample=Core.debug ? f.geometrySample : null;
        f.geometrySample=null;
        Pending pending=f.geometry;
        if (pending!=null && pending.owner==f && pending.ticket==ticket) pending.copied=false;
        if (!Core.debug) { clearStage(f); return; }
        if (pending!=null) return;
        if (prevSample!=null) {
            if (f.geometryStage==null || "consumed-sample-created".equals(f.geometryStage)) {
                stage(f,stageReason,prevSample.requestFrame,pairWorldOf(f));
            }
        } else if (f.geometryStage==null || "drawn-pending-created".equals(f.geometryStage)) {
            stage(f,stageReason,liveRequestFrameOf(f),pairWorldOf(f));
        }
    }

    /** Accepted final carry only: copy the actual final matrix, never Pair.root. */
    static void drawn(VpLocalCone.FrameMeta f, Object ticket, Object lamp, Object context, Object lights, float[] data, int offset, float[] emitter) {
        if (f != null) { f.geometry=null; f.geometrySample=null; }
        if (!Core.debug || f==null) { clearStage(f); return; }
        if (!(f.pair instanceof SightDrawFrame.Pair pair)) { stage(f,"drawn-missing-pair",Long.MIN_VALUE,Long.MIN_VALUE); return; }
        if (!(f.actor instanceof IsoPlayer actor)) { stage(f,"drawn-missing-actor",Long.MIN_VALUE,pair.worldFrame); return; }
        if (ticket==null) { stage(f,"drawn-null-ticket",Long.MIN_VALUE,pair.worldFrame); return; }
        if (lamp==null) { stage(f,"drawn-null-lamp",Long.MIN_VALUE,pair.worldFrame); return; }
        if (context==null) { stage(f,"drawn-null-context",Long.MIN_VALUE,pair.worldFrame); return; }
        if (lights==null) { stage(f,"drawn-null-lights",Long.MIN_VALUE,pair.worldFrame); return; }
        if (data==null || offset<0 || offset>data.length-16) { stage(f,"drawn-invalid-matrix-slice",Long.MIN_VALUE,pair.worldFrame); return; }
        if (emitter==null || emitter.length!=6) { stage(f,"drawn-invalid-emitter",Long.MIN_VALUE,pair.worldFrame); return; }
        FpPose.Request request=FpPose.requests.get(actor);
        if (request==null) { stage(f,"drawn-null-pose-request",Long.MIN_VALUE,pair.worldFrame); return; }
        if (request.item!=f.item) { stage(f,"drawn-request-item-mismatch",Long.MIN_VALUE,pair.worldFrame); return; }
        if (request.source==null) { stage(f,"drawn-null-request-source",Long.MIN_VALUE,pair.worldFrame); return; }
        if (!Double.isFinite(request.ads)) { stage(f,"drawn-nonfinite-request-ads",Long.MIN_VALUE,pair.worldFrame); return; }
        long stampFrame=request.stampFrame, pairWorld=pair.worldFrame;
        if (!FpPose.freshFrame(stampFrame,pairWorld)) {
            stage(f,stampFrame<0 ? "drawn-request-negative-stamp-frame"
                    : (stampFrame>pairWorld ? "drawn-request-stamp-ahead-of-pair-world"
                    : "drawn-request-stamp-stale-behind-pair-world"),stampFrame,pairWorld);
            return;
        }
        Pending p=new Pending(f,ticket,lamp,context,lights,request);
        if (!Double.isFinite(p.ads)) { stage(f,"drawn-nonfinite-pending-ads",p.requestFrame,pairWorld); return; }
        if (!FpPose.freshFrame(p.requestFrame,pairWorld)) {
            stage(f,p.requestFrame<0 ? "drawn-pending-negative-request-frame"
                    : (p.requestFrame>pairWorld ? "drawn-pending-frame-ahead-of-pair-world"
                    : "drawn-pending-frame-stale-behind-pair-world"),p.requestFrame,pairWorld);
            return;
        }
        System.arraycopy(data,offset,p.values,0,16);
        System.arraycopy(emitter,0,p.values,16,6);
        for (int i=0;i<22;i++) {
            if (!Float.isFinite(p.values[i])) {
                stage(f,i<16 ? "drawn-nonfinite-matrix-value" : "drawn-nonfinite-emitter-value",p.requestFrame,pairWorld);
                return;
            }
        }
        f.geometry=p;
        stage(f,"drawn-pending-created",p.requestFrame,pairWorld);
    }

    /** An owned aim retry invalidates its previous outcome, without losing this draw's matrix. */
    static void aimStarting(VpLocalCone.FrameMeta f, Object ticket) {
        if (f==null) return;
        Sample prevSample=Core.debug ? f.geometrySample : null;
        f.geometrySample=null;
        Pending p=f.geometry;
        if (p!=null && p.ticket==ticket) { p.aimed=false; p.copied=false; }
        if (!Core.debug) { clearStage(f); return; }
        if (p!=null && p.ticket==ticket) {
            stage(f,"aim-starting-reset-pending",p.requestFrame,pairWorldOf(f));
        } else if (p==null && prevSample!=null) {
            stage(f,prevSample.owner==f && prevSample.ticket==ticket
                    ? "cleared-aim-starting-after-sample"
                    : "cleared-aim-starting-foreign-sample",prevSample.requestFrame,pairWorldOf(f));
        }
    }

    static void aimed(VpLocalCone.FrameMeta f, Object ticket, Object context, Object lights, Object shadow, Object map,
                      float[] carried, float[] lens, float[] dir) {
        Pending p=f==null ? null : f.geometry;
        if (p==null || p.ticket!=ticket || p.mainContext!=context || p.mainLights!=lights
                || shadow==null || map==null || !three(carried) || !three(lens) || !three(dir)) return;
        p.shadow=shadow; p.map=map; p.carriedArray=carried; p.lensArray=lens; p.dirArray=dir;
        System.arraycopy(carried,0,p.values,22,3);
        System.arraycopy(lens,0,p.values,25,3);
        System.arraycopy(dir,0,p.values,28,3);
        p.aimed=true;
    }

    static void copied(VpLocalCone.FrameMeta f, Object ticket, Object main, Object scope, Object mainLights, Object scopeLights,
                       float[] mainArray, float[] scopeArray) {
        Pending p=f==null ? null : f.geometry;
        if (p==null || !p.aimed || p.ticket!=ticket || main!=p.mainContext || scope==null || scope==main
                || mainLights!=p.mainLights || scopeLights==null || scopeLights==mainLights || mainArray!=p.carriedArray
                || scopeArray==mainArray || !three(scopeArray) || !at(mainArray,p.values,22) || !at(scopeArray,p.values,22)) return;
        p.scopeContext=scope; p.scopeLights=scopeLights; p.scopeArray=scopeArray;
        System.arraycopy(scopeArray,0,p.values,31,3);
        p.copied=true;
    }

    /** Called with the same boolean already returned by the real scope consumer. Never queries nativeApplied. */
    static boolean consumed(VpLocalCone.FrameMeta f, Object ticket, boolean nativeApplied) {
        if (f==null) return false;
        if (!Core.debug) clearStage(f);
        if (!nativeApplied) {
            Sample prevSample=Core.debug ? f.geometrySample : null;
            f.geometrySample=null;
            if (Core.debug && f.geometry==null && prevSample!=null) {
                stage(f,"cleared-consumed-native-not-applied",prevSample.requestFrame,pairWorldOf(f));
            }
            return false;
        }
        Pending p=f.geometry;
        if (p==null) return f.geometrySample!=null && f.geometrySample.owner==f && f.geometrySample.ticket==ticket;
        if (p.owner!=f || p.ticket!=ticket || !p.aimed || !p.copied
                || !at(p.carriedArray,p.values,22) || !at(p.lensArray,p.values,25)
                || !at(p.dirArray,p.values,28) || !at(p.scopeArray,p.values,31)) {
            f.geometrySample=null;
            return false;
        }
        f.geometrySample=new Sample(p);
        f.geometry=null;
        if (Core.debug) stage(f,"consumed-sample-created",p.requestFrame,pairWorldOf(f));
        return true;
    }

    /** A scope rejection recovers only with this exact completed owner and a live Request. */
    static boolean currentSample(VpLocalCone.FrameMeta f, Object ticket, Object context, Object lamp) {
        Sample s=f==null ? null : f.geometrySample;
        if (s==null || s.owner!=f || s.ticket!=ticket || s.mainContext!=context || s.lamp!=lamp
                || !(f.pair instanceof SightDrawFrame.Pair pair) || !(f.actor instanceof IsoPlayer actor)) return false;
        return s.request!=null && FpPose.requests.get(actor)==s.request && s.request.item==f.item
                && s.request.source==s.requestSource && s.requestSource!=null && Double.isFinite(s.ads)
                && FpPose.freshFrame(s.requestFrame,pair.worldFrame) && FpPose.freshFrame(s.requestFrame,s.request.stampFrame);
    }

    private static boolean three(float[] a) {
        return a!=null && a.length>=3 && Float.isFinite(a[0]) && Float.isFinite(a[1]) && Float.isFinite(a[2]);
    }
    private static boolean at(float[] a, float[] values, int offset) {
        return three(a) && a[0]==values[offset] && a[1]==values[offset+1] && a[2]==values[offset+2];
    }

    /** Pure detached read; nil means missing, stale, incomplete or unsupported evidence. */
    public static KahluaTable snapshot(IsoPlayer actor, HandWeapon item, WeaponPart lamp) {
        if (!Core.debug || actor==null || item==null || lamp==null) return null;
        try { return VpFlashAim.geometrySnapshot(actor,item,lamp); }
        catch (Throwable unavailable) { return null; }
    }

    /** Accepted-draw phase data only. A low/exit read does not assert a scope copy or native light application. */
    public static KahluaTable phaseSnapshot(IsoPlayer actor, HandWeapon item, WeaponPart lamp) {
        if (!Core.debug || actor==null || item==null || lamp==null) return null;
        try { return VpFlashAim.geometryPhaseSnapshot(actor,item,lamp); }
        catch (Throwable unavailable) { return null; }
    }

    /** Debug-only detached observation of one full-snapshot evaluation; sample is the original nullable table. */
    public static KahluaTable snapshotDiagnostic(IsoPlayer actor, HandWeapon item, WeaponPart lamp) {
        if (!Core.debug) return null;
        if (actor==null) return diagnosticTable(null,"unsupported-guard","null-actor",0,Long.MIN_VALUE,Long.MIN_VALUE,null);
        if (item==null) return diagnosticTable(null,"unsupported-guard","null-item",0,Long.MIN_VALUE,Long.MIN_VALUE,null);
        if (lamp==null) return diagnosticTable(null,"unsupported-guard","null-lamp",0,Long.MIN_VALUE,Long.MIN_VALUE,null);
        try { return VpFlashAim.geometrySnapshotDiagnostic(actor,item,lamp); }
        catch (Throwable unavailable) {
            return diagnosticTable(null,"thrown-getter",unavailable.getClass().getName(),0,Long.MIN_VALUE,Long.MIN_VALUE,null);
        }
    }

    static String pendingObservation(Pending p, VpLocalCone.FrameMeta owner, Object ticket, Object mainContext) {
        if (p==null) return "absent";
        if (p.owner!=owner || p.ticket!=ticket || p.mainContext!=mainContext) return "foreign-owner-or-context";
        if (p.aimed && p.copied) return "copied-unconsumed";
        if (p.aimed) return "aimed-uncopied";
        if (p.copied) return "unaimed-copied";
        return "drawn-unaimed";
    }

    static String absentStageSuffix(VpLocalCone.FrameMeta f) {
        if (!Core.debug || f==null || f.geometry!=null || f.geometrySample!=null) return null;
        String st=f.geometryStage;
        if (st==null || st.isEmpty()) st="unrecorded-absent-stage";
        long req=f.geometryRequestFrame, world=f.geometryPairWorldFrame;
        if (req!=Long.MIN_VALUE && world!=Long.MIN_VALUE) return st+"/reqStamp"+req+"-pairWorld"+world;
        if (req!=Long.MIN_VALUE) return st+"/reqStamp"+req;
        if (world!=Long.MIN_VALUE) return st+"/pairWorld"+world;
        return st;
    }

    static String withAbsentStage(String baseDetail, String category, VpLocalCone.FrameMeta f) {
        if (baseDetail==null || !("missing-pending-or-sample".equals(category) || "rejection-barrier".equals(category))) {
            return baseDetail;
        }
        String suffix=absentStageSuffix(f);
        return suffix==null ? baseDetail : baseDetail+"/"+suffix;
    }

    static KahluaTable diagnosticTable(KahluaTable sample, String category, String detail, int matchingSlots,
                                       long candidateNativeFrame, long barrierNativeFrame, String pendingState) {
        return diagnosticTable(sample,category,detail,matchingSlots,candidateNativeFrame,barrierNativeFrame,pendingState,null);
    }

    static KahluaTable diagnosticTable(KahluaTable sample, String category, String detail, int matchingSlots,
                                       long candidateNativeFrame, long barrierNativeFrame, String pendingState,
                                       VpLocalCone.FrameMeta candidateMeta) {
        se.krka.kahlua.vm.Platform platform = LuaManager.platform != null
                ? LuaManager.platform : se.krka.kahlua.j2se.J2SEPlatform.getInstance();
        String fullDetail = sample==null ? withAbsentStage(detail,category,candidateMeta) : detail;
        KahluaTable out = platform.newTable();
        out.rawset("schema","w15-lamp-read-diagnostic-1");
        out.rawset("snapshotAtomic",Boolean.FALSE);
        out.rawset("observationOnly",Boolean.TRUE);
        out.rawset("accepted",sample!=null ? Boolean.TRUE : Boolean.FALSE);
        out.rawset("category",category);
        out.rawset("detail",fullDetail);
        out.rawset("reason",category+":"+fullDetail);
        out.rawset("matchingSlots",(double)matchingSlots);
        if (candidateNativeFrame!=Long.MIN_VALUE) out.rawset("candidateNativeFrame",(double)candidateNativeFrame);
        if (barrierNativeFrame!=Long.MIN_VALUE) out.rawset("barrierNativeFrame",(double)barrierNativeFrame);
        if (pendingState!=null) out.rawset("pendingState",pendingState);
        if (sample==null && candidateMeta!=null && candidateMeta.geometry==null && candidateMeta.geometrySample==null) {
            String st=candidateMeta.geometryStage!=null ? candidateMeta.geometryStage : "unrecorded-absent-stage";
            out.rawset("lifecycleStage",st);
            if (candidateMeta.geometryRequestFrame!=Long.MIN_VALUE) {
                out.rawset("requestStampFrame",(double)candidateMeta.geometryRequestFrame);
            }
            if (candidateMeta.geometryPairWorldFrame!=Long.MIN_VALUE) {
                out.rawset("pairWorldFrame",(double)candidateMeta.geometryPairWorldFrame);
            }
        }
        if (sample!=null) out.rawset("sample",sample);
        return out;
    }

    static KahluaTable phaseTable(VpLocalCone.FrameMeta f, Object ticket, Object context) {
        if (f==null || !(f.pair instanceof SightDrawFrame.Pair pair) || !(f.actor instanceof IsoPlayer actor)) return null;
        Pending p=f.geometry; Sample s=f.geometrySample;
        FpPose.Request request; KahluaTable source; long stamp,frame; double ads; Object lamp;
        if (p!=null && p.owner==f && p.ticket==ticket && p.mainContext==context) {
            request=p.request; source=p.requestSource; stamp=p.requestStamp; frame=p.requestFrame; ads=p.ads; lamp=p.lamp;
        } else if (s!=null && s.owner==f && s.ticket==ticket && s.mainContext==context) {
            request=s.request; source=s.requestSource; stamp=s.requestStamp; frame=s.requestFrame; ads=s.ads; lamp=s.lamp;
        } else return null;
        if (request==null || FpPose.requests.get(actor)!=request || request.item!=f.item || request.source!=source
                || source==null || !Double.isFinite(ads) || !FpPose.freshFrame(frame,pair.worldFrame)
                || !FpPose.freshFrame(frame,request.stampFrame)) return null;
        KahluaTable out=LuaManager.platform.newTable();
        out.rawset("schema","w15-lamp-phase-1"); out.rawset("status","captured"); out.rawset("geometryProof",Boolean.FALSE);
        out.rawset("pair",f.pair); out.rawset("frame",f.frame); out.rawset("scene",f.scene);
        out.rawset("actor",f.actor); out.rawset("item",f.item); out.rawset("lamp",lamp); out.rawset("model",f.model);
        out.rawset("mainContext",context); out.rawset("ticket",ticket); out.rawset("request",request); out.rawset("requestSource",source);
        out.rawset("nativeFrame",(double)f.number); out.rawset("worldFrame",(double)pair.worldFrame);
        out.rawset("requestStamp",(double)stamp); out.rawset("requestFrame",(double)frame); out.rawset("ads",ads);
        out.rawset("x",pair.x); out.rawset("y",pair.y); out.rawset("z",pair.z); out.rawset("angle",pair.angle);
        return out;
    }

    static KahluaTable table(Sample s) {
        if (s==null || !(s.owner.pair instanceof SightDrawFrame.Pair pair) || !(s.owner.actor instanceof IsoPlayer actor)) return null;
        VpLocalCone.FrameMeta f=s.owner;
        if (s.request==null || FpPose.requests.get(actor)!=s.request || s.request.item!=f.item || s.request.source!=s.requestSource
                || s.requestSource==null || !Double.isFinite(s.ads) || !FpPose.freshFrame(s.requestFrame,pair.worldFrame)
                || !FpPose.freshFrame(s.requestFrame,s.request.stampFrame)) return null;
        KahluaTable out=LuaManager.platform.newTable(), numbers=LuaManager.platform.newTable();
        out.rawset("schema","w15-lamp-geometry-1"); out.rawset("status","complete");
        out.rawset("pair",f.pair); out.rawset("frame",f.frame); out.rawset("scene",f.scene);
        out.rawset("actor",f.actor); out.rawset("item",f.item); out.rawset("lamp",s.lamp); out.rawset("model",f.model);
        out.rawset("mainContext",s.mainContext); out.rawset("scopeContext",s.scopeContext); out.rawset("ticket",s.ticket);
        out.rawset("request",s.request); out.rawset("requestSource",s.requestSource);
        out.rawset("nativeFrame",(double)f.number); out.rawset("worldFrame",(double)pair.worldFrame);
        out.rawset("requestStamp",(double)s.requestStamp); out.rawset("requestFrame",(double)s.requestFrame); out.rawset("ads",s.ads);
        out.rawset("x",pair.x); out.rawset("y",pair.y); out.rawset("z",pair.z); out.rawset("angle",pair.angle);
        out.rawset("nativeApplied",Boolean.TRUE); out.rawset("copyProven",Boolean.TRUE);
        for (int i=0;i<34;i++) numbers.rawset((double)i+1,(double)s.values[i]);
        out.rawset("values",numbers);
        return out;
    }
}
