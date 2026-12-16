package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.*;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.*;
import org.joml.*;
import org.lwjgl.opengl.GL;
import org.lwjgl.opengl.GL11;
import org.lwjgl.opengl.GL30;
import zombie.core.textures.Texture;
import me.zed_0xff.zombie_buddy.Patch;

/** Optional metadata for the colour geometry already drawn by SightGlass. Never draws or suppresses colour. */
public final class ReticleFramegen {
    static final String JAR_SHA256 = "d1c95a9af369aba499fe3d7fe721275bc928c944bd8288ed2da58af3ea801e32";
    static final String SIGNATURE_SHA256 = "bd033c6a002ff62f11683f1096d6524ca10c4a358c9d4559484aebf14dfc5350";
    static final String[][] MEMBERS = {
        {"viewpoint.render.FrameGenPass", "capture", "(Lviewpoint/render/FrameContext;)V", ""},
        {"viewpoint.upscale.FrameGeneration", "generate", "(Lviewpoint/upscale/UpscaleFrame;Z)V", ""},
        {"viewpoint.upscale.FrameGeneration", "depth", "()I", ""},
        {"viewpoint.upscale.FrameGeneration", "motion", "()I", ""},
        {"viewpoint.render.FrameContext", "index", "J", ""},
        {"viewpoint.render.FrameContext", "scene", "Lviewpoint/render/SceneData;", ""},
        {"viewpoint.render.FrameContext", "plainViewProjection", "Lorg/joml/Matrix4f;", ""},
        {"viewpoint.render.FrameContext", "previousValid", "Z", ""},
        {"viewpoint.render.FrameContext", "width", "I", ""},
        {"viewpoint.render.FrameContext", "height", "I", ""},
        {"viewpoint.render.FrameContext", "outputDrawFbo", "I", ""},
        {"viewpoint.render.FrameGenPass", "drawn", "Z", ""},
        {"viewpoint.render.FrameGenPass", "described", "Lviewpoint/upscale/UpscaleFrame;", ""},
        {"viewpoint.render.FrameGenPass", "generation", "Lviewpoint/upscale/FrameGeneration;", ""},
        {"viewpoint.render.FrameGenPass", "inputsFbo", "I", ""},
        {"viewpoint.upscale.FrameGeneration", "screenWidth", "I", ""},
        {"viewpoint.upscale.FrameGeneration", "screenHeight", "I", ""},
        {"viewpoint.upscale.FrameGeneration", "frameWidth", "I", ""},
        {"viewpoint.upscale.FrameGeneration", "frameHeight", "I", ""},
        {"viewpoint.upscale.UpscaleFrame", "matrices", "[F", ""},
        {"viewpoint.upscale.UpscaleFrame", "camera", "[F", ""},
        {"viewpoint.upscale.UpscaleFrame", "reset", "Z", ""},
        {"viewpoint.upscale.UpscaleFrame", "motionScaleX", "F", ""},
        {"viewpoint.upscale.UpscaleFrame", "motionScaleY", "F", ""},
        {"viewpoint.render.SceneData", "projection", "Lorg/joml/Matrix4f;", ""},
    };
    private static boolean checked, supported, failed;
    private static Scope active;
    private static Binding binding;
    private static Frame candidate, previous;
    public static volatile long recorded, written, skipped;
    public static volatile String status = "not-checked";
    private ReticleFramegen() { }

    static Object get(Object object, String name) throws ReflectiveOperationException {
        for (Class<?> type = object.getClass(); type != null; type = type.getSuperclass()) try {
            Field field = type.getDeclaredField(name); field.setAccessible(true); return field.get(object);
        } catch (NoSuchFieldException absent) { }
        throw new NoSuchFieldException(object.getClass().getName() + "." + name);
    }

    private static String digest(Path path) throws Exception {
        MessageDigest hash = MessageDigest.getInstance("SHA-256");
        try (java.io.InputStream input = Files.newInputStream(path)) {
            byte[] block = new byte[65536]; int read;
            while ((read = input.read(block)) >= 0) hash.update(block, 0, read);
        }
        return HexFormat.of().formatHex(hash.digest());
    }

    private static boolean available() {
        if (!ModLua.present() || failed || GLCompat.metalPath()) {
            binding=null;candidate=null;previous=null;
            return false;
        }
        if (!checked) {
            checked = true;
            try {
                ClassLoader loader = ReticleFramegen.class.getClassLoader();
                Class<?> owner = Class.forName("viewpoint.upscale.FrameGeneration", false, loader);
                Class<?> description = Class.forName("viewpoint.upscale.UpscaleFrame", false, loader);
                Method target = owner.getDeclaredMethod("generate", description, boolean.class);
                int access = target.getModifiers();
                if (target.getReturnType() != void.class || Modifier.isAbstract(access) || Modifier.isStatic(access)
                        || Modifier.isNative(access)) throw new NoSuchMethodException("concrete FrameGeneration.generate");
                Path jar = Path.of(owner.getProtectionDomain().getCodeSource().getLocation().toURI());
                if (!Files.isRegularFile(jar) || !digest(jar).equals(JAR_SHA256)
                        || !digest(jar.resolveSibling(jar.getFileName() + ".zbs")).equals(SIGNATURE_SHA256))
                    throw new IllegalStateException("unsupported original Viewpoint pin");
                supported = true; status = "stock-rc4";
            } catch (Exception | LinkageError unavailable) { status = "unsupported:" + unavailable; }
        }
        return supported;
    }

    static final class LayerData {
        final ReticleProfile profile;
        final ReticleProfile.Layer layer;
        final Object topology;
        final float[] vertices, boundary, depthSlope;
        final ReticleGeometry.Aperture aperture;
        final float illumination, lensDepth;
        final int texture, sceneDepth;
        final int textureObject, textureDataObject;
        final String textureName;
        final int[] textureSizes;
        final float[] textureRect;
        volatile Map<String,Object> colourWitness, metadataWitness;
        LayerData(ReticleProfile profile, ReticleProfile.Layer layer, Object topology, float[] vertices, int count, Texture texture,
                  ReticleGeometry.Aperture aperture, float illumination, float[] boundary, int sceneDepth,
                  float lensDepth, float[] depthSlope) {
            if (topology == null) throw new IllegalArgumentException("Missing actual unit-stream identity");
            this.profile = profile; this.layer = layer; this.topology=topology;this.vertices = ReticleFramegenMath.stream(vertices, count);
            this.aperture = aperture; this.illumination = illumination; this.sceneDepth = sceneDepth; this.lensDepth = lensDepth;
            this.boundary = boundary == null ? null : boundary.clone(); this.depthSlope = depthSlope == null ? null : depthSlope.clone();
            this.texture = texture == null ? 0 : texture.getID();
            this.textureObject = texture == null ? 0 : System.identityHashCode(texture);
            this.textureDataObject = texture == null ? 0 : System.identityHashCode(texture.getTextureId());
            this.textureName = texture == null ? null : texture.getName();
            this.textureSizes = texture == null ? null : new int[] {texture.getWidth(),texture.getHeight(),texture.getWidthHW(),texture.getHeightHW()};
            textureRect = texture == null ? new float[] {0,0,1,1}
                    : new float[] {texture.getXStart(),texture.getYStart(),texture.getXEnd(),texture.getYEnd()};
            ReticleFramegenMath.finite(illumination, lensDepth); ReticleFramegenMath.finite(textureRect);
            if (this.boundary != null) ReticleFramegenMath.finite(this.boundary);
            if (this.depthSlope != null) ReticleFramegenMath.finite(this.depthSlope);
        }
        boolean corresponds(LayerData old) {
            return old != null && layer==old.layer && topology==old.topology && texture==old.texture
                    && vertices.length==old.vertices.length && Arrays.equals(textureRect,old.textureRect);
        }
    }

    static final class Frame {
        final Object context, scene, player, weapon, profile;
        final long index;
        final int width, height;
        final ReticleFramegenMath.Plane plane;
        final float[] projection;
        final IdentityHashMap<ReticleProfile.Layer,LayerData> layers = new IdentityHashMap<>();
        boolean valid = true;
        Object generation;
        Frame(Object context, Object scene, long index, Object player, Object weapon, Object profile,
              int width, int height, ReticleFramegenMath.Plane plane, float[] projection) {
            this.context=context;this.scene=scene;this.index=index;this.player=player;this.weapon=weapon;this.profile=profile;
            this.width=width;this.height=height;this.plane=plane;this.projection=projection.clone();
        }
        ReticleFramegenMath.Stamp stamp() {
            return new ReticleFramegenMath.Stamp(context,scene,index,generation,player,weapon,profile,width,height);
        }
    }

    /** A scope belongs only to the already validated main-view SightGlass producer. */
    public static final class Scope implements AutoCloseable {
        final Frame frame;
        final Scope parent;
        final ReticleFramegenAudit.Producer audit;
        final String reason;
        private boolean closed;
        Scope(Frame frame) { this(frame,null,"unsupported"); }
        Scope(Frame frame,ReticleFramegenAudit.Producer audit,String reason) {
            this.frame=frame;this.audit=audit;this.reason=reason;parent=active;active=this;
        }
        @Override public void close() {
            if (closed) return;closed=true;
            active=parent;
            if (frame == null) { audit(null,reason);return; }
            if (!ModLua.present()) { binding=null;candidate=null;previous=null;audit(null,"mod-removed");return; }
            if (candidate != null && candidate.context==frame.context && candidate.index==frame.index) {
                candidate.valid=false;frame.valid=false; // More than one colour producer is ambiguous.
            }
            candidate=frame;
            audit(frame,!frame.valid?"invalid-or-ambiguous-stream":frame.layers.isEmpty()?"no-successful-colour-layer":reason);
        }
        private void audit(Frame frame,String result) {
            try { ReticleFramegenAudit.finish(audit,frame,result); } catch(Throwable ignored) { }
        }
    }

    private static float[] clip(Matrix4f matrix, Vector3f point) {
        Vector4f clip = new Vector4f(point,1).mul(matrix);
        return new float[] {clip.x,clip.y,clip.z,clip.w};
    }

    public static Scope open(ScopePipWeaponSnapshot snapshot, Matrix4f colourProjection, int[] viewport) {
        ReticleFramegenAudit.Producer audit=ReticleFramegenAudit.producer(snapshot,colourProjection,viewport);
        try {
            if (snapshot==null) return new Scope(null,audit,"missing-snapshot");
            if (!available()) return new Scope(null,audit,"unavailable:"+status);
            if (!GL.getCapabilities().OpenGL33) return new Scope(null,audit,"unsupported-gl-context");
            if (viewport==null || viewport.length!=4 || viewport[0]!=0 || viewport[1]!=0 || viewport[2]<=0 || viewport[3]<=0)
                return new Scope(null,audit,"unsupported-output-viewport");
            Object context=ViewpointBridge.frameContext();
            if (context==null || get(context,"scene")!=snapshot.scene) return new Scope(null,audit,"context-scene-mismatch");
            if (GL11.glGetInteger(GL30.GL_DRAW_FRAMEBUFFER_BINDING)!=(int)get(context,"outputDrawFbo")) return new Scope(null,audit,"colour-target-mismatch");
            Matrix4f plain=(Matrix4f)get(context,"plainViewProjection");
            if (!Arrays.equals(plain.get(new float[16]),colourProjection.get(new float[16]))) return new Scope(null,audit,"colour-plain-projection-mismatch");
            // Native Panini projection is optional. Its nonlinear screen map needs a separate depth mapping.
            for (Vector3f point : new Vector3f[] {snapshot.ocular,snapshot.edgeX,snapshot.edgeY}) {
                float[] raw=ScopePipGeometry.projectLens(colourProjection,point);
                float[] screen=raw==null?null:ViewpointPipBridge.screen(raw.clone());
                if(audit!=null) audit.mapping(raw,screen);
                if (screen==null || raw[0]!=screen[0] || raw[1]!=screen[1]) return new Scope(null,audit,"nonlinear-or-missing-screen-map");
            }
            ReticleFramegenMath.Plane plane=ReticleFramegenMath.plane(clip(plain,snapshot.ocular),clip(plain,snapshot.edgeX),
                    clip(plain,snapshot.edgeY),viewport[2],viewport[3]);
            Frame frame=new Frame(context,snapshot.scene,(long)get(context,"index"),snapshot.request.player,
                    snapshot.request.weapon,snapshot.request.reticle,viewport[2],viewport[3],plane,
                    ((Matrix4f)get(snapshot.scene,"projection")).get(new float[16]));
            return new Scope(frame,audit,"eligible-producer");
        } catch (Throwable unsupported) { skipped++;status="producer:"+unsupported;return new Scope(null,audit,"producer-exception:"+unsupported); }
    }

    /** Called after the original successful layer draw. A recorder failure never changes that colour draw. */
    static void record(ReticleProfile profile, ReticleProfile.Layer layer, Object topology, float[] vertices, int count, Texture texture,
                       ReticleGeometry.Aperture aperture, float illumination, float[] boundary, int sceneDepth,
                       float lensDepth, float[] depthSlope) {
        Scope scope=active;
        if (scope==null || scope.frame==null || scope.frame.profile!=profile) return;
        try {
            LayerData data=new LayerData(profile,layer,topology,vertices,count,texture,aperture,illumination,boundary,sceneDepth,lensDepth,depthSlope);
            if (ReticleFramegenAudit.witnessEnabled()) data.colourWitness=ReticleFramegenAudit.layerWitness("colour",data);
            if (scope.frame.layers.putIfAbsent(layer,data)!=null) scope.frame.valid=false;
            recorded++;
        } catch (Throwable unsupported) { scope.frame.valid=false;skipped++;status="stream:"+unsupported; }
    }

    private record Binding(Object pass, Object generation, Object description, Object context, Object scene, long index,
                           boolean previousValid, float[] matrices, float[] camera, int inputWidth, int inputHeight) { }

    public static void captured(Object pass, Object context) {
        if (!available()) return;
        try {
            if (!(boolean)get(pass,"drawn")) { binding=null;candidate=null;previous=null;return; }
            Object description=get(pass,"described"),generation=get(pass,"generation"),scene=get(context,"scene");
            float[] matrices=((float[])get(description,"matrices")).clone(),camera=((float[])get(description,"camera")).clone();
            if (matrices.length!=64 || camera.length!=12) throw new IllegalArgumentException("Unknown native descriptor");
            ReticleFramegenMath.finite(matrices);ReticleFramegenMath.finite(camera);
            binding=new Binding(pass,generation,description,context,scene,(long)get(context,"index"),(boolean)get(context,"previousValid"),
                    matrices,camera,(int)get(context,"width"),(int)get(context,"height"));
        } catch (Exception | LinkageError unsupported) { binding=null;previous=null;skipped++;status="capture:"+unsupported; }
    }

    /** Concrete rc4 method: advice runs before Crossing.handOver transfers the GL textures to Vulkan/SDK. */
    public static void consume(Object generation, Object description, boolean reset) {
        Binding bind=binding;Frame frame=candidate;Frame old=previous;
        String reason="not-eligible";boolean eligible=false,issued=false;
        try {
            if (!available() || bind==null) { reason="unavailable-or-missing-capture-binding";return; }
            if (bind.generation!=generation || bind.description!=description || get(bind.pass,"generation")!=generation
                    || get(bind.pass,"described")!=description || frame==null || !frame.valid || frame.layers.isEmpty()
                    || frame.context!=bind.context || frame.scene!=bind.scene || frame.index!=bind.index
                    || (long)get(bind.context,"index")!=bind.index || get(bind.context,"scene")!=bind.scene
                    || !Arrays.equals(bind.matrices,(float[])get(description,"matrices"))
                    || !Arrays.equals(frame.projection,Arrays.copyOf(bind.matrices,16))
                    || !Arrays.equals(bind.camera,(float[])get(description,"camera"))) { previous=null;skipped++;reason="binding-frame-or-descriptor-mismatch";return; }
            if (frame.width!=(int)get(generation,"screenWidth") || frame.height!=(int)get(generation,"screenHeight")
                    || bind.inputWidth!=(int)get(generation,"frameWidth") || bind.inputHeight!=(int)get(generation,"frameHeight")
                    || (float)get(description,"motionScaleX")!=bind.inputWidth || (float)get(description,"motionScaleY")!=bind.inputHeight) {
                previous=null;skipped++;reason="target-size-or-native-scale-mismatch";return;
            }
            frame.generation=generation;previous=frame;
            if (reset || (boolean)get(description,"reset") || !ReticleFramegenMath.preceding(frame.stamp(),
                    old==null?null:old.stamp(),bind.previousValid)) { skipped++;reason="reset-or-missing-consecutive-history";return; }
            List<ReticleFramegenGL.Draw> draws=new ArrayList<>();
            for (LayerData data:frame.layers.values()) {
                LayerData prior=old.layers.get(data.layer);
                if (!data.corresponds(prior)) continue;
                float[] stream=ReticleFramegenMath.interleave(data.vertices,prior.vertices,frame.width,frame.height);
                draws.add(new ReticleFramegenGL.Draw(data,stream));
            }
            if(draws.isEmpty()) { skipped++;reason="no-corresponding-authored-layer";return; }
            eligible=true;
            if (ReticleFramegenGL.write(bind.pass,generation,description,frame,bind.inputWidth,bind.inputHeight,draws)) {
                written++;status="written";issued=true;reason="write-issued";
            } else { skipped++;reason="native-input-target-unavailable"; }
        } catch (Exception | LinkageError error) {
            previous=null;failed=true;status="disabled:"+error;reason="consumer-exception:"+error;
            System.out.println("[TWZB] reticle temporal metadata unavailable; original colour retained: "+error);
        } finally {
            try { ReticleFramegenAudit.consumer(description,generation,bind==null?null:bind.context,bind==null?null:bind.scene,
                    bind==null?-1:bind.index,frame,old,reason,eligible,issued); } catch(Throwable ignored) { }
        }
    }

    /** Existing QA ROI witness asks only for its actual descriptor object. No time-based or inferred join. */
    public static Map<String,Object> qaFrame(Object description) { return ReticleFramegenAudit.forDescriptor(description); }

    @Patch(className="viewpoint.render.FrameGenPass",methodName="capture",strictMatch=true)
    public static class Capture {
        @Patch.OnExit
        public static void exit(@Patch.This Object pass,@Patch.Argument(0) Object context) { captured(pass,context); }
    }
    @Patch(className="viewpoint.upscale.FrameGeneration",methodName="generate",strictMatch=true)
    public static class Consume {
        @Patch.OnEnter
        public static void enter(@Patch.This Object generation,@Patch.Argument(0) Object description,@Patch.Argument(1) boolean reset) {
            consume(generation,description,reset);
        }
    }
}
