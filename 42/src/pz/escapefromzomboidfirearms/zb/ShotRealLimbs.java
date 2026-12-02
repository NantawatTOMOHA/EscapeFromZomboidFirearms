package pz.escapefromzomboidfirearms.zb;

import se.krka.kahlua.vm.KahluaTable;
import zombie.Lua.LuaManager;
import zombie.characters.BodyDamage.BodyPartType;
import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoPlayer;
import zombie.characters.IsoZombie;
import zombie.network.GameServer;

/** Optional physical reaction for a hit confirmed by EFZ. Health and replication stay with PZ. */
record ShotRealLimbs(IsoZombie target, IsoPlayer shooter, String part, double dx, double dy, KahluaTable before) {
    static Runnable prepare(ShotSnapshot shot, ShotSnapshot.Contact contact, IsoGameCharacter shooter,
            IsoGameCharacter target) {
        ShotRealLimbs pending = begin(target, shooter, contact, shot);
        return pending == null ? null : () -> after(pending);
    }
    static ShotRealLimbs begin(IsoGameCharacter target, IsoGameCharacter shooter, ShotSnapshot.Contact contact,
            ShotSnapshot shot) {
        var direction = shot.pelletDirections().get(contact.key().pellet().index());
        return begin(target, shooter, contact.bodyPart(), contact.key().pellet().hashCode(), direction.x(), direction.z());
    }

    static ShotRealLimbs begin(IsoGameCharacter target, IsoGameCharacter shooter, int bodyPart, long pellet,
            double dx, double dy) {
        if (GameServer.server || !(target instanceof IsoZombie zombie) ||
                !(shooter instanceof IsoPlayer player) || !player.isLocalPlayer()) return null;
        String part = switch (BodyPartType.FromIndex(bodyPart)) {
            case Hand_L -> "handL";
            case Hand_R -> "handR";
            case ForeArm_L -> "forearmL";
            case ForeArm_R -> "forearmR";
            case UpperArm_L -> "armL";
            case UpperArm_R -> "armR";
            case Torso_Upper -> "chest";
            case Torso_Lower -> "gut";
            case Head -> "head";
            case Neck -> "neck";
            case Groin -> "pelvis";
            case UpperLeg_L -> "thighL";
            case UpperLeg_R -> "thighR";
            case LowerLeg_L -> "shinL";
            case LowerLeg_R -> "shinR";
            case Foot_L -> "footL";
            case Foot_R -> "footR";
            default -> null;
        };
        if (part == null) return null;
        Object snap = call("before", zombie, pellet == 0 ? null : Long.toString(pellet));
        return snap instanceof KahluaTable table ? new ShotRealLimbs(zombie, player, part, dx, dy, table) : null;
    }

    static void after(ShotRealLimbs hit) {
        if (hit != null) call("after", hit.target, hit.shooter, hit.part, hit.dx, hit.dy, hit.before);
    }

    private static Object call(String method, Object... args) {
        if (LuaManager.env == null || LuaManager.thread == null || LuaManager.caller == null ||
                !(LuaManager.env.rawget("TWCompatRealLimbs") instanceof KahluaTable api)) return null;
        Object closure = api.rawget(method);
        if (closure == null) return null;
        var result = LuaManager.caller.protectedCall(LuaManager.thread, closure, args);
        return result != null && result.isSuccess() && result.size() > 0 ? result.getFirst() : null;
    }
}
