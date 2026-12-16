package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Exposer;
import me.zed_0xff.zombie_buddy.Patch;
import zombie.inventory.types.HandWeapon;
import zombie.inventory.types.WeaponPart;

/** Keep an EFZ assembly intact while Bandits Creator refreshes its equipment preview. */
@Exposer.LuaClass(name = "TWBanditsCreatorPreview")
public final class BanditsCreatorPreview {
    private static final ThreadLocal<Boolean> ACTIVE = new ThreadLocal<>();

    private BanditsCreatorPreview() { }

    public static boolean setActive(boolean active) {
        boolean previous = Boolean.TRUE.equals(ACTIVE.get());
        if (active) {
            ACTIVE.set(true);
        } else {
            ACTIVE.remove();
        }
        return previous;
    }

    public static boolean keepParts(HandWeapon weapon) {
        return Boolean.TRUE.equals(ACTIVE.get()) && "EscapeFromZomboidFirearms".equals(weapon.getModule());
    }

    // Creator walks a live parts list forward and detaches at each index. Keep the EFZ build
    // attached for the preview and avoid shrinking that list during the walk.
    @Patch(className = "zombie.inventory.types.HandWeapon", methodName = "detachWeaponPart", strictMatch = true)
    public static final class Detach {
        @Patch.OnEnter(skipOn = true)
        public static boolean enter(@Patch.This HandWeapon weapon, @Patch.Argument(0) WeaponPart part) {
            return keepParts(weapon);
        }
    }
}
