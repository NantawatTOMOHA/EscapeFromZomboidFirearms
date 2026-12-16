package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Patch;
import zombie.characters.BodyDamage.BodyPartType;

/** Only the four-object OnHitZombie event inside an accepted NPC contact. */
@Patch(className="zombie.Lua.LuaEventManager",methodName="triggerEvent",strictMatch=true)
public final class PatchShotNpcHitPart {
    @Patch.OnEnter
    public static void enter(@Patch.Argument(0) String event,@Patch.Argument(1) Object target,
            @Patch.Argument(2) Object attacker,@Patch.Argument(value=3,readOnly=false) Object part,
            @Patch.Argument(4) Object weapon) {
        if (part instanceof BodyPartType original) {
            int selected=ShotNpcHitPart.eventPart(event,target,weapon,BodyPartType.ToIndex(original));
            part=BodyPartType.FromIndex(selected);
        }
    }
}
