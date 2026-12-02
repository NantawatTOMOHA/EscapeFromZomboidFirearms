package pz.escapefromzomboidfirearms.zb;

import java.nio.FloatBuffer;
import me.zed_0xff.zombie_buddy.Patch;

/** Capture the actual immutable entry Beam and native output record, without moving the writer's buffer. */
public final class PatchLocalConeWrite {
    @Patch(className="viewpoint.render.FlashShadow",methodName="write",strictMatch=true)
    public static class Write {
        @Patch.OnEnter
        public static void enter(@Patch.Argument(0) FloatBuffer output,@Patch.Argument(1) Object scene,
                                 @Patch.Local("twConeWriteStart") int start,@Patch.Local("twConeWriteBeam") Object beam) {
            start=output==null ? -1 : output.position();
            beam=VpFlashAim.coneWriteBeam(scene);
        }
        @Patch.OnExit(onThrowable=Throwable.class)
        public static void exit(@Patch.This Object shadow,@Patch.Argument(0) FloatBuffer output,@Patch.Argument(1) Object scene,
                                @Patch.Local("twConeWriteStart") int start,@Patch.Local("twConeWriteBeam") Object beam,
                                @Patch.Thrown Throwable thrown) {
            VpFlashAim.coneWritten(shadow,scene,beam,output,start,thrown);
        }
    }
}
