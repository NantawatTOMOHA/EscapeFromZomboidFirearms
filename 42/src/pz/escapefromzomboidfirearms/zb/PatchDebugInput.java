package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Patch;
import zombie.network.GameClient;

/**
 * Guards vanilla B42 NetworkPlayerAI.checkDebugInput against null GameClient.connection in
 * singleplayer -debug mode (pressing Left Ctrl + A/D/V/Z while aiming or mounted otherwise
 * throws a fatal NullPointerException inside NetworkPlayerAI.checkDebugInput -> PacketTypes).
 */
public final class PatchDebugInput {
    private PatchDebugInput() {
    }

    public static boolean skipOfflineDebugPacket() {
        if (!ModLua.present()) {
            return false;
        }
        return !GameClient.client || GameClient.connection == null;
    }

    @Patch(className = "zombie.characters.NetworkPlayerAI", methodName = "checkDebugInput")
    public static class CheckDebugInput {
        @Patch.OnEnter(skipOn = true)
        public static boolean enter() {
            return PatchDebugInput.skipOfflineDebugPacket();
        }
    }
}
