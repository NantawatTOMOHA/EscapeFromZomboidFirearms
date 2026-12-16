package pz.escapefromzomboidfirearms.zb;

import java.util.Locale;

import zombie.core.opengl.RenderThread;

/**
 * Coordinates lazy idle eviction of EFZ GPU render targets and FBOs.
 *
 * Polls volatile idle state at most once per second on the main thread and queues a single
 * render-context callback only when at least one allocated EFZ target has crossed its idle
 * timeout. Never submits custom SpriteRenderer draws, so Viewpoint FrameBetween interpolation
 * stays uninterrupted.
 */
public final class VramLifecycle {
    private static final long CHECK_INTERVAL_NS = 1_000_000_000L;
    private static final long IDLE_EVICT_NS = 20_000_000_000L;
    private static final long FROST_IDLE_EVICT_NS = 15_000_000_000L;

    private static long lastCheckNs;
    private static volatile boolean evictPending;
    private static volatile long evictionRuns, evictedTargets, errors;

    private VramLifecycle() {
    }

    /** Main thread (PatchComposite.AfterComposite.exit): check at most once per second. */
    public static void tick() {
        if (evictPending) {
            return;
        }
        long now = System.nanoTime();
        if (now - lastCheckNs < CHECK_INTERVAL_NS) {
            return;
        }
        lastCheckNs = now;
        if (!anyIdleForEviction(now)) {
            return;
        }
        evictPending = true;
        try {
            RenderThread.queueInvokeOnRenderContext(VramLifecycle::runEvictOnRenderThread);
        } catch (Throwable t) {
            evictPending = false;
            errors++;
        }
    }

    static boolean anyIdleForEviction(long now) {
        return ScopePip.isIdleForEviction(now, IDLE_EVICT_NS)
                || SeeThrough.isIdleForEviction(now, IDLE_EVICT_NS)
                || FpDepthOfField.isIdleForEviction(now, IDLE_EVICT_NS)
                || OpticRenderer.isIdleForEviction(now, IDLE_EVICT_NS)
                || HeatRenderer.isIdleForEviction(now, IDLE_EVICT_NS)
                || VpSensorGL.isIdleForEviction(now, IDLE_EVICT_NS)
                || VpHeat.isIdleForEviction(now, IDLE_EVICT_NS)
                || FrostedBackdrop.isIdleForEviction(now, FROST_IDLE_EVICT_NS)
                || MuzzleFx.isFieldIdleForEviction();
    }

    private static void runEvictOnRenderThread() {
        try {
            long now = System.nanoTime();
            int freed = 0;
            if (ScopePip.evictIfIdle(now, IDLE_EVICT_NS)) freed++;
            if (SeeThrough.evictIfIdle(now, IDLE_EVICT_NS)) freed++;
            if (FpDepthOfField.evictIfIdle(now, IDLE_EVICT_NS)) freed++;
            if (OpticRenderer.evictIfIdle(now, IDLE_EVICT_NS)) freed++;
            if (HeatRenderer.evictIfIdle(now, IDLE_EVICT_NS)) freed++;
            if (VpSensorGL.evictIfIdle(now, IDLE_EVICT_NS)) freed++;
            if (VpHeat.evictIfIdle(now, IDLE_EVICT_NS)) freed++;
            if (FrostedBackdrop.evictIfIdle(now, FROST_IDLE_EVICT_NS)) freed++;
            if (MuzzleFx.evictFieldIfIdle()) freed++;
            if (freed > 0) {
                evictionRuns++;
                evictedTargets += freed;
            }
        } catch (Throwable t) {
            errors++;
            System.out.println("[TWZB] VRAM idle eviction error: " + t);
        } finally {
            evictPending = false;
        }
    }

    static String info() {
        return String.format(Locale.ROOT,
                "runs=%d evicted=%d errors=%d alloc=[pip=%b see=%b dof=%b optic=%b heat=%b vpSensor=%b vpHeat=%b frost=%b muzzleField=%b]",
                evictionRuns, evictedTargets, errors,
                ScopePip.hasAllocatedTargets(),
                SeeThrough.hasAllocatedTargets(),
                FpDepthOfField.hasAllocatedTargets(),
                OpticRenderer.hasAllocatedTargets(),
                HeatRenderer.hasAllocatedTargets(),
                VpSensorGL.hasAllocatedTargets(),
                VpHeat.hasAllocatedTargets(),
                FrostedBackdrop.hasAllocatedTargets(),
                MuzzleFx.hasAllocatedField());
    }
}
