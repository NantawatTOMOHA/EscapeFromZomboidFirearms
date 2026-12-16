package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.util.IdentityHashMap;

import me.zed_0xff.zombie_buddy.Patch;
import org.joml.Vector3f;
import zombie.characters.IsoGameCharacter;
import zombie.inventory.types.HandWeapon;
import zombie.iso.objects.IsoBulletTracerEffects;

/**
 * Item 4. The tracer is the game's own
 * (IsoBulletTracerEffects; the mod draws none): createEffect starts it at BallisticsController.getMuzzlePosition, and
 * since B42.20 that point is projected back along the bore onto the plane through the character's origin
 * (getMuzzlePositionAtCharacterPlane), so the line starts level with the body - and from the model script's static
 * "muzzle" attachment, the default preset's muzzle. For this mod's weapons the start is moved to the bore exit of the
 * assembly in the hands (MuzzleFx.boreExit, the flash's frame); addEffect copies x0/y0/z0 into start and aims the line
 * from there, so the end and the impact cosmetics (TWImpactFx.nativeTracer) follow. Other weapons are not touched.
 */
public final class TracerOrigin {
    static final String[][] MEMBERS = {
        {"viewpoint.light.Tracers", "end", "(ZLorg/joml/Vector3f;Lorg/joml/Vector3f;[FLorg/joml/Vector3f;)Lorg/joml/Vector3f;", "static"},
        {"viewpoint.light.Tracers", "take", "(Lviewpoint/render/SceneData;IJ)V", "static"},
    };
    public static volatile boolean enabled = true;
    static volatile long moved, owned, skipped, failed, sampled;
    private static volatile long visualSequence;
    private static float visualEndX, visualEndY, visualEndZ;
    static volatile double lastShift;
    static volatile String reason = "";
    /**
     * The last move's numbers (from x y z, start x y z, character x y z, look degrees);
     * info() formats them for QA (fb8tracer reads from/start/character/look) instead of every shot. Main thread.
     */
    private static final double[] LAST = new double[10];
    private static volatile boolean hasLast;
    private static Field x0, y0, z0;
    private static Field start, end, direction, currentRange;
    private static final IdentityHashMap<Vector3f, Boolean> ownedEndpoints = new IdentityHashMap<>();

    private TracerOrigin() {
    }

    public static void exit(IsoGameCharacter c, Object effect) {
        if (!enabled || effect == null || c == null) {
            return;
        }
        try {
            if (!(c.getPrimaryHandItem() instanceof HandWeapon weapon)
                    || !weapon.getFullType().startsWith("EscapeFromZomboidFirearms.")) {
                return;
            }
            double[] p = new double[3];
            if (!MuzzleFx.boreExit(c, p)) {
                skipped++;
                reason = "no-frame";
                return;
            }
            if (x0 == null) {
                Class<?> type = effect.getClass();
                Field a = type.getDeclaredField("x0"), b = type.getDeclaredField("y0"), d = type.getDeclaredField("z0");
                for (Field f : new Field[] {a, b, d}) {
                    if (f.getType() != float.class || Modifier.isStatic(f.getModifiers())) {
                        throw new IllegalStateException("native tracer origin ABI");
                    }
                    f.setAccessible(true);
                }
                x0 = a;
                y0 = b;
                z0 = d;
            }
            double dx = p[0] - x0.getFloat(effect), dy = p[1] - y0.getFloat(effect);
            lastShift = Math.sqrt(dx * dx + dy * dy);
            // (a float is formatted as its double value: stored widened, the same text)
            LAST[0] = x0.getFloat(effect);
            LAST[1] = y0.getFloat(effect);
            LAST[2] = z0.getFloat(effect);
            LAST[3] = p[0];
            LAST[4] = p[1];
            LAST[5] = p[2];
            LAST[6] = c.getX();
            LAST[7] = c.getY();
            LAST[8] = c.getZ();
            LAST[9] = Math.toDegrees(c.getLookAngleRadians());
            hasLast = true;
            x0.setFloat(effect, (float) p[0]);
            y0.setFloat(effect, (float) p[1]);
            z0.setFloat(effect, (float) p[2]);
            moved++;
            reason = "";
        } catch (Throwable t) {
            failed++;
            reason = t.toString();
        }
    }

    public static String info() {
        return "tracer enabled=" + enabled + " moved=" + moved + " owned=" + owned + " skipped=" + skipped + " failed=" + failed
                + " sampled=" + sampled + " visualShot=" + visualSequence
                + String.format(java.util.Locale.ROOT, " visualEnd=%.5f,%.5f,%.5f", visualEndX, visualEndY, visualEndZ)
                + " lastShiftTiles=" + String.format(java.util.Locale.ROOT, "%.3f", lastShift)
                + (reason.isEmpty() ? "" : " reason=" + reason) + (!hasLast ? "" : " " + String.format(java.util.Locale.ROOT,
                        "from=%.3f,%.3f,%.3f start=%.3f,%.3f,%.3f character=%.3f,%.3f,%.3f look=%.1f",
                        LAST[0], LAST[1], LAST[2], LAST[3], LAST[4], LAST[5], LAST[6], LAST[7], LAST[8], LAST[9]));
    }

    static void fired(IsoGameCharacter actor, HandWeapon weapon, ShotSnapshot shot) {
        if (!enabled || !ViewpointBridge.perspective() || shot.pelletDirections().size() != 1
                || !(actor instanceof zombie.characters.IsoPlayer player) || !player.isLocalPlayer()) {
            return;
        }
        try {
            // The owned fire boundary skips CombatManager.fireWeapon. Create
            // its local visual only and hand Viewpoint this shot's own path.
            var impact = ShotOwner.tracerEnd(player, weapon, shot);
            if (impact == null) return;
            var effect = IsoBulletTracerEffects.getInstance().addEffect(actor, weapon.getMaxRange());
            if (effect == null) return;
            if (start == null) {
                Class<?> type = IsoBulletTracerEffects.Effect.class;
                Field a = type.getDeclaredField("start");
                Field b = type.getDeclaredField("end");
                Field d = type.getDeclaredField("directionVector");
                Field range = type.getDeclaredField("currentRange");
                for (Field field : new Field[] {a, b, d, range}) field.setAccessible(true);
                end = b;
                direction = d;
                currentRange = range;
                start = a;
            }
            Vector3f from = (Vector3f) start.get(effect);
            Vector3f to = (Vector3f) end.get(effect);
            var origin = shot.pose().muzzlePz();
            from.set((float) origin.x(), (float) origin.y(), (float) origin.z());
            to.set((float) impact.x(), (float) impact.y(), (float) impact.z());
            Vector3f along = (Vector3f) direction.get(effect);
            to.sub(from, along);
            float length = along.length();
            if (length > 0f) along.div(length);
            currentRange.setFloat(effect, length);
            visualEndX = to.x;
            visualEndY = to.y;
            visualEndZ = to.z;
            visualSequence = shot.id().sequence();
            ownedEndpoints.put(to, Boolean.TRUE);
            owned++;
        } catch (Throwable t) {
            failed++;
            reason = t.toString();
        }
    }

    @Patch(className = "zombie.iso.objects.IsoBulletTracerEffects", methodName = "createEffect")
    public static final class Create {
        @Patch.OnExit
        public static void exit(@Patch.Argument(0) IsoGameCharacter c, @Patch.Return Object effect) {
            TracerOrigin.exit(c, effect);
        }
    }

    @Patch(className = "viewpoint.light.Tracers", methodName = "end")
    public static final class ViewpointEnd {
        @Patch.OnExit
        public static void exit(@Patch.Argument(2) Vector3f end, @Patch.Return Vector3f result) {
            preserveViewpointEnd(end, result);
        }
    }

    public static void preserveViewpointEnd(Vector3f end, Vector3f result) {
        // Viewpoint can replace a level endpoint with its last native miss.
        // A round already traced by EFZ has its own direction.
        if (ownedEndpoints.remove(end) != null) {
            if (result != end) result.set(end);
            sampled++;
        }
    }

    @Patch(className = "viewpoint.light.Tracers", methodName = "take")
    public static final class ViewpointBatch {
        @Patch.OnExit
        public static void exit() {
            clearViewpointBatch();
        }
    }

    public static void clearViewpointBatch() {
        ownedEndpoints.clear();
    }
}
