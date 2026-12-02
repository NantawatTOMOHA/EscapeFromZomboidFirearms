package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Patch;

/** Preserve the existing geometry callback before observing this same native aim outcome. */
public final class PatchLocalConeAim {
    @Patch(className="viewpoint.render.FlashShadow",methodName="aim",strictMatch=true)
    public static class Aim {
        @Patch.OnExit
        public static void exit(@Patch.This Object shadow,@Patch.Return boolean on,@Patch.Argument(0) Object context) {
            VpFlashAim.aim(shadow,on,context);
        }
    }
}
