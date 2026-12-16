package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Patch;

/** Native aim/write/map/upload envelope. Advice calls public facades because its code is inlined. */
public final class PatchLocalConeDraw {
    @Patch(className="viewpoint.render.Spots",methodName="draw",strictMatch=true)
    public static class Draw {
        @Patch.OnEnter
        public static void enter(@Patch.This Object renderer,@Patch.Argument(0) Object context,
                                 @Patch.Local("twConeLease") Object lease) {
            lease=VpFlashAim.coneEnter(renderer,context);
        }
        @Patch.OnExit(onThrowable=Throwable.class)
        public static void exit(@Patch.Local("twConeLease") Object lease,@Patch.Thrown Throwable thrown) {
            VpFlashAim.coneExit(lease,thrown);
        }
    }
}
