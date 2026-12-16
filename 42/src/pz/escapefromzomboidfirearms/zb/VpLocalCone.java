package pz.escapefromzomboidfirearms.zb;

import java.io.InputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.nio.FloatBuffer;
import java.security.MessageDigest;
import java.util.Arrays;

/** Source candidate only. FrameMeta belongs to the existing canonical Pair, never a second frame store. */
public final class VpLocalCone {
    private static final String BEAM = "viewpoint.render.TorchBeam";
    private static final String HASH = "88b053694667d5c0ddb6d5febaa0017ec89d307c8c744c490205b6ebb84a7427";
    /** ABI plus the exact native ordering used by the proposed canonical-Pair transfer. */
    private static final String[][] PINS = {
        {"viewpoint/render/TorchBeam.class", HASH},
        {"viewpoint/render/TorchBeams.class", "b1dbdec0aa97b9b972cf1ab50ccf952ec4fb6e675b7bd920c24704817b89e705"},
        {"viewpoint/render/TorchBeams$Kind.class", "7c2fc0247990f3047ef41aaa829af304cf7e05a2667c5c85292f7d0e1db27330"},
        {"viewpoint/light/Flashlight.class", "baa774039b893a1d611d68515f975feed752d3e3e517da13ad9465bbe79d86b6"},
        {"viewpoint/render/FlashShadow.class", "bf8fde29f4978b878c2c836a49b3ffa42d0eba94e62666f3f176817a043d8332"},
        {"viewpoint/render/Spots.class", "e19857367495fe0d53c62e82d2f0946d9d1770eeacd8cfd6cefab489535cd5ff"},
        {"viewpoint/render/SpotDraws.class", "bc916d378c15325b10bb698a024e0b43744155252f9c91941329ec59bafe3483"},
        {"viewpoint/render/SpotShadows$MapView.class", "2642241dad616a05755e8464afb610d3269912005220d126517ca511bde61efb"},
        {"viewpoint/FrameFill.class", "505855aefb55bdad5198d7762b215e836fa4e3a465cd7c94dd3190f086a2a1ea"},
        {"viewpoint/models/Characters.class", "bc3b4e00454d024b183dbf5fcf38b4b15071afc11beeae5f041028a509fcf739"},
        {"viewpoint/models/ModelCapture.class", "15ee07b0e5810cfe55ef86ce4f18c62a468a34c2a282979757bbe226e700a537"},
    };
    private static final String[] FIELDS = {
        "intensity", "reach", "hot", "edge", "spill", "soft", "rings", "hole", "seed", "near", "falloff"
    };
    private static final String[] VANILLA = {
        "Base.HandTorch", "Base.Torch", "Base.FlashLight_AngleHead", "Base.FlashLight_AngleHead_Army",
        "Base.PenLight", "Base.GunLight", "Base.Flashlight_Crafted"
    };
    public enum Backend { NONE, OLD0162, RC4 }

    public static final class Api {
        final Class<?> type;
        final Class<?> spotsType;
        final Field beamField;
        final Constructor<?> constructor;
        final Method[] getters;
        final RenderFields render;
        private Api(Class<?> type,Class<?> spotsType,Field beamField,Constructor<?> constructor,Method[] getters,RenderFields render) {
            this.type=type;this.spotsType=spotsType;this.beamField=beamField;this.constructor=constructor;this.getters=getters;this.render=render;
        }
        public boolean ready() { return constructor != null; }
        public Object shadow(Object renderer) {
            if (!ready() || renderer==null || renderer.getClass()!=render.rendererType) return null;
            try { return render.flash.get(renderer); }
            catch (ReflectiveOperationException | RuntimeException unavailable) { return null; }
        }
        public float[] aimValues(Object shadow) {
            if (!ready() || shadow==null || shadow.getClass()!=render.shadowType) return null;
            try {
                Object map=render.map.get(shadow);
                if (map==null || map.getClass()!=render.mapType) return null;
                return new float[]{render.cone.getFloat(map),render.fov.getFloat(map)};
            } catch (ReflectiveOperationException | RuntimeException unavailable) { return null; }
        }
        /** Exact optional public field adapter; no vendor profile or final field is changed. */
        public Slot slot(Object spots) {
            if (!ready() || spots==null || spots.getClass()!=spotsType) return null;
            return new Slot() {
                    public Object identity() { return spots; }
                    public Object get() throws IllegalAccessException { return beamField.get(spots); }
                    public void set(Object value) throws IllegalAccessException { beamField.set(spots,value); }
                };
        }
        public float[] values(Object beam) {
            if (!ready() || beam == null || beam.getClass() != type) return null;
            try {
                float[] out=new float[11];
                for (int i=0;i<11;i++) out[i]=(Float)getters[i].invoke(beam);
                return out;
            } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return null; }
        }
        public int[] bits(Object beam) {
            float[] values=values(beam);
            if (values == null) return null;
            int[] out=new int[11];
            for (int i=0;i<11;i++) out[i]=Float.floatToRawIntBits(values[i]);
            return out;
        }
        public Object copy(Object original, double fullDegrees) {
            float[] values=values(original);
            if (values == null || !Double.isFinite(fullDegrees) || !(fullDegrees>0 && fullDegrees<180)) return original;
            for (float value:values) if (!Float.isFinite(value)) return original;
            float edge=(float)Math.toRadians(fullDegrees*.5);
            if (!(values[2]>=0 && values[2]<edge && edge+.08f<1.3f)) return original;
            Object[] args=new Object[11];
            for (int i=0;i<11;i++) args[i]=values[i];
            args[3]=edge;
            try { return constructor.newInstance(args); }
            catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return original; }
        }
    }

    private static final class RenderFields {
        final Class<?> rendererType,shadowType,mapType;
        final Field flash,map,cone,fov;
        RenderFields(ClassLoader loader) throws ReflectiveOperationException {
            rendererType=Class.forName("viewpoint.render.Spots",false,loader);
            shadowType=Class.forName("viewpoint.render.FlashShadow",false,loader);
            flash=rendererType.getDeclaredField("flash");map=shadowType.getDeclaredField("map");
            mapType=map.getType();
            if (flash.getType()!=shadowType || !mapType.getName().equals("viewpoint.render.SpotShadows$MapView")) throw new NoSuchFieldException("native shadow identity");
            cone=mapType.getDeclaredField("cone");fov=mapType.getDeclaredField("fovY");
            if (cone.getType()!=float.class || fov.getType()!=float.class) throw new NoSuchFieldException("native map angle ABI");
            flash.setAccessible(true);map.setAccessible(true);cone.setAccessible(true);fov.setAccessible(true);
        }
    }
    private static final Api UNAVAILABLE=new Api(null,null,null,null,null,null);
    /** JVM class-capability cache only: no scene/frame keys, clock, recorder or per-frame resource reads. */
    private static final ClassValue<Api> NATIVE_TYPES=new ClassValue<>() {
        @Override protected Api computeValue(Class<?> spotsType) { return detectNativeType(spotsType); }
    };
    public static Api fromNativeSpots(Object spots) {
        return spots==null ? UNAVAILABLE : NATIVE_TYPES.get(spots.getClass());
    }
    /** Tooling compatibility lane; product paths derive identity from actual native objects above. */
    public static Api detect(ClassLoader loader, Backend backend) {
        if (backend != Backend.RC4 || loader == null) return UNAVAILABLE;
        try { return NATIVE_TYPES.get(Class.forName("viewpoint.render.SpotDraws",false,loader)); }
        catch (Exception | LinkageError unavailable) { return UNAVAILABLE; }
    }
    private static Api detectNativeType(Class<?> spotsType) {
        try {
            if (!spotsType.getName().equals("viewpoint.render.SpotDraws")) return UNAVAILABLE;
            Field beamField=spotsType.getField("flashBeam");
            Class<?> type=beamField.getType();
            ClassLoader loader=spotsType.getClassLoader();
            if (loader==null || !type.getName().equals(BEAM) || Class.forName(BEAM,false,loader)!=type) return UNAVAILABLE;
            for (String[] pin:PINS) {
                try (InputStream input=loader.getResourceAsStream(pin[0])) {
                    if (input==null || !java.util.HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(input.readAllBytes())).equals(pin[1]))
                        return UNAVAILABLE;
                }
            }
            try (InputStream input=type.getResourceAsStream("TorchBeam.class")) {
                if (input == null || !java.util.HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(input.readAllBytes())).equals(HASH))
                    return UNAVAILABLE;
            }
            if (!type.isRecord() || type.getRecordComponents().length != 11) return UNAVAILABLE;
            Class<?>[] parameters=new Class<?>[11];
            Arrays.fill(parameters,float.class);
            Method[] getters=new Method[11];
            for (int i=0;i<11;i++) {
                var component=type.getRecordComponents()[i];
                if (!component.getName().equals(FIELDS[i]) || component.getType()!=float.class) return UNAVAILABLE;
                getters[i]=type.getMethod(FIELDS[i]);
                if (getters[i].getReturnType()!=float.class || getters[i].getParameterCount()!=0) return UNAVAILABLE;
            }
            return new Api(type,spotsType,beamField,type.getConstructor(parameters),getters,new RenderFields(loader));
        } catch (Exception | LinkageError unavailable) { return UNAVAILABLE; }
    }

    /** Values are supplied by existing native Frame/Pair identity, not a new counter or timestamp. */
    public record Live(Object pair, Object frame, Object scene, long number, Object actor, Object item, Object model, Object lamp, Object spots) { }
    public interface Slot {
        Object identity();
        Object get() throws ReflectiveOperationException;
        void set(Object value) throws ReflectiveOperationException;
    }
    public static final class FrameMeta {
        public final Object pair,frame,scene,actor,item,model;
        public final long number;
        private volatile Selection selection;
        private volatile Binding binding;
        private Lease top;
        private volatile Applied applied;
        TWLampGeometryQA.Pending geometry;
        volatile TWLampGeometryQA.Sample geometrySample;
        volatile String geometryStage;
        volatile long geometryRequestFrame = Long.MIN_VALUE;
        volatile long geometryPairWorldFrame = Long.MIN_VALUE;
        public FrameMeta(Object pair,Object frame,Object scene,long number,Object actor,Object item,Object model) {
            this.pair=pair;this.frame=frame;this.scene=scene;this.number=number;this.actor=actor;this.item=item;this.model=model;
        }
    }
    public static final class Selection {
        final FrameMeta owner;
        final Object item,lamp,spots,beam;
        final String type;
        private Selection(FrameMeta owner,Object item,Object lamp,Object spots,Object beam,String type) {
            this.owner=owner;this.item=item;this.lamp=lamp;this.spots=spots;this.beam=beam;this.type=type;
        }
    }
    public static final class Binding {
        final FrameMeta owner;
        final Selection selection;
        final Object ticket,context,lights,lamp;
        final double fullDegrees;
        final Api api;
        private Binding(FrameMeta owner,Selection selection,Object ticket,Object context,Object lights,Object lamp,double fullDegrees,Api api) {
            this.owner=owner;this.selection=selection;this.ticket=ticket;this.context=context;this.lights=lights;
            this.lamp=lamp;this.fullDegrees=fullDegrees;this.api=api;
        }
    }
    private static boolean same(FrameMeta f,Live live) {
        return f!=null && live!=null && f.pair!=null && f.frame!=null && f.scene!=null && f.actor!=null && f.item!=null && f.model!=null
            && f.number>=0 && f.pair==live.pair && f.frame==live.frame && f.scene==live.scene && f.number==live.number
            && f.actor==live.actor && f.item==live.item && f.model==live.model;
    }
    public static Selection selected(FrameMeta f) { return f==null ? null : f.selection; }
    public static Binding bound(FrameMeta f) { return f==null ? null : f.binding; }
    public static Lease current(FrameMeta f) { return f==null ? null : f.top; }

    /** Native place EXIT must pass its actual selected-item argument and true/no-throw outcome. No item lookup occurs here. */
    public static Selection placed(FrameMeta f,Live live,Object selected,Object nativeBeam,String nativeType,boolean placed,Throwable thrown,Api api) {
        if (f==null || live==null || f.pair!=live.pair || f.frame!=live.frame || f.scene!=live.scene || f.number!=live.number) return null;
        f.selection=null;f.binding=null;f.applied=null;
        if (!same(f,live) || !placed || thrown!=null || selected==null || selected!=f.item || live.lamp==null
            || live.spots==null || api==null || !api.ready() || api.values(nativeBeam)==null || nativeType==null) return null;
        Selection result=new Selection(f,selected,live.lamp,live.spots,nativeBeam,nativeType);
        f.selection=result;
        return result;
    }

    /** Called only after existing final-carry geometry/ownership checks; a binding is still not consumption. */
    public static Binding bind(FrameMeta f,Selection choice,Live live,Object ticket,Object mainContext,Object lights,
                               boolean ownedEfz,boolean white,double fullDegrees,Api api,Slot slot) {
        if (f==null) return null;
        f.binding=null;f.applied=null;
        try {
            if (!same(f,live) || choice==null || choice!=f.selection || choice.owner!=f || choice.item!=live.item
                || choice.lamp!=live.lamp || live.lamp==null || choice.spots!=live.spots || slot==null || slot.identity()!=choice.spots
                || slot.get()!=choice.beam || ticket==null || mainContext==null || lights==null || !ownedEfz || !white
                || !choice.type.startsWith("EscapeFromZomboidFirearms.")
                || Arrays.asList(VANILLA).contains(choice.type) || api==null || !api.ready() || !Double.isFinite(fullDegrees)) return null;
            if (api.copy(choice.beam,fullDegrees)==choice.beam) return null;
            Binding result=new Binding(f,choice,ticket,mainContext,lights,live.lamp,fullDegrees,api);
            f.binding=result;
            return result;
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return null; }
    }

    public static final class Lease {
        final FrameMeta owner;
        final Lease parent;
        final Binding binding;
        final Slot slot;
        final Object slotIdentity,saved,installed,original;
        final boolean main;
        boolean aimSeen,writeSeen,invalid;
        int[] consumedBits;
        FloatBuffer writerBuffer;
        int writerStart,cosineBits;
        Object nativeProducer;
        private Lease(FrameMeta owner,Lease parent,Binding binding,Slot slot,Object saved,Object installed,Object original,boolean main) {
            this.owner=owner;this.parent=parent;this.binding=binding;this.slot=slot;this.slotIdentity=slot.identity();
            this.saved=saved;this.installed=installed;this.original=original;this.main=main;
        }
        public Object copiedBeam() { return main ? installed : null; }
    }
    private record Applied(Binding binding,Object copy,int[] bits,FloatBuffer buffer,int start,int cosineBits) { }
    private static void invalidate(Lease lease) {
        for (Lease at=lease;at!=null;at=at.parent) at.invalid=true;
    }

    /** Per-call token belongs in @Patch.Local. FrameMeta itself remains attached to the existing Pair/Local. */
    public static Lease enter(FrameMeta f,Binding b,Live live,Object context,Object lights,Slot slot,boolean geometryCandidate) {
        if (f==null || slot==null) return null;
        Lease parent=f.top;
        boolean main=b!=null && b==f.binding && b.context==context;
        if (main) f.applied=null;
        try {
            Object current=slot.get(), installed=null, original=current;
            boolean eligible=main && geometryCandidate && same(f,live) && b.owner==f && b.selection==f.selection
                && b.selection.spots==live.spots && slot.identity()==live.spots && b.lamp==live.lamp && b.lights==lights;
            if (eligible && (current==b.selection.beam || parent!=null && parent.main && parent.binding==b
                    && parent.slotIdentity==slot.identity() && current==parent.installed)) {
                original=b.selection.beam;
                installed=b.api.copy(original,b.fullDegrees);
                if (installed==original) return null;
            } else {
                main=false;
                // A nested foreign pass sharing this SpotDraws must see the original native outcome.
                if (parent!=null && parent.slotIdentity==slot.identity() && current==parent.installed && parent.main) {
                    original=parent.original;
                    installed=original;
                } else return null;
            }
            Lease token=new Lease(f,parent,b,slot,current,installed,original,main);
            f.top=token;
            try { slot.set(installed); }
            catch (ReflectiveOperationException | RuntimeException | LinkageError failure) {
                token.invalid=true;
                try { if (slot.get()==installed) slot.set(current); }
                catch (ReflectiveOperationException | RuntimeException | LinkageError unresolved) { invalidate(parent); }
                f.top=parent;
                return null;
            }
            return token;
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return null; }
    }

    /** Values must come from the actual aim outcome/map, not a later reconstructed getter. */
    public static boolean aimed(Lease token,boolean nativeOn,float actualMapCone,float actualFovY,boolean geometryApplied) {
        if (token==null || !token.main || token.owner.top!=token) return false;
        token.aimSeen=false;token.writeSeen=false;token.consumedBits=null;
        if (token.invalid || !nativeOn || !geometryApplied) return false;
        try {
            float[] values=token.binding.api.values(token.installed);
            if (values==null || token.slot.get()!=token.installed) return false;
            float cone=Math.min(values[3]+.08f,1.3f);
            token.aimSeen=Float.floatToRawIntBits(cone)==Float.floatToRawIntBits(actualMapCone)
                && Float.floatToRawIntBits(2f*cone)==Float.floatToRawIntBits(actualFovY);
            return token.aimSeen;
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return false; }
    }
    /** Pinned FlashShadow.write emits24 floats; cosine(edge) is its16th scalar (offset15). Absolute reads preserve position. */
    public static boolean written(Lease token,Object actualBeam,FloatBuffer output,int start,boolean geometryApplied,Throwable thrown) {
        if (token==null || !token.main || token.owner.top!=token) return false;
        token.writeSeen=false;token.consumedBits=null;token.writerBuffer=null;
        if (thrown!=null || output==null || start<0 || output.limit()<24 || start>output.limit()-24 || output.position()!=start+24) return false;
        float cosine=output.get(start+15);
        boolean used=writeValues(token,actualBeam,cosine,geometryApplied);
        if (used) { token.writerBuffer=output;token.writerStart=start;token.cosineBits=Float.floatToRawIntBits(cosine); }
        return used;
    }
    private static boolean writeValues(Lease token,Object actualBeam,float actualCosine,boolean geometryApplied) {
        if (token==null || !token.main || token.owner.top!=token) return false;
        token.writeSeen=false;token.consumedBits=null;
        if (token.invalid || !token.aimSeen || !geometryApplied) return false;
        try {
            float[] values=token.binding.api.values(actualBeam);
            if (actualBeam!=token.installed || token.slot.get()!=token.installed || values==null) return false;
            token.writeSeen=Float.floatToRawIntBits((float)Math.cos(values[3]))==Float.floatToRawIntBits(actualCosine);
            if (token.writeSeen) token.consumedBits=token.binding.api.bits(actualBeam);
            return token.writeSeen;
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return false; }
    }

    /** Explicit onThrowable=Throwable.class is required in owner advice; foreign replacements are never overwritten. */
    public static boolean exit(Lease token,Throwable thrown) {
        if (token==null) return false;
        FrameMeta f=token.owner;
        if (f.top!=token) { invalidate(token); f.applied=null; return false; }
        boolean publish=false;
        try {
            boolean stillOwned=token.slot.identity()==token.slotIdentity && token.slot.get()==token.installed;
            publish=token.main && !token.invalid && thrown==null && token.aimSeen && token.writeSeen && stillOwned
                && token.binding==f.binding && token.binding.selection==f.selection && token.consumedBits!=null && token.writerBuffer!=null;
            if (stillOwned) token.slot.set(token.saved);
            else invalidate(token.parent);
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unresolved) {
            publish=false;invalidate(token.parent);
        } finally { f.top=token.parent; }
        if (token.main) f.applied=publish ? new Applied(token.binding,token.installed,token.consumedBits.clone(),token.writerBuffer,token.writerStart,token.cosineBits) : null;
        return publish;
    }
    public static int[] applied(FrameMeta f,Binding binding,Object ticket,Object context,boolean geometryAppliedNow) {
        Applied result=f==null ? null : f.applied;
        return result!=null && binding!=null && binding==f.binding && result.binding==binding && binding.ticket==ticket
            && binding.context==context && binding.selection==f.selection && geometryAppliedNow ? result.bits.clone() : null;
    }
}
