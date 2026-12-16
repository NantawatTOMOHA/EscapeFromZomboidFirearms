package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.lang.reflect.Member;

import org.lwjgl.opengl.GL11;
import org.lwjgl.opengl.GL20;
import org.lwjgl.opengl.GL30;

import me.zed_0xff.zombie_buddy.Patch;

/**
 * Prevents Viewpoint's TargetOutline interaction highlight (2D hovered fences, walls, and objects drawn
 * with depth testing disabled) and SurfacePass translucent 2D tile quads (chainlink fences, wire mesh)
 * from bleeding, alpha-sorting, or blurring over close-range first-person arms and weapons.
 *
 * FpViewLatch.drawSelfBands tags FP SELF pixels in Targets.depth with stencil bit SELF_STENCIL_BIT (0x02,
 * keeping bit 0x01 intact for Viewpoint's own opaque stencil test). Here:
 *   1. TargetOutline.world tests stencil != SELF_STENCIL_BIT while drawing world target sprites into
 *      maskFbo, so occluded hovered fences behind FP arms/weapon never enter maskTexture or uGlow.
 *   2. After TargetOutline.blurPass finishes its vertical blur (dy != 0), a fullscreen pass writes 1.0
 *      into maskTexture wherever stencil == SELF_STENCIL_BIT so target_outline.frag's (1 - uMask) factor
 *      discards any remaining outer blur halo over FP arms and weapon pixels.
 *   3. SurfacePass.translucent draws into Targets.translucentFbo (which shares Targets.depth), so testing
 *      stencil != SELF_STENCIL_BIT discards semi-transparent 2D fence/tile fragments over FP arms/weapons
 *      while leaving ModelPass.glass (optics/lenses) and particles untouched after exit.
 *
 * Every Viewpoint member is guarded in MEMBERS; a mismatch disables only this mask with one log line.
 */
public final class VpOutlineMask {
    /** Stencil bit tagging FP SELF fragments (combined with Viewpoint's opaque bit 0x01 -> value 3). */
    static final int SELF_STENCIL_BIT = 0x02;
    static final int SELF_STENCIL_VALUE = 0x01 | SELF_STENCIL_BIT;

    static final String[][] MEMBERS = {
        {"viewpoint.render.TargetOutline", "world", "(Lviewpoint/render/FrameContext;)V", ""},
        {"viewpoint.render.TargetOutline", "blurPass", "(IIFF)V", ""},
        {"viewpoint.render.TargetOutline", "maskFbo", "I", ""},
        {"viewpoint.render.TargetOutline", "width", "I", ""},
        {"viewpoint.render.TargetOutline", "height", "I", ""},
        {"viewpoint.render.Targets", "depth", "I", ""},
        {"viewpoint.render.Targets", "width", "I", ""},
        {"viewpoint.render.Targets", "height", "I", ""},
        {"viewpoint.render.SurfacePass", "translucent", "(Lviewpoint/render/FrameContext;)V|(Lviewpoint/render/FrameContext;Lviewpoint/render/GlassWaterPass;)V", ""},
    };

    public static volatile boolean enabled = true;
    public static volatile long worldMasks, haloMasks, translucentMasks, errors;
    public static volatile String status = "unchecked", lastError = "";

    private static boolean checked, ready;
    private static Field toMaskFbo, toWidth, toHeight, tgDepth, tgWidth, tgHeight;

    // Render thread state
    private static Object selfTargets;
    private static boolean worldMasked, translucentMasked;
    private static TwProgram maskShader;
    private static int maskVao;
    private static final int[] VIEWPORT_BUF = new int[4];

    private VpOutlineMask() { }

    /** Render thread: compile tw_outline_mask via TwProgram and register with ShaderWarmup. */
    static void shaders() {
        if (maskShader == null) {
            maskShader = ShaderWarmup.made(TwProgram.create("tw_outline_mask"));
        }
    }

    static synchronized boolean detect() {
        if (checked) {
            return ready;
        }
        checked = true;
        try {
            ClassLoader cl = ViewpointBridge.class.getClassLoader();
            Member[] m = new Member[MEMBERS.length];
            for (int i = 0; i < m.length; i++) {
                m[i] = ViewpointBridge.resolve(MEMBERS[i], cl);
                if (m[i] == null) {
                    status = "off: member " + MEMBERS[i][0] + "." + MEMBERS[i][1] + " " + MEMBERS[i][2];
                    System.out.println("[TWZB] Viewpoint FP outline mask: " + status + ", leaving TargetOutline untouched");
                    return false;
                }
            }
            toMaskFbo = (Field) m[2];
            toWidth = (Field) m[3];
            toHeight = (Field) m[4];
            tgDepth = (Field) m[5];
            tgWidth = (Field) m[6];
            tgHeight = (Field) m[7];
            ready = true;
            status = "on";
            return true;
        } catch (Throwable t) {
            status = "off: " + t;
            System.out.println("[TWZB] Viewpoint FP outline mask: lookup failed " + t);
            return false;
        }
    }

    /** Pure check for offline tests: whether a given stencil value carries the FP SELF mask bit. */
    public static boolean isSelfStencil(int stencil) {
        return (stencil & SELF_STENCIL_BIT) != 0;
    }

    /** Pure check for offline tests: whether a gbuffer depth texture may be attached to TargetOutline's maskFbo. */
    public static boolean compatibleSize(int depthTex, int tgW, int tgH, int toW, int toH) {
        return depthTex > 0 && tgW > 0 && tgH > 0 && tgW == toW && tgH == toH;
    }

    public static void clearFrame() {
        selfTargets = null;
        worldMasked = false;
        translucentMasked = false;
    }

    public static void markSelfStencil(Object targets) {
        selfTargets = targets;
    }

    private static boolean activeFrame() {
        return enabled && selfTargets != null && ViewpointBridge.state() == 1
                && !ViewpointPipBridge.picture() && (ready || detect());
    }

    public static void worldEnter(Object outline, Object frame) {
        worldMasked = false;
        if (outline == null || frame == null || !activeFrame()) {
            return;
        }
        try {
            int depthTex = tgDepth.getInt(selfTargets);
            int tgW = tgWidth.getInt(selfTargets), tgH = tgHeight.getInt(selfTargets);
            int toW = toWidth.getInt(outline), toH = toHeight.getInt(outline);
            if (!compatibleSize(depthTex, tgW, tgH, toW, toH)) {
                return;
            }
            GL30.glFramebufferTexture2D(GL30.GL_FRAMEBUFFER, GL30.GL_DEPTH_STENCIL_ATTACHMENT, GL11.GL_TEXTURE_2D, depthTex, 0);
            if (GL30.glCheckFramebufferStatus(GL30.GL_FRAMEBUFFER) != GL30.GL_FRAMEBUFFER_COMPLETE) {
                GL30.glFramebufferTexture2D(GL30.GL_FRAMEBUFFER, GL30.GL_DEPTH_STENCIL_ATTACHMENT, GL11.GL_TEXTURE_2D, 0, 0);
                return;
            }
            GL11.glEnable(GL11.GL_STENCIL_TEST);
            GL11.glStencilMask(0);
            GL11.glStencilFunc(GL11.GL_NOTEQUAL, SELF_STENCIL_BIT, SELF_STENCIL_BIT);
            GL11.glStencilOp(GL11.GL_KEEP, GL11.GL_KEEP, GL11.GL_KEEP);
            worldMasked = true;
            worldMasks++;
        } catch (Throwable t) {
            fail("worldEnter", t);
        }
    }

    public static void worldExit(Object outline, Object frame) {
        if (!worldMasked) {
            return;
        }
        worldMasked = false;
        try {
            GL11.glDisable(GL11.GL_STENCIL_TEST);
            GL11.glStencilMask(0xFF);
            GL30.glFramebufferTexture2D(GL30.GL_FRAMEBUFFER, GL30.GL_DEPTH_STENCIL_ATTACHMENT, GL11.GL_TEXTURE_2D, 0, 0);
        } catch (Throwable t) {
            fail("worldExit", t);
        }
    }

    public static void blurExit(Object outline, float dy) {
        if (dy == 0f || outline == null || !activeFrame()) {
            return;
        }
        try {
            int fbo = toMaskFbo.getInt(outline);
            int depthTex = tgDepth.getInt(selfTargets);
            int tgW = tgWidth.getInt(selfTargets), tgH = tgHeight.getInt(selfTargets);
            int toW = toWidth.getInt(outline), toH = toHeight.getInt(outline);
            if (fbo <= 0 || !compatibleSize(depthTex, tgW, tgH, toW, toH) || !ensureGlProgram()) {
                return;
            }
            int prevDrawFbo = GL11.glGetInteger(GL30.GL_DRAW_FRAMEBUFFER_BINDING);
            int prevReadFbo = GL11.glGetInteger(GL30.GL_READ_FRAMEBUFFER_BINDING);
            int prevProg = GL11.glGetInteger(GL20.GL_CURRENT_PROGRAM);
            int prevVao = GL11.glGetInteger(GL30.GL_VERTEX_ARRAY_BINDING);
            GL11.glGetIntegerv(GL11.GL_VIEWPORT, VIEWPORT_BUF);
            int vx = VIEWPORT_BUF[0], vy = VIEWPORT_BUF[1], vw = VIEWPORT_BUF[2], vh = VIEWPORT_BUF[3];
            boolean attached = false;
            try {
                GL30.glBindFramebuffer(GL30.GL_FRAMEBUFFER, fbo);
                GL30.glFramebufferTexture2D(GL30.GL_FRAMEBUFFER, GL30.GL_DEPTH_STENCIL_ATTACHMENT, GL11.GL_TEXTURE_2D, depthTex, 0);
                attached = true;
                if (GL30.glCheckFramebufferStatus(GL30.GL_FRAMEBUFFER) != GL30.GL_FRAMEBUFFER_COMPLETE) {
                    return;
                }
                GL11.glViewport(0, 0, toW, toH);
                GL11.glDisable(GL11.GL_DEPTH_TEST);
                GL11.glDisable(GL11.GL_CULL_FACE);
                GL11.glDisable(GL11.GL_BLEND);
                GL11.glColorMask(true, true, true, true);
                GL11.glEnable(GL11.GL_STENCIL_TEST);
                GL11.glStencilMask(0);
                GL11.glStencilFunc(GL11.GL_EQUAL, SELF_STENCIL_BIT, SELF_STENCIL_BIT);
                GL11.glStencilOp(GL11.GL_KEEP, GL11.GL_KEEP, GL11.GL_KEEP);
                GL20.glUseProgram(maskShader.getShaderID());
                ScreenCorners.bind(maskVao);
                GL11.glDrawArrays(GL11.GL_TRIANGLES, 0, 3);
                haloMasks++;
            } finally {
                GL11.glDisable(GL11.GL_STENCIL_TEST);
                GL11.glStencilMask(0xFF);
                if (attached) {
                    GL30.glFramebufferTexture2D(GL30.GL_FRAMEBUFFER, GL30.GL_DEPTH_STENCIL_ATTACHMENT, GL11.GL_TEXTURE_2D, 0, 0);
                }
                GL30.glBindVertexArray(prevVao);
                GL20.glUseProgram(prevProg);
                GL11.glViewport(vx, vy, vw, vh);
                GL30.glBindFramebuffer(GL30.GL_DRAW_FRAMEBUFFER, prevDrawFbo);
                GL30.glBindFramebuffer(GL30.GL_READ_FRAMEBUFFER, prevReadFbo);
            }
        } catch (Throwable t) {
            fail("blurExit", t);
        }
    }

    private static boolean ensureGlProgram() {
        shaders();
        if (maskShader == null || !maskShader.isCompiled()) {
            return false;
        }
        if (maskVao == 0) {
            maskVao = ScreenCorners.vertexArray();
        }
        return maskVao > 0;
    }

    private static void fail(String where, Throwable t) {
        errors++;
        lastError = where + ":" + t;
    }

    public static void translucentEnter() {
        translucentMasked = false;
        if (!activeFrame()) {
            return;
        }
        try {
            GL11.glEnable(GL11.GL_STENCIL_TEST);
            GL11.glStencilMask(0);
            GL11.glStencilFunc(GL11.GL_NOTEQUAL, SELF_STENCIL_BIT, SELF_STENCIL_BIT);
            GL11.glStencilOp(GL11.GL_KEEP, GL11.GL_KEEP, GL11.GL_KEEP);
            translucentMasked = true;
            translucentMasks++;
        } catch (Throwable t) {
            fail("translucentEnter", t);
        }
    }

    public static void translucentExit() {
        if (!translucentMasked) {
            return;
        }
        translucentMasked = false;
        try {
            GL11.glDisable(GL11.GL_STENCIL_TEST);
            GL11.glStencilMask(0xFF);
        } catch (Throwable t) {
            fail("translucentExit", t);
        }
    }

    public static String stats() {
        return "status=" + status + " enabled=" + enabled + " worldMasks=" + worldMasks
                + " haloMasks=" + haloMasks + " translucentMasks=" + translucentMasks
                + " errors=" + errors
                + (lastError.isEmpty() ? "" : " last=" + lastError);
    }

    // ------------------------------------------------------------------ advice (inlined: public members only)

    @Patch(className = "viewpoint.render.TargetOutline", methodName = "world")
    public static class World {
        @Patch.OnEnter
        public static void enter(@Patch.This Object outline, @Patch.Argument(0) Object frame) {
            if (!ModLua.present()) return;
            VpOutlineMask.worldEnter(outline, frame);
        }

        @Patch.OnExit
        public static void exit(@Patch.This Object outline, @Patch.Argument(0) Object frame) {
            if (!ModLua.present()) return;
            VpOutlineMask.worldExit(outline, frame);
        }
    }

    @Patch(className = "viewpoint.render.TargetOutline", methodName = "blurPass")
    public static class Blur {
        @Patch.OnExit
        public static void exit(@Patch.This Object outline, @Patch.Argument(3) float dy) {
            if (!ModLua.present()) return;
            VpOutlineMask.blurExit(outline, dy);
        }
    }

    @Patch(className = "viewpoint.render.SurfacePass", methodName = "translucent")
    public static class Translucent {
        @Patch.OnEnter
        public static void enter() {
            if (!ModLua.present()) return;
            VpOutlineMask.translucentEnter();
        }

        @Patch.OnExit
        public static void exit() {
            if (!ModLua.present()) return;
            VpOutlineMask.translucentExit();
        }
    }
}
