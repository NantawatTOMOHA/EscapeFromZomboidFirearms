package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Method;
import java.lang.reflect.Modifier;

import org.lwjgl.opengl.GL;
import org.lwjgl.opengl.GL11;
import org.lwjgl.opengl.GL30;

import me.zed_0xff.zombie_buddy.Patch;

/**
 * Core.TakeFullScreenshot leaves the default framebuffer's read selector at GL_FRONT.
 * Viewpoint's frame generation then copies stale colour with current motion/depth. Only its
 * default-source blit needs GL_BACK while copying. Restore the selector afterwards, keeping
 * native exit framebuffer bindings, so screenshots and other renderers retain their own state.
 * No draw, history, shader, motion vector, pixel transfer state or vendor file changes here.
 */
public final class FramegenReadBuffer {
    static final String[][] MEMBERS = {
        {"viewpoint.render.FrameGenPass", "blit", "(II)V", ""},
    };
    private static boolean checked, available;
    public static volatile long scoped, restored, failures;
    public static volatile String status = "not-checked";

    private FramegenReadBuffer() { }

    private static synchronized boolean available() {
        if (checked) return available;
        checked = true;
        try {
            Class<?> owner = Class.forName(MEMBERS[0][0], false, FramegenReadBuffer.class.getClassLoader());
            Method target = owner.getDeclaredMethod(MEMBERS[0][1], int.class, int.class);
            int modifiers = target.getModifiers();
            if (target.getReturnType() != void.class || Modifier.isStatic(modifiers) || !Modifier.isPrivate(modifiers))
                throw new NoSuchMethodException("private instance FrameGenPass.blit(II)V");
            available = true; status = "bound";
        } catch (ReflectiveOperationException | LinkageError unsupported) { status = "unavailable:" + unsupported; }
        return available;
    }

    /** Per-invocation advice local: nested blits own independent selector scopes. */
    public static final class Scope {
        final int selector;
        boolean restore;
        Scope(int selector) { this.selector = selector; }
    }

    public static Scope enter(int source) {
        if (!ModLua.present()) return null;
        if (source != 0 || !available()) return null;
        Scope scope = null;
        int entryRead = -1, entryDraw = -1;
        try {
            // Metal or a missing/currently unbound OpenGL context must remain on the native path.
            if (!GL.getCapabilities().OpenGL30) return null;
            entryRead = GL11.glGetInteger(GL30.GL_READ_FRAMEBUFFER_BINDING);
            try {
                GL30.glBindFramebuffer(GL30.GL_READ_FRAMEBUFFER, 0);
                int selector = GL11.glGetInteger(GL11.GL_READ_BUFFER);
                if (selector == GL11.GL_BACK) return null;
                scope = new Scope(selector);
            } finally { GL30.glBindFramebuffer(GL30.GL_READ_FRAMEBUFFER, entryRead); }

            // GL_DOUBLEBUFFER describes the DRAW framebuffer, not the current read source.
            entryDraw = GL11.glGetInteger(GL30.GL_DRAW_FRAMEBUFFER_BINDING);
            boolean doubleBuffered;
            try {
                GL30.glBindFramebuffer(GL30.GL_DRAW_FRAMEBUFFER, 0);
                doubleBuffered = GL11.glGetBoolean(GL11.GL_DOUBLEBUFFER);
            } finally { GL30.glBindFramebuffer(GL30.GL_DRAW_FRAMEBUFFER, entryDraw); }
            if (!doubleBuffered) return null;

            try {
                GL30.glBindFramebuffer(GL30.GL_READ_FRAMEBUFFER, 0);
                scope.restore = true; // Set before the write so an exceptional partial entry also rolls back.
                GL11.glReadBuffer(GL11.GL_BACK);
            } finally { GL30.glBindFramebuffer(GL30.GL_READ_FRAMEBUFFER, entryRead); }
            scoped++;
            return scope;
        } catch (Throwable failure) {
            failures++; status = "enter:" + failure;
            exit(scope);
            // Entry failed before native code: return its entry bindings, not the interrupted query bindings.
            restoreBinding(GL30.GL_READ_FRAMEBUFFER, entryRead);
            restoreBinding(GL30.GL_DRAW_FRAMEBUFFER, entryDraw);
            return null;
        }
    }

    private static void restoreBinding(int target, int binding) {
        if (binding < 0) return;
        try { GL30.glBindFramebuffer(target, binding); }
        catch (Throwable failure) { failures++; status = "binding-restore:" + failure; }
    }

    public static void exit(Scope scope) {
        // An owned GL scope must close even if the Lua state was removed during the native call.
        if (scope == null || !scope.restore) return;
        int nativeExitRead = -1;
        try {
            nativeExitRead = GL11.glGetInteger(GL30.GL_READ_FRAMEBUFFER_BINDING);
            GL30.glBindFramebuffer(GL30.GL_READ_FRAMEBUFFER, 0);
            GL11.glReadBuffer(scope.selector);
            scope.restore = false; restored++;
        } catch (Throwable failure) { failures++; status = "selector-restore:" + failure; }
        finally {
            // FrameGenPass deliberately leaves bindings behind. Keep its actual exit READ, not entryRead.
            restoreBinding(GL30.GL_READ_FRAMEBUFFER, nativeExitRead);
        }
    }

    @Patch(className = "viewpoint.render.FrameGenPass", methodName = "blit", strictMatch = true)
    public static class Blit {
        @Patch.OnEnter
        public static void enter(@Patch.Argument(0) int source, @Patch.Local("twFramegenRead") Scope scope) {
            scope = FramegenReadBuffer.enter(source);
        }

        @Patch.OnExit(onThrowable = Throwable.class)
        public static void exit(@Patch.Local("twFramegenRead") Scope scope) { FramegenReadBuffer.exit(scope); }
    }
}
