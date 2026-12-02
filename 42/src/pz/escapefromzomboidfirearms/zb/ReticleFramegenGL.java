package pz.escapefromzomboidfirearms.zb;

import java.nio.FloatBuffer;
import java.util.List;
import org.joml.Matrix4f;
import org.lwjgl.BufferUtils;
import org.lwjgl.opengl.*;

/** Writes metadata only to the exact native consumer images; the original colour target is never attached. */
final class ReticleFramegenGL {
    record Draw(ReticleFramegen.LayerData data, float[] stream) { }
    private static TwProgram program;
    private static int fbo, vao, vbo, sampler;
    private static FloatBuffer buffer;
    private static final Matrix4f ortho = new Matrix4f();
    private static final ScopePipGL.Uniforms glass = new ScopePipGL.Uniforms(GLCompat.elements("GlassBoundary",64));
    private ReticleFramegenGL() { }

    /** The exact introduced FBO/viewport boundary is shared with source exception fixtures. */
    interface Bindings {
        int read(); int draw(); int[] viewport();
        void read(int value); void draw(int value); void viewport(int[] value);
    }
    static void scoped(Bindings gl, Runnable action) {
        int read=gl.read(),draw=gl.draw();int[] viewport=gl.viewport();
        try { action.run(); }
        finally {
            try { gl.read(read); }
            finally { try { gl.draw(draw); } finally { gl.viewport(viewport); } }
        }
    }
    private static final Bindings NATIVE = new Bindings() {
        public int read() { return GL11.glGetInteger(GL30.GL_READ_FRAMEBUFFER_BINDING); }
        public int draw() { return GL11.glGetInteger(GL30.GL_DRAW_FRAMEBUFFER_BINDING); }
        public int[] viewport() { int[] value=new int[4];GL11.glGetIntegerv(GL11.GL_VIEWPORT,value);return value; }
        public void read(int value) { GL30.glBindFramebuffer(GL30.GL_READ_FRAMEBUFFER,value); }
        public void draw(int value) { GL30.glBindFramebuffer(GL30.GL_DRAW_FRAMEBUFFER,value); }
        public void viewport(int[] value) { GL11.glViewport(value[0],value[1],value[2],value[3]); }
    };

    private static int texture(Object generation,String name) throws ReflectiveOperationException {
        return (int)generation.getClass().getMethod(name).invoke(generation);
    }
    private static void attachment(int target,int attachment,int expected) {
        if (GL30.glGetFramebufferAttachmentParameteri(target,attachment,GL30.GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE)!=GL11.GL_TEXTURE
                || GL30.glGetFramebufferAttachmentParameteri(target,attachment,GL30.GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME)!=expected)
            throw new IllegalStateException("Native reticle metadata target changed");
    }

    static boolean write(Object pass,Object generation,Object description,ReticleFramegen.Frame frame,int width,int height,List<Draw> draws)
            throws ReflectiveOperationException {
        int depth=texture(generation,"depth"),motion=texture(generation,"motion");
        int inputs=(int)ReticleFramegen.get(pass,"inputsFbo");
        if (width<=0 || height<=0 || inputs<=0 || depth<=0 || motion<=0 || depth==motion) return false;
        for (Draw draw:draws) {
            if (draw.stream.length==0 || draw.stream.length%36!=0 || draw.data.texture==depth || draw.data.texture==motion
                    || draw.data.sceneDepth==depth || draw.data.sceneDepth==motion) return false;
            ReticleFramegenMath.finite(draw.stream);
        }
        // No input mutation occurs until all bindings/geometry and the new program have been validated.
        try (ScopePipGL saved=ScopePipGL.reticle()) {
            scoped(NATIVE,()-> {
                GL30.glBindFramebuffer(GL30.GL_READ_FRAMEBUFFER,inputs);
                if (GL30.glCheckFramebufferStatus(GL30.GL_READ_FRAMEBUFFER)!=GL30.GL_FRAMEBUFFER_COMPLETE)
                    throw new IllegalStateException("Incomplete native inputs framebuffer");
                attachment(GL30.GL_READ_FRAMEBUFFER,GL30.GL_COLOR_ATTACHMENT0,depth);
                attachment(GL30.GL_READ_FRAMEBUFFER,GL30.GL_COLOR_ATTACHMENT1,motion);
                if (ReticleFramegenAudit.witnessEnabled()) {
                    int[] sceneDepths=new int[draws.size()];
                    for (int i=0;i<draws.size();i++) sceneDepths[i]=draws.get(i).data.sceneDepth;
                    ReticleFramegenAudit.capturePrewrite(description,inputs,depth,motion,frame.width,frame.height,width,height,sceneDepths);
                }
                ensure();
                GL30.glBindFramebuffer(GL30.GL_DRAW_FRAMEBUFFER,fbo);
                GL30.glFramebufferTexture2D(GL30.GL_DRAW_FRAMEBUFFER,GL30.GL_COLOR_ATTACHMENT0,GL11.GL_TEXTURE_2D,depth,0);
                GL30.glFramebufferTexture2D(GL30.GL_DRAW_FRAMEBUFFER,GL30.GL_COLOR_ATTACHMENT1,GL11.GL_TEXTURE_2D,motion,0);
                GL20.glDrawBuffers(new int[] {GL30.GL_COLOR_ATTACHMENT0,GL30.GL_COLOR_ATTACHMENT1});
                if (GL30.glCheckFramebufferStatus(GL30.GL_DRAW_FRAMEBUFFER)!=GL30.GL_FRAMEBUFFER_COMPLETE)
                    throw new IllegalStateException("Incomplete owned reticle metadata framebuffer");
                GL11.glViewport(0,0,width,height);
                GL11.glPushAttrib(GL11.GL_POLYGON_BIT);
                try {
                    GL11.glPolygonMode(GL11.GL_FRONT_AND_BACK,GL11.GL_FILL);
                    GL11.glDisable(GL11.GL_ALPHA_TEST);GL11.glDisable(GL11.GL_DEPTH_TEST);GL11.glDepthMask(false);
                    GL11.glDisable(GL11.GL_STENCIL_TEST);GL11.glDisable(GL11.GL_SCISSOR_TEST);GL11.glDisable(GL11.GL_CULL_FACE);
                    GL11.glDisable(GL11.GL_BLEND);GL11.glDisable(GL11.GL_DITHER);
                    GL11.glColorMask(true,true,true,true);
                    program.Start();
                    program.setValue("ModelViewProjection",ortho.setOrtho2D(0,frame.width,frame.height,0));
                    program.setSamplerUnit("MarkTex",0);program.setSamplerUnit("SceneDepth",1);
                    program.setVector2("InputSize",width,height);program.setVector2("OutputSize",frame.width,frame.height);
                    program.setVector2("MetaOrigin",frame.plane.x(),frame.plane.y());
                    program.setVector4("MetaPlane",frame.plane.depth(),frame.plane.dx(),frame.plane.dy(),0f);
                    program.setVector4("Viewport",0f,0f,width,height);
                    GL30.glBindVertexArray(vao);GL15.glBindBuffer(GL15.GL_ARRAY_BUFFER,vbo);
                    for (Draw draw:draws) draw(draw);
                } finally { GL11.glPopAttrib(); }
            });
        }
        return true;
    }

    private static void draw(Draw draw) {
        ReticleFramegen.LayerData data=draw.data;ReticleProfile.Layer layer=data.layer;
        ReticleGeometry.Aperture aperture=data.aperture;
        program.setVector4("Lens",aperture.x(),aperture.y(),aperture.ux(),aperture.uy());
        program.setVector2("OtherAxis",aperture.vx(),aperture.vy());program.setValue("RoundLens",aperture.round()?1f:0f);
        program.setValue("GlassCount",data.boundary==null?0:data.boundary.length/2);
        if (data.boundary!=null) GLCompat.uniform2(program.locations(glass),data.boundary);
        program.setValue("DepthOn",data.sceneDepth!=0?1f:0f);program.setValue("LensDepth",data.lensDepth);
        program.setVector2("LensDepthSlope",data.depthSlope==null?0f:data.depthSlope[0],data.depthSlope==null?0f:data.depthSlope[1]);
        ReticleProfile.V4 color=ReticleGeometry.color(layer,data.illumination);
        program.setVector4("MarkColor",color.x(),color.y(),color.z(),color.w());
        program.setValue("MarkLightness",layer.opticTexture()?Math.max(0f,layer.material().lightness())*data.illumination:0f);
        program.setValue("MarkKind",layer.mesh()!=null?0f:"alpha".equals(layer.channels())?1f:2f);
        program.setValue("Emissive","collimator".equals(data.profile.kind())?1f:0f);
        program.setVector4("UVTransform",layer.projection()==null?layer.uvScale().x():1f,layer.projection()==null?layer.uvScale().y():1f,
                layer.projection()==null?layer.uvOffset().x():0f,layer.projection()==null?layer.uvOffset().y():0f);
        program.setVector2("WrapMode",layer.wrapU(),layer.wrapV());
        program.setVector4("TextureRect",data.textureRect[0],data.textureRect[1],data.textureRect[2],data.textureRect[3]);
        GL13.glActiveTexture(GL13.GL_TEXTURE1);GL11.glBindTexture(GL11.GL_TEXTURE_2D,data.sceneDepth);GL33.glBindSampler(1,sampler);
        GL13.glActiveTexture(GL13.GL_TEXTURE0);GL11.glBindTexture(GL11.GL_TEXTURE_2D,data.texture);GL33.glBindSampler(0,sampler);
        if (buffer==null || buffer.capacity()<draw.stream.length) buffer=BufferUtils.createFloatBuffer(draw.stream.length);
        buffer.clear();buffer.put(draw.stream).flip();GL15.glBufferData(GL15.GL_ARRAY_BUFFER,buffer,GL15.GL_STREAM_DRAW);
        GL20.glVertexAttribPointer(0,3,GL11.GL_FLOAT,false,48,0L);
        GL20.glVertexAttribPointer(1,3,GL11.GL_FLOAT,false,48,36L);
        GL20.glVertexAttribPointer(2,2,GL11.GL_FLOAT,false,48,12L);
        GL20.glVertexAttribPointer(3,4,GL11.GL_FLOAT,false,48,20L);
        for (int at=0;at<4;at++) GL20.glEnableVertexAttribArray(at);
        GL11.glDrawArrays(GL11.GL_TRIANGLES,0,draw.stream.length/12);
        if (ReticleFramegenAudit.witnessEnabled()) draw.data.metadataWitness=ReticleFramegenAudit.layerWitness("metadata",draw.data);
    }

    private static void ensure() {
        if (program==null) program=ShaderWarmup.made(TwProgram.create("tw_reticle_framegen"));
        if (!program.isCompiled()) throw new IllegalStateException("tw_reticle_framegen did not compile");
        if (fbo!=0) return;
        fbo=GL30.glGenFramebuffers();vao=GL30.glGenVertexArrays();vbo=GL15.glGenBuffers();sampler=GL33.glGenSamplers();
        GL33.glSamplerParameteri(sampler,GL11.GL_TEXTURE_MIN_FILTER,GL11.GL_LINEAR);
        GL33.glSamplerParameteri(sampler,GL11.GL_TEXTURE_MAG_FILTER,GL11.GL_LINEAR);
        GL33.glSamplerParameteri(sampler,GL11.GL_TEXTURE_WRAP_S,GL12.GL_CLAMP_TO_EDGE);
        GL33.glSamplerParameteri(sampler,GL11.GL_TEXTURE_WRAP_T,GL12.GL_CLAMP_TO_EDGE);
    }
}
