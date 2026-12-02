package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Patch;
import zombie.characters.IsoGameCharacter;
import zombie.inventory.InventoryItem;

/** Proposed only: exact private native place outcome, without rewriting it. */
public final class PatchLocalConePlace {
    @Patch(className="viewpoint.light.Flashlight",methodName="place",strictMatch=true)
    public static class Place {
        @Patch.OnExit(onThrowable=Throwable.class)
        public static void exit(@Patch.Argument(0) Object frame,@Patch.Argument(1) IsoGameCharacter actor,
                                @Patch.Argument(2) InventoryItem selected,@Patch.Return boolean completed,
                                @Patch.Thrown Throwable thrown) {
            // Advice is inlined into a foreign class: public facade only.
            SightDrawFrame.nativeConePlaced(frame,actor,selected,completed,thrown);
        }
    }
}
