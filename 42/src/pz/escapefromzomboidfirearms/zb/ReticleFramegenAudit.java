package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Method;
import java.util.*;
import org.joml.Matrix4f;
import org.joml.Vector3f;
import org.lwjgl.opengl.GL11;
import org.lwjgl.opengl.GL30;

/** QA payload at the existing producer/consumer handoff. One latest exact descriptor, no clock, thread or output. */
final class ReticleFramegenAudit {
    private static Producer lastProducer;
    private static Object lastDescriptor;
    private static Map<String,Object> lastConsumer;
    private static Object prewriteDescriptor;
    private static Map<String,Object> lastPrewrite;
    private static Method layerHook, prewriteHook;
    static volatile long witnessCalls;
    private ReticleFramegenAudit() { }
    static boolean enabled() { return Boolean.getBoolean("tw.framegen.roi.qa"); }
    static boolean witnessEnabled() { return enabled() && Boolean.getBoolean("tw.framegen.roi.reticleWitness"); }
    private static int id(Object value) { return value==null?0:System.identityHashCode(value); }
    private static float[] vector(Vector3f value) { return value==null?null:new float[]{value.x,value.y,value.z}; }
    private static float[] matrix(Matrix4f value) { return value==null?null:value.get(new float[16]); }

    private static synchronized void hooks() throws ReflectiveOperationException {
        if (layerHook!=null && prewriteHook!=null) return;
        Class<?> reader=Class.forName("twqa.framegen.FramegenGlRead",false,ReticleFramegenAudit.class.getClassLoader());
        layerHook=reader.getMethod("captureReticleLayerWitness",String.class,Map.class);
        prewriteHook=reader.getMethod("captureReticlePrewriteWitness",int.class,int.class,int.class,int.class,int.class,int.class,int.class,int[].class);
    }

    static Map<String,Object> layerWitness(String passKind,ReticleFramegen.LayerData data) {
        if (!witnessEnabled()) return null;
        witnessCalls++;
        try {
            hooks();
            ReticleProfile.Layer layer=data.layer;
            ReticleProfile.V4 color=ReticleGeometry.color(layer,data.illumination);
            Map<String,Object> declared=new LinkedHashMap<>();
            declared.put("profileObject",id(data.profile));
            declared.put("profileId",data.profile.modeId());
            declared.put("profileKind",data.profile.kind());
            declared.put("declaredEmissive","collimator".equals(data.profile.kind()));
            declared.put("layerObject",id(layer));
            declared.put("layerTexturePath",layer.texture());
            declared.put("topologyObject",id(data.topology));
            declared.put("textureObject",data.textureObject);
            declared.put("textureDataObject",data.textureDataObject);
            declared.put("textureName",data.textureName);
            declared.put("declaredGlTexture",data.texture);
            declared.put("declaredSceneDepthTexture",data.sceneDepth);
            declared.put("declaredTextureRect4",data.textureRect.clone());
            declared.put("declaredTextureSizes4",data.textureSizes==null?null:data.textureSizes.clone());
            declared.put("declaredMarkColor4",new float[]{color.x(),color.y(),color.z(),color.w()});
            declared.put("declaredMarkLightness",layer.opticTexture()?Math.max(0f,layer.material().lightness())*data.illumination:0f);
            declared.put("declaredMarkKind",layer.mesh()!=null?0f:"alpha".equals(layer.channels())?1f:2f);
            declared.put("declaredUvTransform4",new float[]{
                layer.projection()==null?layer.uvScale().x():1f,
                layer.projection()==null?layer.uvScale().y():1f,
                layer.projection()==null?layer.uvOffset().x():0f,
                layer.projection()==null?layer.uvOffset().y():0f});
            declared.put("declaredWrapMode2",new float[]{layer.wrapU(),layer.wrapV()});
            declared.put("declaredDepthOn",data.sceneDepth!=0?1f:0f);
            declared.put("declaredLensDepth",data.lensDepth);
            declared.put("declaredLensDepthSlope2",data.depthSlope==null?new float[]{0f,0f}:new float[]{data.depthSlope[0],data.depthSlope.length>1?data.depthSlope[1]:0f});
            @SuppressWarnings("unchecked")
            Map<String,Object> result=(Map<String,Object>)layerHook.invoke(null,passKind,Collections.unmodifiableMap(declared));
            return result;
        } catch (Throwable failure) {
            Throwable cause=failure instanceof java.lang.reflect.InvocationTargetException ite && ite.getCause()!=null?ite.getCause():failure;
            return Map.of("passKind",passKind,"witnessStatus","ERROR","witnessError",cause.toString());
        }
    }

    static void capturePrewrite(Object descriptor,int inputsFbo,int depth,int motion,int outputWidth,int outputHeight,int inputWidth,int inputHeight,int[] sceneDepths) {
        if (!witnessEnabled()) return;
        witnessCalls++;
        try {
            hooks();
            @SuppressWarnings("unchecked")
            Map<String,Object> result=(Map<String,Object>)prewriteHook.invoke(null,inputsFbo,depth,motion,outputWidth,outputHeight,inputWidth,inputHeight,sceneDepths);
            prewriteDescriptor=descriptor;
            lastPrewrite=result;
        } catch (Throwable failure) {
            Throwable cause=failure instanceof java.lang.reflect.InvocationTargetException ite && ite.getCause()!=null?ite.getCause():failure;
            prewriteDescriptor=descriptor;
            lastPrewrite=Map.of("witnessStatus","ERROR","witnessError",cause.toString());
        }
    }

    static final class Producer {
        Object context,scene;
        long index=-1;
        final Map<String,Object> data=new LinkedHashMap<>();
        final List<Object> mapping=new ArrayList<>();
        Producer(ScopePipWeaponSnapshot snapshot,Matrix4f colour,int[] viewport) {
            data.put("colourProjection16",matrix(colour));data.put("sourceViewport",viewport==null?null:viewport.clone());
            if(snapshot==null){data.put("snapshotPresent",false);return;}
            data.put("snapshotPresent",true);data.put("coreSnapshotNumber",snapshot.number);scene=snapshot.scene;
            data.put("sceneObject",id(scene));data.put("playerObject",id(snapshot.request.player));data.put("weaponObject",id(snapshot.request.weapon));
            data.put("profileObject",id(snapshot.request.reticle));data.put("selectionKey",snapshot.request.key);
            data.put("correctedOcular3",vector(snapshot.ocular));data.put("correctedEdgeX3",vector(snapshot.edgeX));data.put("correctedEdgeY3",vector(snapshot.edgeY));
            data.put("correctedForward3",vector(snapshot.forward));data.put("correctedUp3",vector(snapshot.up));
            try {
                context=ViewpointBridge.frameContext();data.put("contextObject",id(context));
                if(context!=null){index=(long)ReticleFramegen.get(context,"index");data.put("nativeIndex",index);
                    data.put("nativeSceneObject",id(ReticleFramegen.get(context,"scene")));
                    data.put("nativePlainProjection16",matrix((Matrix4f)ReticleFramegen.get(context,"plainViewProjection")));
                    data.put("expectedOutputFramebuffer",ReticleFramegen.get(context,"outputDrawFbo"));
                    data.put("nativePreviousValid",ReticleFramegen.get(context,"previousValid"));}
                data.put("nativePanini",ReticleFramegen.get(scene,"panini"));
                data.put("nativeProjection16",matrix((Matrix4f)ReticleFramegen.get(scene,"projection")));
            }catch(Throwable missing){data.put("nativeDataUnavailable",missing.toString());}
            try {int[] actual=new int[4];GL11.glGetIntegerv(GL11.GL_VIEWPORT,actual);data.put("actualViewport",actual);
                data.put("actualDrawFramebuffer",GL11.glGetInteger(GL30.GL_DRAW_FRAMEBUFFER_BINDING));}
            catch(Throwable missing){data.put("glDataUnavailable",missing.toString());}
        }
        void mapping(float[] original,float[] screen) {
            mapping.add(Map.of("original",original==null?List.of():original.clone(),"screen",screen==null?List.of():screen.clone()));
        }
    }
    static Producer producer(ScopePipWeaponSnapshot snapshot,Matrix4f colour,int[] viewport) {
        if(!enabled()) return null;
        try{return new Producer(snapshot,colour,viewport);}catch(Throwable ignored){return null;}
    }
    static void finish(Producer producer,ReticleFramegen.Frame frame,String reason) {
        if(producer==null) return;
        producer.data.put("eligible",frame!=null&&frame.valid&&!frame.layers.isEmpty());producer.data.put("reason",reason);
        producer.data.put("screenMapping",List.copyOf(producer.mapping));
        if(frame!=null){producer.data.put("layerCount",frame.layers.size());producer.data.put("frameValid",frame.valid);
            producer.data.put("measuredDepthPlane",new float[]{frame.plane.x(),frame.plane.y(),frame.plane.depth(),frame.plane.dx(),frame.plane.dy()});
            List<Object> layers=new ArrayList<>();for(ReticleFramegen.LayerData layer:frame.layers.values())
                layers.add(Map.of("layerObject",id(layer.layer),"topologyObject",id(layer.topology),"vertexFloats",layer.vertices.length,"texture",layer.texture));
            producer.data.put("layers",layers);}
        lastProducer=producer;
    }
    static void consumer(Object descriptor,Object generation,Object context,Object scene,long index,ReticleFramegen.Frame current,ReticleFramegen.Frame previous,
                         String reason,boolean eligible,boolean writeIssued) {
        if(!enabled()) return;
        Map<String,Object> out=new LinkedHashMap<>();out.put("status","MATCHED_CONSUMER_HANDOFF");
        out.put("descriptorObject",id(descriptor));out.put("generationObject",id(generation));out.put("contextObject",id(context));out.put("sceneObject",id(scene));
        out.put("nativeIndex",index);out.put("consumerReason",reason);out.put("consumerEligible",eligible);out.put("writeIssued",writeIssued);
        out.put("previousNativeIndex",previous==null?null:previous.index);
        Producer source=lastProducer;boolean matched=source!=null&&source.context==context&&source.scene==scene&&source.index==index;
        out.put("producerMatched",matched);
        out.put("producer",matched?Collections.unmodifiableMap(new LinkedHashMap<>(source.data)):Map.of("eligible",false,"reason","missing-or-other-frame-producer"));
        List<Object> geometry=new ArrayList<>();
        if(matched&&current!=null)for(ReticleFramegen.LayerData layer:current.layers.values()) {
            ReticleFramegen.LayerData old=previous==null?null:previous.layers.get(layer.layer);
            Map<String,Object> values=new LinkedHashMap<>();values.put("layerObject",id(layer.layer));values.put("topologyObject",id(layer.topology));
            values.put("currentColourStream9",layer.vertices);values.put("previousColourStream9",layer.corresponds(old)?old.vertices:null);
            values.put("sourceAperture",layer.aperture);values.put("glassBoundary",layer.boundary);values.put("sourceSceneDepthTexture",layer.sceneDepth);
            values.put("sourceLensDepth",layer.lensDepth);values.put("sourceLensDepthSlope",layer.depthSlope);geometry.add(values);
        }
        out.put("originalGeometryHistory",geometry);
        if(witnessEnabled()) {
            Map<String,Object> witness=new LinkedHashMap<>();
            witness.put("schemaVersion",1);
            witness.put("currentNativeIndex",index);
            witness.put("previousNativeIndex",previous==null?null:previous.index);
            List<Object> layerWitnesses=new ArrayList<>();
            boolean anyError=false;
            if(matched&&current!=null)for(ReticleFramegen.LayerData layer:current.layers.values()) {
                ReticleFramegen.LayerData old=previous==null?null:previous.layers.get(layer.layer);
                Map<String,Object> row=new LinkedHashMap<>();
                row.put("profileObject",id(layer.profile));
                row.put("layerObject",id(layer.layer));
                row.put("topologyObject",id(layer.topology));
                row.put("correspondsToPrevious",layer.corresponds(old));
                row.put("currentColour",layer.colourWitness);
                row.put("currentMetadata",writeIssued?layer.metadataWitness:null);
                row.put("previousColour",old==null?null:old.colourWitness);
                row.put("previousMetadata",old==null?null:old.metadataWitness);
                for(Object sub:new Object[]{layer.colourWitness,writeIssued?layer.metadataWitness:null,old==null?null:old.colourWitness,old==null?null:old.metadataWitness})
                    if(sub instanceof Map<?,?> m && "ERROR".equals(m.get("witnessStatus"))) anyError=true;
                layerWitnesses.add(Collections.unmodifiableMap(row));
            }
            witness.put("layers",List.copyOf(layerWitnesses));
            Map<String,Object> prewrite=writeIssued&&prewriteDescriptor==descriptor?lastPrewrite:null;
            if(prewrite!=null && "ERROR".equals(prewrite.get("witnessStatus"))) anyError=true;
            witness.put("prewrite",prewrite);
            witness.put("witnessStatus",anyError?"ERROR":writeIssued?"CAPTURED":"SKIPPED_NO_WRITE");
            out.put("reticleWitness",Collections.unmodifiableMap(witness));
        }
        lastDescriptor=descriptor;lastConsumer=Collections.unmodifiableMap(out);
    }
    static Map<String,Object> forDescriptor(Object descriptor) {
        if(!enabled()) return Map.of("status","QA_DISABLED");
        return descriptor==lastDescriptor&&lastConsumer!=null?lastConsumer:Map.of("status","NO_MATCHING_CONSUMER_HANDOFF");
    }
}
