package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Exposer;
import me.zed_0xff.zombie_buddy.Patch;
import zombie.inventory.types.HandWeapon;
import zombie.inventory.types.WeaponPart;

/** Let Bandits read the installed EFZ sight through its stock "Scope" lookup during a combat query. */
@Exposer.LuaClass(name = "TWBanditScope")
public final class BanditScope {
    private static final ThreadLocal<HandWeapon> active = new ThreadLocal<>();

    private BanditScope() { }

    public static HandWeapon use(HandWeapon weapon) {
        HandWeapon previous = active.get();
        if (weapon == null) active.remove(); else active.set(weapon);
        return previous;
    }

    public static WeaponPart resolve(HandWeapon weapon, String slot, WeaponPart part) {
        if (part == null && "Scope".equals(slot) && active.get() == weapon
                && "EscapeFromZomboidFirearms".equals(weapon.getModule())) {
            return weapon.getActiveSight();
        }
        return part;
    }

    @Patch(className = "zombie.inventory.types.HandWeapon", methodName = "getWeaponPart", strictMatch = true)
    public static final class Lookup {
        @Patch.OnExit
        public static void exit(@Patch.This HandWeapon weapon, @Patch.Argument(0) String slot,
                @Patch.Return(readOnly = false) WeaponPart part) {
            part = resolve(weapon, slot, part);
        }
    }
}
