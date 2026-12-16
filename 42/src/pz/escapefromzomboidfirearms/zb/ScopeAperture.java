package pz.escapefromzomboidfirearms.zb;

import java.nio.FloatBuffer;
import org.joml.Matrix4f;
import org.lwjgl.BufferUtils;
import org.lwjgl.opengl.GL11;
import org.lwjgl.opengl.GL15;
import org.lwjgl.opengl.GL20;
import org.lwjgl.opengl.GL30;

/** Reserve the ocular opening while drawing the local weapon into Viewpoint's geometry buffer. */
final class ScopeAperture {
    private static final int BIT = 0x80, SIDES = 96;
    private static int vao, vbo, checkedFbo = -1, writeMask;
    private static TwProgram program;
    private static boolean failed;
    static volatile boolean available;
    static volatile long draws;

    private ScopeAperture() { }

    static void shaders() {
        if (program == null && !GLCompat.metalPath()) {
            program = ShaderWarmup.made(TwProgram.create("tw_scope_aperture"));
        }
    }

    static void otherRenderer() {
        available = false;
        checkedFbo = -1;
    }

    private static void prepare() {
        shaders();
        if (!program.isCompiled()) throw new IllegalStateException("ocular stencil shader unavailable");
        if (vao != 0) return;
        int array = GL11.glGetInteger(GL30.GL_VERTEX_ARRAY_BINDING);
        int buffer = GL11.glGetInteger(GL15.GL_ARRAY_BUFFER_BINDING);
        try {
            FloatBuffer vertices = BufferUtils.createFloatBuffer(2 * (SIDES + 2));
            vertices.put(0).put(0);
            for (int i = 0; i <= SIDES; i++) {
                double a = 2 * Math.PI * i / SIDES;
                vertices.put((float)Math.cos(a)).put((float)Math.sin(a));
            }
            vertices.flip();
            vao = GL30.glGenVertexArrays();
            GL30.glBindVertexArray(vao);
            vbo = GL15.glGenBuffers();
            GL15.glBindBuffer(GL15.GL_ARRAY_BUFFER, vbo);
            GL15.glBufferData(GL15.GL_ARRAY_BUFFER, vertices, GL15.GL_STATIC_DRAW);
            GL20.glVertexAttribPointer(0, 2, GL11.GL_FLOAT, false, 0, 0L);
            GL20.glEnableVertexAttribArray(0);
        } finally {
            GL30.glBindVertexArray(array);
            GL15.glBindBuffer(GL15.GL_ARRAY_BUFFER, buffer);
        }
    }

    private static void stamp(float[] disk, boolean erase) {
        int array = GL11.glGetInteger(GL30.GL_VERTEX_ARRAY_BINDING);
        int previous = GL11.glGetInteger(GL20.GL_CURRENT_PROGRAM);
        int buffer = GL11.glGetInteger(GL15.GL_ARRAY_BUFFER_BINDING);
        boolean cull = GL11.glIsEnabled(GL11.GL_CULL_FACE);
        try {
            GL11.glDisable(GL11.GL_CULL_FACE);
            GL11.glStencilMask(BIT);
            // Stencil failure changes this bit only; neither colour nor depth can be written.
            GL11.glStencilFunc(GL11.GL_NEVER, erase ? 0 : BIT, 0xff);
            GL11.glStencilOp(GL11.GL_REPLACE, GL11.GL_KEEP, GL11.GL_KEEP);
            program.Start();
            program.setVector4("Disk",disk[0],disk[1],disk[2],disk[3]);
            program.setVector2("AxisY",disk[4],disk[5]);
            GL30.glBindVertexArray(vao);
            GL15.glBindBuffer(GL15.GL_ARRAY_BUFFER, vbo);
            GL20.glVertexAttribPointer(0, 2, GL11.GL_FLOAT, false, 0, 0L);
            GL20.glEnableVertexAttribArray(0);
            GL11.glDrawArrays(GL11.GL_TRIANGLE_FAN, 0, SIDES + 2);
        } finally {
            program.End();
            GL20.glUseProgram(previous);
            GL30.glBindVertexArray(array);
            GL15.glBindBuffer(GL15.GL_ARRAY_BUFFER, buffer);
            if (cull) GL11.glEnable(GL11.GL_CULL_FACE);
        }
    }

    /** Called inside the ordinary opaque local-model pass, with the native stencil test already enabled. */
    static float[] begin(Object frame, Object scene, Matrix4f projection) {
        if (failed || GLCompat.metalPath()) return null;
        boolean savedMask = false;
        try {
            int fbo = GL11.glGetInteger(GL30.GL_DRAW_FRAMEBUFFER_BINDING);
            if (fbo != checkedFbo) {
                checkedFbo = fbo;
                available = fbo != 0 && GL30.glGetFramebufferAttachmentParameteri(
                        GL30.GL_DRAW_FRAMEBUFFER, GL30.GL_STENCIL_ATTACHMENT, GL30.GL_FRAMEBUFFER_ATTACHMENT_STENCIL_SIZE) >= 8;
            }
            if (!available) return null;
            float[] disk = ScopePipZoom.housingDisk(frame, scene, projection);
            if (disk == null) return null;
            writeMask = GL11.glGetInteger(GL11.GL_STENCIL_WRITEMASK);
            savedMask = true;
            prepare();
            try {
                stamp(disk, false);
            } finally {
                GL11.glStencilMask(writeMask & ~BIT);
                GL11.glStencilFunc(GL11.GL_EQUAL, 1, BIT);
                GL11.glStencilOp(GL11.GL_KEEP, GL11.GL_KEEP, GL11.GL_REPLACE);
            }
            draws++;
            return disk;
        } catch (RuntimeException | LinkageError error) {
            failed = true;
            available = false;
            if (savedMask) restoreStencil();
            System.out.println("[TW] Camera zoom uses its standard aperture: "+error);
            return null;
        }
    }

    static void end(float[] disk) {
        if (disk == null) return;
        try {
            stamp(disk, true);
        } catch (RuntimeException | LinkageError error) {
            failed = true;
            available = false;
            System.out.println("[TW] Could not clear the ocular stencil: " + error);
        } finally {
            restoreStencil();
        }
    }

    private static void restoreStencil() {
        GL11.glStencilMask(writeMask);
        GL11.glStencilFunc(GL11.GL_ALWAYS, 1, 0xff);
        GL11.glStencilOp(GL11.GL_KEEP, GL11.GL_KEEP, GL11.GL_REPLACE);
    }
}
